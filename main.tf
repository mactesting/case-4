terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.55" }
    tls = { source = "hashicorp/tls", version = "~> 4.0" }
  }
}

provider "aws" { region = var.region }

data "aws_caller_identity" "me" {}
data "aws_partition" "part" {}

# -----------------------------
# VPC with public + private subnets, NAT
# -----------------------------
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"

  name = var.name
  cidr = var.vpc_cidr

  azs             = var.azs
  public_subnets  = var.public_subnets
  private_subnets = var.private_subnets

  enable_nat_gateway   = true
  single_nat_gateway   = true
  one_nat_gateway_per_az = false

  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Scenario = "4-hybrid" }
}

# -----------------------------
# Security groups
# -----------------------------
resource "aws_security_group" "bastion" {
  name        = "${var.name}-bastion-sg"
  vpc_id      = module.vpc.vpc_id
  description = "SSH from your IP"
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.allowed_ssh_cidr]
  }
  egress { 
    from_port=0 
    to_port=0 
    protocol="-1" 
    cidr_blocks=["0.0.0.0/0"] 
  }
  tags = { 
    Name = "${var.name}-bastion-sg" }
}

resource "aws_security_group" "app" {
  name   = "${var.name}-app-sg"
  vpc_id = module.vpc.vpc_id

  # ICMP from on-prem (for ping/troubleshooting)
  ingress {
    description = "ICMP from on-prem"
    from_port   = -1
    to_port     = -1
    protocol    = "icmp"
    cidr_blocks = [var.onprem_cidr]
  }

  # HTTP demo from on-prem
  ingress {
    description = "HTTP from on-prem"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = [var.onprem_cidr]
  }

  egress { 
    from_port=0 
    to_port=0 
    protocol="-1" 
    cidr_blocks=["0.0.0.0/0"] 
  }
  tags = { 
    Name = "${var.name}-app-sg" 
  }
}

# -----------------------------
# IAM for SSM (optional but handy)
# -----------------------------
resource "aws_iam_role" "ec2_role" {
  name = "${var.name}-ec2-role"
  assume_role_policy = jsonencode({
    Version="2012-10-17",
    Statement=[{Effect="Allow",Principal={Service="ec2.amazonaws.com"},Action="sts:AssumeRole"}]
  })
}
resource "aws_iam_role_policy_attachment" "ssm_attach" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}
resource "aws_iam_instance_profile" "ec2_profile" {
  name = "${var.name}-ec2-profile"
  role = aws_iam_role.ec2_role.name
}

# -----------------------------
# AMI
# -----------------------------
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]
  filter { 
    name="name" 
    values=["al2023-ami-*-x86_64"] 
    } 
}

# -----------------------------
# Bastion (public) + App (private)
# -----------------------------
resource "aws_instance" "bastion" {
  ami           = data.aws_ami.al2023.id
  instance_type = var.instance_type
  subnet_id     = module.vpc.public_subnets[0]
  vpc_security_group_ids = [aws_security_group.bastion.id]
  associate_public_ip_address = true
  iam_instance_profile        = aws_iam_instance_profile.ec2_profile.name
  tags = { Name = "${var.name}-bastion" }
}

resource "aws_instance" "app" {
  ami           = data.aws_ami.al2023.id
  instance_type = var.instance_type
  subnet_id     = module.vpc.private_subnets[0]
  vpc_security_group_ids = [aws_security_group.app.id]
  iam_instance_profile   = aws_iam_instance_profile.ec2_profile.name
  user_data              = file("${path.module}/user_data_app.sh")
  tags = { Name = "${var.name}-app" }
}

# -----------------------------
# Virtual Private Gateway (VGW) + Attach to VPC
# -----------------------------
resource "aws_vpn_gateway" "vgw" {
  vpc_id = module.vpc.vpc_id
  amazon_side_asn = var.vgw_asn
  tags = { Name = "${var.name}-vgw" }
}

# -----------------------------
# Customer Gateway (your on-prem public IP + ASN)
# -----------------------------
resource "aws_customer_gateway" "cgw" {
  bgp_asn    = var.cgw_bgp_asn
  ip_address = var.cgw_public_ip            # on-prem public IP of your VPN device
  type       = "ipsec.1"
  tags = { Name = "${var.name}-cgw" }
}

# -----------------------------
# Site-to-Site VPN (dynamic routing/BGP)
# -----------------------------
resource "aws_vpn_connection" "vpn" {
  vpn_gateway_id      = aws_vpn_gateway.vgw.id
  customer_gateway_id = aws_customer_gateway.cgw.id
  type                = "ipsec.1"
  static_routes_only  = true  # use BGP
  transit_gateway_id  = null
  tags = { Name = "${var.name}-vpn" }
}
# Example: your “on-prem” lab LAN
resource "aws_vpn_connection_route" "onprem" {
  vpn_connection_id      = aws_vpn_connection.vpn.id
  destination_cidr_block = var.onprem_cidr  # e.g., 192.168.100.0/24
}

# Remove/ignore aws_vpn_gateway_route_propagation for static
# Add this instead:
resource "aws_route" "to_onprem_via_vgw" {
  route_table_id         = module.vpc.private_route_table_ids[0]
  destination_cidr_block = var.onprem_cidr
  gateway_id             = aws_vpn_gateway.vgw.id
}


# Propagate learned routes into the PRIVATE route table


# -----------------------------
# CloudWatch: tunnel health alarms (for both tunnels)
# -----------------------------
resource "aws_cloudwatch_metric_alarm" "tunnel1_down" {
  alarm_name          = "${var.name}-vpn-tunnel1-down"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 1
  metric_name         = "TunnelState"
  namespace           = "AWS/VPN"
  period              = 60
  statistic           = "Average"
  threshold           = 1
  dimensions = {
    VpnId            = aws_vpn_connection.vpn.id
    TunnelIpAddress  = aws_vpn_connection.vpn.tunnel1_address
  }
  alarm_description = "Tunnel 1 down"
  treat_missing_data = "breaching"
}

resource "aws_cloudwatch_metric_alarm" "tunnel2_down" {
  alarm_name          = "${var.name}-vpn-tunnel2-down"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 1
  metric_name         = "TunnelState"
  namespace           = "AWS/VPN"
  period              = 60
  statistic           = "Average"
  threshold           = 1
  dimensions = {
    VpnId            = aws_vpn_connection.vpn.id
    TunnelIpAddress  = aws_vpn_connection.vpn.tunnel2_address
  }
  alarm_description = "Tunnel 2 down"
  treat_missing_data = "breaching"
}

# -----------------------------
# VPC Flow Logs -> CloudWatch
# -----------------------------
resource "aws_cloudwatch_log_group" "vpc_flow" {
  name              = "/vpc/${var.name}/flow-logs"
  retention_in_days = 14
}

resource "aws_iam_role" "flowlogs" {
  name = "${var.name}-flowlogs-role"
  assume_role_policy = jsonencode({
    Version="2012-10-17",
    Statement=[{Effect="Allow",Principal={Service="vpc-flow-logs.amazonaws.com"},Action="sts:AssumeRole"}]
  })
}
resource "aws_iam_role_policy" "flowlogs" {
  name = "${var.name}-flowlogs-policy"
  role = aws_iam_role.flowlogs.id
  policy = jsonencode({
    Version="2012-10-17",
    Statement=[{
      Effect="Allow",
      Action=["logs:CreateLogStream","logs:PutLogEvents","logs:DescribeLogGroups","logs:DescribeLogStreams"],
      Resource=aws_cloudwatch_log_group.vpc_flow.arn
    }]
  })
}
resource "aws_flow_log" "vpc" {
  log_destination_type = "cloud-watch-logs"
  log_group_name       = aws_cloudwatch_log_group.vpc_flow.name
  iam_role_arn         = aws_iam_role.flowlogs.arn
  traffic_type         = "ALL"
  vpc_id               = module.vpc.vpc_id
}
