locals {
  name_prefix = "${var.project_name}-${var.environment}"
  nat_count   = var.single_nat_gateway ? 1 : length(var.azs)
}

# 1. The VPC (Building perimeter)
resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true # Required so internal AWS DNS (10.0.0.2) resolves hostnames
  enable_dns_hostnames = true # Required for EKS worker nodes & Interface VPC Endpoints

  tags = {
    Name        = "${local.name_prefix}-vpc"
    Environment = var.environment
  }
}

# 2. Internet Gateway (Two-way door for public subnets)
resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name        = "${local.name_prefix}-igw"
    Environment = var.environment
  }
}

# 3. Subnets across 3 AZs (3 tiers x 3 AZs = 9 subnets total)
resource "aws_subnet" "public" {
  count                   = length(var.azs)
  vpc_id                  = aws_vpc.this.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index)
  availability_zone       = var.azs[count.index]
  map_public_ip_on_launch = true # Load balancers here need public IPs

  tags = {
    Name                     = "${local.name_prefix}-public-${var.azs[count.index]}"
    Tier                     = "public"
    Environment              = var.environment
    "kubernetes.io/role/elb" = "1" # Tells AWS LB Controller where to put public ALBs
  }
}

resource "aws_subnet" "private_app" {
  count             = length(var.azs)
  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + 10)
  availability_zone = var.azs[count.index]

  tags = {
    Name                              = "${local.name_prefix}-private-app-${var.azs[count.index]}"
    Tier                              = "private-app"
    Environment                       = var.environment
    "kubernetes.io/role/internal-elb" = "1" # Tells AWS LB Controller where to put internal LBs
  }
}

resource "aws_subnet" "private_data" {
  count             = length(var.azs)
  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + 20)
  availability_zone = var.azs[count.index]

  tags = {
    Name        = "${local.name_prefix}-private-data-${var.azs[count.index]}"
    Tier        = "private-data"
    Environment = var.environment
  }
}

# 4. Elastic IPs & NAT Gateways (One-way outbound internet for private app subnets)
resource "aws_eip" "nat" {
  count  = local.nat_count
  domain = "vpc"

  tags = {
    Name        = "${local.name_prefix}-nat-eip-${count.index + 1}"
    Environment = var.environment
  }
}

resource "aws_nat_gateway" "this" {
  count         = local.nat_count
  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id # NAT Gateways always live in public subnets

  depends_on = [aws_internet_gateway.this] # Explicit ordering recommended by HashiCorp docs

  tags = {
    Name        = "${local.name_prefix}-nat-${count.index + 1}"
    Environment = var.environment
  }
}

# 5. Route Tables (GPS rules for each tier)

# Public Route Table -> sends 0.0.0.0/0 to Internet Gateway
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = {
    Name        = "${local.name_prefix}-rt-public"
    Environment = var.environment
  }
}

resource "aws_route_table_association" "public" {
  count          = length(var.azs)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Private App Route Tables -> sends 0.0.0.0/0 to NAT Gateway (1 per AZ in prod, shared in staging)
resource "aws_route_table" "private_app" {
  count  = length(var.azs)
  vpc_id = aws_vpc.this.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.this[var.single_nat_gateway ? 0 : count.index].id
  }

  tags = {
    Name        = "${local.name_prefix}-rt-private-app-${var.azs[count.index]}"
    Environment = var.environment
  }
}

resource "aws_route_table_association" "private_app" {
  count          = length(var.azs)
  subnet_id      = aws_subnet.private_app[count.index].id
  route_table_id = aws_route_table.private_app[count.index].id
}

# Private Data Route Table -> NO default route! Completely air-gapped from internet
resource "aws_route_table" "private_data" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name        = "${local.name_prefix}-rt-private-data"
    Environment = var.environment
  }
}

resource "aws_route_table_association" "private_data" {
  count          = length(var.azs)
  subnet_id      = aws_subnet.private_data[count.index].id
  route_table_id = aws_route_table.private_data.id
}



data "aws_region" "current" {}

# 6. Chained Security Groups (Stateful instance/ENI firewalls)
resource "aws_security_group" "alb" {
  name        = "${local.name_prefix}-alb-sg"
  description = "Allow public HTTP/HTTPS inbound to Load Balancer"
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "HTTP from internet"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTPS from internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow outbound to VPC"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = {
    Name        = "${local.name_prefix}-alb-sg"
    Environment = var.environment
  }
}

resource "aws_security_group" "eks_nodes" {
  name        = "${local.name_prefix}-eks-nodes-sg"
  description = "Allow traffic from ALB and intra-cluster pod communication"
  vpc_id      = aws_vpc.this.id

  ingress {
    description     = "App traffic strictly from ALB"
    from_port       = 8080
    to_port         = 8080
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  ingress {
    description = "Allow all node-to-node / pod-to-pod traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    self        = true
  }

  egress {
    description = "Allow outbound to DB, VPC endpoints, and NAT"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "${local.name_prefix}-eks-nodes-sg"
    Environment = var.environment
  }
}

resource "aws_security_group" "db" {
  name        = "${local.name_prefix}-db-sg"
  description = "Allow PostgreSQL strictly from EKS worker nodes"
  vpc_id      = aws_vpc.this.id

  ingress {
    description     = "Postgres from EKS nodes only"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.eks_nodes.id]
  }

  egress {
    description = "Restrict DB outbound strictly to internal VPC"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = {
    Name        = "${local.name_prefix}-db-sg"
    Environment = var.environment
  }
}

# 7. Stateless Network ACL on Private Data Subnets (Second layer of defense)
resource "aws_network_acl" "private_data" {
  vpc_id = aws_vpc.this.id

  # Stateless rule 1: Allow Postgres requests in from inside the VPC
  ingress {
    protocol   = "tcp"
    rule_no    = 100
    action     = "allow"
    cidr_block = var.vpc_cidr
    from_port  = 5432
    to_port    = 5432
  }

  # Stateless rule 2: Must explicitly allow ephemeral return ports back out!
  egress {
    protocol   = "tcp"
    rule_no    = 100
    action     = "allow"
    cidr_block = var.vpc_cidr
    from_port  = 1024
    to_port    = 65535
  }

  tags = {
    Name        = "${local.name_prefix}-nacl-private-data"
    Environment = var.environment
  }
}

resource "aws_network_acl_association" "private_data" {
  count          = length(var.azs)
  network_acl_id = aws_network_acl.private_data.id
  subnet_id      = aws_subnet.private_data[count.index].id
}

# 8. VPC Endpoints (Keep AWS API & image pulls off the public internet)
resource "aws_security_group" "vpc_endpoints" {
  name        = "${local.name_prefix}-vpce-sg"
  description = "Allow HTTPS from VPC to Interface VPC Endpoints"
  vpc_id      = aws_vpc.this.id

  ingress {
    description = "HTTPS from VPC"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = {
    Name        = "${local.name_prefix}-vpce-sg"
    Environment = var.environment
  }
}

# Gateway Endpoint for S3 (free, attaches directly to private_app route tables)
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${data.aws_region.current.name}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = aws_route_table.private_app[*].id

  tags = {
    Name        = "${local.name_prefix}-vpce-s3"
    Environment = var.environment
  }
}

# Interface Endpoints for ECR and Secrets Manager
resource "aws_vpc_endpoint" "interface" {
  for_each            = toset(["ecr.api", "ecr.dkr", "secretsmanager"])
  vpc_id              = aws_vpc.this.id
  service_name        = "com.amazonaws.${data.aws_region.current.name}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = aws_subnet.private_app[*].id
  security_group_ids  = [aws_security_group.vpc_endpoints.id]
  private_dns_enabled = true

  tags = {
    Name        = "${local.name_prefix}-vpce-${replace(each.key, ".", "-")}"
    Environment = var.environment
  }
}

# 9. VPC Flow Logs to S3 (Network traffic audit trail)
resource "aws_s3_bucket" "flow_logs" {
  count         = var.enable_flow_logs ? 1 : 0
  bucket        = "${local.name_prefix}-vpc-flow-logs"
  force_destroy = true

  tags = {
    Name        = "${local.name_prefix}-vpc-flow-logs"
    Environment = var.environment
  }
}

resource "aws_flow_log" "this" {
  count                = var.enable_flow_logs ? 1 : 0
  vpc_id               = aws_vpc.this.id
  traffic_type         = "ALL"
  log_destination_type = "s3"
  log_destination      = aws_s3_bucket.flow_logs[0].arn

  tags = {
    Name        = "${local.name_prefix}-flow-log"
    Environment = var.environment
  }
}
