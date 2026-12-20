terraform {
  required_version = ">= 1.10"

  # Partial configuration: bucket and region are supplied at init time
  # (see Makefile `init` target), so the same code works in any account.
  backend "s3" {
    key          = "global/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      project    = var.project
      managed-by = "terraform"
      stack      = "global"
    }
  }
}
