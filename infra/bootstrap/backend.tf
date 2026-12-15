terraform {
  backend "s3" {
    bucket                      = "tf-state-self-healing-platform"
    key                         = "bootstrap/terraform.tfstate"
    dynamodb_table              = "tf-state-locks"
    region                      = "ap-south-1"
    use_path_style              = true
    skip_credentials_validation = true
    skip_metadata_api_check     = true
    skip_requesting_account_id  = true

    endpoints = {
      s3       = "http://localhost:4566"
      dynamodb = "http://localhost:4566"
    }

  }
}



