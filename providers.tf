terraform {
  required_version = ">= 1.5"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 5.0" }
    linode = { source = "linode/linode",    version = "~> 2.0" }
  }
  backend "local" {}
}

provider "google" {
  project = var.gcp_project_id
  region  = var.gcp_region
}

provider "linode" {}
