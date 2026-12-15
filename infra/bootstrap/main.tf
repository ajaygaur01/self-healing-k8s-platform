resource "aws_s3_bucket" "tf-state-self-healing-platform" {
  bucket = "tf-state-self-healing-platform"
}

resource "aws_s3_bucket_versioning" "tf-state-self-healing-platform" {
  bucket = aws_s3_bucket.tf-state-self-healing-platform.id

  versioning_configuration {
    status = "Enabled"
  }
}


resource "aws_dynamodb_table" "ws_dynamodb_table" {
  name         = "tf-state-locks"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }
}