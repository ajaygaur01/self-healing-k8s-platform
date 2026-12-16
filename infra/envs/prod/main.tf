module "network" {
  source = "../../modules/network"

  project_name       = "self-healing-platform"
  environment        = "prod"
  vpc_cidr           = "10.1.0.0/16"
  azs                = ["ap-south-1a", "ap-south-1b", "ap-south-1c"]
  single_nat_gateway = false
}
