variable "name" { 
    type = string  
    default = "case4-hybrid" 
}
variable "region"  { 
    type = string  
    default = "us-east-1" 
}

# VPC
variable "vpc_cidr" { 
    type = string  
    default = "10.40.0.0/16" 
}
variable "azs"  { 
    type = list(string) 
    default = ["us-east-1a","us-east-1b"] 
}
variable "public_subnets" { 
    type = list(string) 
    default = ["10.40.1.0/24","10.40.2.0/24"] 
}
variable "private_subnets" { 
    type = list(string) 
    default = ["10.40.11.0/24","10.40.12.0/24"] 
}

variable "instance_type" { 
    type = string 
    default = "t3.micro" 
}

# On-prem details
variable "cgw_public_ip" {
  description = "Public IP of your on-prem VPN device (no NAT)."
  type        = string
  default     = "54.221.156.154"  # CHANGE THIS
}
variable "cgw_bgp_asn" {
  description = "Your on-prem BGP ASN"
  type        = number
  default     = 65010
}
variable "vgw_asn" {
  description = "Amazon side ASN for VGW (64512-65534)"
  type        = number
  default     = 64512
}
variable "onprem_cidr" {
  description = "CIDR of the on-prem network to reach (for SG rules)."
  type        = string
  default     = "172.31.0.0/16"
}
variable "allowed_ssh_cidr" {
  description = "Your laptop's IP/CIDR for bastion SSH."
  type        = string
  default     = "0.0.0.0/0" # CHANGE THIS
}
