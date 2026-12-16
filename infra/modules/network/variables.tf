variable "project_name" {
  description = "Prefix used for naming all AWS resources"
  type        = string
}

variable "environment" {
  description = "Environment name (staging or prod)"
  type        = string
}

variable "vpc_cidr" {
  description = "Primary IPv4 CIDR block for the VPC (e.g., 10.0.0.0/16)"
  type        = string
}

variable "azs" {
  description = "List of Availability Zones to spread subnets across"
  type        = list(string)
}

variable "single_nat_gateway" {
  description = "True = 1 shared NAT GW (cost-saving); False = 1 NAT GW per AZ (high availability)"
  type        = bool
  default     = true
}

variable "enable_flow_logs" {
  description = "Enable VPC Flow Logs to S3"
  type        = bool
  default     = true
}
