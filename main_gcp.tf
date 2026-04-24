# ============================================================
# GCP VPC + Subnet
# ============================================================

resource "google_compute_network" "vpc" {
  name                    = "vpn-demo-vpc"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "subnet" {
  name                     = "vpn-demo-subnet"
  ip_cidr_range            = "10.20.1.0/24"
  region                   = var.gcp_region
  network                  = google_compute_network.vpc.id
  private_ip_google_access = true
}

# ============================================================
# HA VPN Gateway — produces 2 external IPs (ephemeral)
# Both IPs change on every destroy/apply cycle.
# NVA user_data depends_on this resource to bake in fresh IPs.
# ============================================================

resource "google_compute_ha_vpn_gateway" "gateway" {
  name    = "vpn-demo-ha-gateway"
  network = google_compute_network.vpc.id
  region  = var.gcp_region
}

# ============================================================
# External VPN Gateways — represent the Akamai NVAs to GCP.
# SINGLE_IP_INTERNALLY_REDUNDANT: each NVA has one public IP
# that serves both tunnels (to GCP VPN interface 0 and 1).
# ============================================================

resource "google_compute_external_vpn_gateway" "nva1" {
  name            = "ext-vpn-nva1"
  redundancy_type = "SINGLE_IP_INTERNALLY_REDUNDANT"

  interface {
    id         = 0
    ip_address = tolist(linode_instance.nva1.ipv4)[0]
  }
}

resource "google_compute_external_vpn_gateway" "nva2" {
  name            = "ext-vpn-nva2"
  redundancy_type = "SINGLE_IP_INTERNALLY_REDUNDANT"

  interface {
    id         = 0
    ip_address = tolist(linode_instance.nva2.ipv4)[0]
  }
}

# ============================================================
# Cloud Router — ASN 65001, advertises 10.20.0.0/16 to NVAs
# ============================================================

resource "google_compute_router" "router" {
  name    = "vpn-demo-router"
  network = google_compute_network.vpc.id
  region  = var.gcp_region

  bgp {
    asn               = 65001
    advertise_mode    = "CUSTOM"
    advertised_groups = []

    advertised_ip_ranges {
      range = "10.20.0.0/16"
    }
  }
}

# ============================================================
# VPN Tunnels — 4 total (2 per NVA × 2 GCP VPN interfaces)
# IKEv2, PSK from var.ipsec_psk, DPD restart 30s/120s
# ============================================================

# T0: NVA-1 → GCP VPN interface 0
resource "google_compute_vpn_tunnel" "tunnel_nva1_if0" {
  name                            = "tunnel-nva1-if0"
  region                          = var.gcp_region
  vpn_gateway                     = google_compute_ha_vpn_gateway.gateway.id
  vpn_gateway_interface           = 0
  peer_external_gateway           = google_compute_external_vpn_gateway.nva1.id
  peer_external_gateway_interface = 0
  shared_secret                   = var.ipsec_psk
  ike_version                     = 2
  router                          = google_compute_router.router.id
}

# T1: NVA-1 → GCP VPN interface 1
resource "google_compute_vpn_tunnel" "tunnel_nva1_if1" {
  name                            = "tunnel-nva1-if1"
  region                          = var.gcp_region
  vpn_gateway                     = google_compute_ha_vpn_gateway.gateway.id
  vpn_gateway_interface           = 1
  peer_external_gateway           = google_compute_external_vpn_gateway.nva1.id
  peer_external_gateway_interface = 0
  shared_secret                   = var.ipsec_psk
  ike_version                     = 2
  router                          = google_compute_router.router.id
}

# T2: NVA-2 → GCP VPN interface 0
resource "google_compute_vpn_tunnel" "tunnel_nva2_if0" {
  name                            = "tunnel-nva2-if0"
  region                          = var.gcp_region
  vpn_gateway                     = google_compute_ha_vpn_gateway.gateway.id
  vpn_gateway_interface           = 0
  peer_external_gateway           = google_compute_external_vpn_gateway.nva2.id
  peer_external_gateway_interface = 0
  shared_secret                   = var.ipsec_psk
  ike_version                     = 2
  router                          = google_compute_router.router.id
}

# T3: NVA-2 → GCP VPN interface 1
resource "google_compute_vpn_tunnel" "tunnel_nva2_if1" {
  name                            = "tunnel-nva2-if1"
  region                          = var.gcp_region
  vpn_gateway                     = google_compute_ha_vpn_gateway.gateway.id
  vpn_gateway_interface           = 1
  peer_external_gateway           = google_compute_external_vpn_gateway.nva2.id
  peer_external_gateway_interface = 0
  shared_secret                   = var.ipsec_psk
  ike_version                     = 2
  router                          = google_compute_router.router.id
}

# ============================================================
# Cloud Router Interfaces — one per tunnel, link-local /30s
# NVA-1 uses 169.254.100.x, NVA-2 uses 169.254.101.x
# ============================================================

resource "google_compute_router_interface" "nva1_if0" {
  name       = "nva1-if0"
  router     = google_compute_router.router.name
  region     = var.gcp_region
  ip_range   = "169.254.100.2/30"
  vpn_tunnel = google_compute_vpn_tunnel.tunnel_nva1_if0.name
}

resource "google_compute_router_interface" "nva1_if1" {
  name       = "nva1-if1"
  router     = google_compute_router.router.name
  region     = var.gcp_region
  ip_range   = "169.254.100.6/30"
  vpn_tunnel = google_compute_vpn_tunnel.tunnel_nva1_if1.name
}

resource "google_compute_router_interface" "nva2_if0" {
  name       = "nva2-if0"
  router     = google_compute_router.router.name
  region     = var.gcp_region
  ip_range   = "169.254.101.2/30"
  vpn_tunnel = google_compute_vpn_tunnel.tunnel_nva2_if0.name
}

resource "google_compute_router_interface" "nva2_if1" {
  name       = "nva2-if1"
  router     = google_compute_router.router.name
  region     = var.gcp_region
  ip_range   = "169.254.101.6/30"
  vpn_tunnel = google_compute_vpn_tunnel.tunnel_nva2_if1.name
}

# ============================================================
# Cloud Router BGP Peers — 4 total, peer ASN 65002 (Akamai)
# ============================================================

resource "google_compute_router_peer" "nva1_peer0" {
  name            = "nva1-peer0"
  router          = google_compute_router.router.name
  region          = var.gcp_region
  peer_ip_address = "169.254.100.1"
  peer_asn        = 65002
  interface       = google_compute_router_interface.nva1_if0.name
}

resource "google_compute_router_peer" "nva1_peer1" {
  name            = "nva1-peer1"
  router          = google_compute_router.router.name
  region          = var.gcp_region
  peer_ip_address = "169.254.100.5"
  peer_asn        = 65002
  interface       = google_compute_router_interface.nva1_if1.name
}

resource "google_compute_router_peer" "nva2_peer0" {
  name            = "nva2-peer0"
  router          = google_compute_router.router.name
  region          = var.gcp_region
  peer_ip_address = "169.254.101.1"
  peer_asn        = 65002
  interface       = google_compute_router_interface.nva2_if0.name
}

resource "google_compute_router_peer" "nva2_peer1" {
  name            = "nva2-peer1"
  router          = google_compute_router.router.name
  region          = var.gcp_region
  peer_ip_address = "169.254.101.5"
  peer_asn        = 65002
  interface       = google_compute_router_interface.nva2_if1.name
}

# ============================================================
# Cloud NAT — attached to Cloud Router, subnet-scoped
# min_ports_per_vm = 64 keeps costs minimal for a demo
# ============================================================

resource "google_compute_router_nat" "nat" {
  name                               = "vpn-demo-nat"
  router                             = google_compute_router.router.name
  region                             = var.gcp_region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"
  min_ports_per_vm                   = 64

  subnetwork {
    name                    = google_compute_subnetwork.subnet.id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }
}

# ============================================================
# Probe VM — e2-micro, no public IP, iperf3 + net-tools
# ============================================================

resource "google_service_account" "probe_sa" {
  account_id   = "vpn-demo-probe-sa"
  display_name = "VPN Demo Probe VM Service Account"
}

resource "google_project_iam_member" "probe_log_writer" {
  project = var.gcp_project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.probe_sa.email}"
}

resource "google_compute_instance" "probe" {
  name         = "vpn-demo-probe"
  machine_type = "e2-micro"
  zone         = var.gcp_zone

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 10
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.subnet.id
    # No access_config block = no public IP
  }

  metadata = {
    startup-script = "apt-get update && apt-get install -y iperf3 net-tools"
  }

  service_account {
    email  = google_service_account.probe_sa.email
    scopes = ["cloud-platform"]
  }
}

# ============================================================
# Firewall Rules
# ============================================================

resource "google_compute_firewall" "allow_akamai_to_probe" {
  name    = "allow-akamai-to-probe"
  network = google_compute_network.vpc.id

  direction     = "INGRESS"
  source_ranges = ["10.10.0.0/16"]

  # protocol = "icmp" with no type restriction allows all ICMP types,
  # including type 3 (Fragmentation Needed) required for PMTUD signals
  # from GCP back toward the NVAs.
  allow {
    protocol = "icmp"
  }

  allow {
    protocol = "tcp"
    ports    = ["5201"]
  }
}

resource "google_compute_firewall" "allow_iap_ssh" {
  name    = "allow-iap-ssh"
  network = google_compute_network.vpc.id

  direction     = "INGRESS"
  source_ranges = ["35.235.240.0/20"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_firewall" "deny_all_ingress" {
  name     = "deny-all-ingress"
  network  = google_compute_network.vpc.id
  priority = 65534

  direction     = "INGRESS"
  source_ranges = ["0.0.0.0/0"]

  deny {
    protocol = "all"
  }
}

# ============================================================
# Private Service Connect (PSC) for Google APIs
# For DNS resolution, manually create a private Cloud DNS zone
# for googleapis.com pointing *.googleapis.com to 10.20.2.100.
# Not automated here — see README.
# ============================================================

resource "google_compute_global_address" "psc_googleapis_ip" {
  name         = "psc-googleapis-ip"
  purpose      = "PRIVATE_SERVICE_CONNECT"
  address_type = "INTERNAL"
  address      = "10.20.2.100"
  network      = google_compute_network.vpc.id
}

resource "google_compute_global_forwarding_rule" "psc_googleapis" {
  name                  = "pscgoogleapis"
  target                = "all-apis"
  network               = google_compute_network.vpc.id
  ip_address            = google_compute_global_address.psc_googleapis_ip.id
  load_balancing_scheme = ""
}
