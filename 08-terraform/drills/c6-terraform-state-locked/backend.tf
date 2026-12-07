# Remote state in S3, with S3-native locking (a .tflock object next to the state).
# The "S3" here is a local SeaweedFS container that setup.sh starts, so it
# behaves like a bucket without needing an AWS account.
terraform {
  backend "s3" {
    bucket       = "tfstate"
    key          = "payments/terraform.tfstate"
    region       = "us-east-1"
    use_lockfile = true

    endpoints                   = { s3 = "http://127.0.0.1:18333" }
    use_path_style              = true
    access_key                  = "drill"
    secret_key                  = "drill"
    skip_credentials_validation = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_region_validation      = true
  }
}
