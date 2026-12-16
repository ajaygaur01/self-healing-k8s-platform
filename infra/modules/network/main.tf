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
