variable "gcp_project_id" {
  type        = string
  description = "GCP project ID where all cloud resources will be deployed."
}

variable "gcp_region" {
  type        = string
  default     = "us-central1"
  description = "GCP region for the VPN gateway, Cloud Router, subnet, and probe VM."
}

variable "gcp_zone" {
  type        = string
  default     = "us-central1-a"
  description = "GCP zone within gcp_region for the probe VM."
}

variable "akamai_region" {
  type        = string
  default     = "us-east"
  description = "Akamai (Linode) region for both NVA instances and the VPC (us-east = Newark)."
}

variable "admin_cidr" {
  type        = string
  description = "CIDR block allowed to SSH into NVA instances (e.g., your workstation IP as x.x.x.x/32)."
}

variable "ipsec_psk" {
  type        = string
  sensitive   = true
  description = "IKEv2 pre-shared key used for all 4 IPsec tunnels. Generate with: openssl rand -base64 32"
}

variable "ssh_public_key" {
  type        = string
  description = "SSH public key to authorize on NVA instances. Paste the contents of ~/.ssh/vpn-demo-key.pub"
}
