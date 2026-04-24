terraform {
  required_version = ">= 1.5"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 5.0" }
    linode = { source = "linode/linode",    version = "~> 2.0" }
  }
  # Local backend is intentional for a demo — no remote state needed.
  # terraform.tfstate must be preserved between destroy/apply cycles so
  # Terraform can reconcile existing GCP resources (router, NAT, PSC)
  # that survive a partial destroy.
  backend "local" {}
}

provider "google" {
  project = var.gcp_project_id
  region  = var.gcp_region
}

provider "linode" {}
