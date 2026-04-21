# ============================================================
# Akamai (Linode) VPC + Subnet
# ============================================================

resource "linode_vpc" "vpc" {
  label  = "vpn-demo-vpc"
  region = var.akamai_region
  # CIDR 10.10.0.0/16 — Akamai side of the BGP-routed VPN
}

resource "linode_vpc_subnet" "subnet" {
  vpc_id = linode_vpc.vpc.id
  label  = "vpn-demo-subnet"
  ipv4   = "10.10.1.0/24"
}

# ============================================================
# NVA-1 — Primary NVA (BGP local-preference 200)
#
# depends_on google_compute_ha_vpn_gateway.gateway is REQUIRED:
# GCP HA VPN IPs are ephemeral and only known after the gateway
# resource is created. templatefile() references these IPs, so
# Terraform's implicit graph won't detect the dependency through
# string interpolation alone — explicit depends_on is critical.
#
# nva_public_ip is NOT passed to templatefile — doing so would
# create a Terraform circular self-reference. The setup script
# inside cloud-init detects the instance's own IP at runtime.
# ============================================================

resource "linode_instance" "nva1" {
  label  = "akamai-nva-1-primary"
  type   = "g6-standard-2" # 4 GB shared — cost-optimized for demo
  image  = "linode/ubuntu24.04"
  region = var.akamai_region

  interface {
    purpose = "public"
  }

  interface {
    purpose   = "vpc"
    subnet_id = linode_vpc_subnet.subnet.id
  }

  authorized_keys = ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGBpz8IlR05L2oqDoujG2hhlQ1ECNjcv3DaN5YclbRCY vpn-demo"]

  metadata {
    user_data = base64encode(templatefile("${path.module}/templates/cloud-init.yaml.tpl", {
      hostname = "akamai-nva-1-primary"
      nva_setup_script = base64encode(templatefile("${path.module}/templates/nva-setup.sh.tpl", {
        gcp_vpn_ip_0      = google_compute_ha_vpn_gateway.gateway.vpn_interfaces[0].ip_address
        gcp_vpn_ip_1      = google_compute_ha_vpn_gateway.gateway.vpn_interfaces[1].ip_address
        ipsec_psk         = var.ipsec_psk
        bgp_tunnel0_local = "169.254.100.1"
        bgp_tunnel0_peer  = "169.254.100.2"
        bgp_tunnel1_local = "169.254.100.5"
        bgp_tunnel1_peer  = "169.254.100.6"
        frr_conf          = templatefile("${path.module}/templates/frr-primary.conf.tpl", {
          hostname         = "akamai-nva-1-primary"
          bgp_tunnel0_peer = "169.254.100.2"
          bgp_tunnel1_peer = "169.254.100.6"
        })
      }))
    }))
  }

  # lifecycle: prevent_destroy = false — intentional nightly destroy pattern

  depends_on = [google_compute_ha_vpn_gateway.gateway]
}

# ============================================================
# NVA-2 — Secondary NVA (BGP local-preference 100)
#
# Same depends_on rationale as NVA-1: GCP IPs are ephemeral,
# templatefile() must receive the freshly allocated IPs.
# ============================================================

resource "linode_instance" "nva2" {
  label  = "akamai-nva-2-secondary"
  type   = "g6-standard-2" # 4 GB shared — cost-optimized for demo
  image  = "linode/ubuntu24.04"
  region = var.akamai_region

  interface {
    purpose = "public"
  }

  interface {
    purpose   = "vpc"
    subnet_id = linode_vpc_subnet.subnet.id
  }

  authorized_keys = ["ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGBpz8IlR05L2oqDoujG2hhlQ1ECNjcv3DaN5YclbRCY vpn-demo"]

  metadata {
    user_data = base64encode(templatefile("${path.module}/templates/cloud-init.yaml.tpl", {
      hostname = "akamai-nva-2-secondary"
      nva_setup_script = base64encode(templatefile("${path.module}/templates/nva-setup.sh.tpl", {
        gcp_vpn_ip_0      = google_compute_ha_vpn_gateway.gateway.vpn_interfaces[0].ip_address
        gcp_vpn_ip_1      = google_compute_ha_vpn_gateway.gateway.vpn_interfaces[1].ip_address
        ipsec_psk         = var.ipsec_psk
        bgp_tunnel0_local = "169.254.101.1"
        bgp_tunnel0_peer  = "169.254.101.2"
        bgp_tunnel1_local = "169.254.101.5"
        bgp_tunnel1_peer  = "169.254.101.6"
        frr_conf          = templatefile("${path.module}/templates/frr-secondary.conf.tpl", {
          hostname         = "akamai-nva-2-secondary"
          bgp_tunnel0_peer = "169.254.101.2"
          bgp_tunnel1_peer = "169.254.101.6"
        })
      }))
    }))
  }

  # lifecycle: prevent_destroy = false — intentional nightly destroy pattern

  depends_on = [google_compute_ha_vpn_gateway.gateway]
}

# ============================================================
# Linode Firewall — ONE resource covering BOTH NVA instances
# GCP HA VPN IPs in inbound rules reference the gateway resource
# so they stay accurate after every destroy/apply cycle.
# ============================================================

resource "linode_firewall" "nva_firewall" {
  label = "vpn-demo-nva-firewall"

  # Both instance IDs referenced dynamically — not hardcoded
  linodes = [
    linode_instance.nva1.id,
    linode_instance.nva2.id,
  ]

  # IKE (UDP 500) from GCP VPN interface 0
  inbound {
    label    = "allow-ike-gcp-ip0"
    action   = "ACCEPT"
    protocol = "UDP"
    ports    = "500"
    ipv4     = ["${google_compute_ha_vpn_gateway.gateway.vpn_interfaces[0].ip_address}/32"]
  }

  # NAT-T (UDP 4500) from GCP VPN interface 0
  inbound {
    label    = "allow-nat-t-gcp-ip0"
    action   = "ACCEPT"
    protocol = "UDP"
    ports    = "4500"
    ipv4     = ["${google_compute_ha_vpn_gateway.gateway.vpn_interfaces[0].ip_address}/32"]
  }

  # IKE (UDP 500) from GCP VPN interface 1
  inbound {
    label    = "allow-ike-gcp-ip1"
    action   = "ACCEPT"
    protocol = "UDP"
    ports    = "500"
    ipv4     = ["${google_compute_ha_vpn_gateway.gateway.vpn_interfaces[1].ip_address}/32"]
  }

  # NAT-T (UDP 4500) from GCP VPN interface 1
  inbound {
    label    = "allow-nat-t-gcp-ip1"
    action   = "ACCEPT"
    protocol = "UDP"
    ports    = "4500"
    ipv4     = ["${google_compute_ha_vpn_gateway.gateway.vpn_interfaces[1].ip_address}/32"]
  }

  # SSH from operator CIDR
  inbound {
    label    = "allow-ssh-admin"
    action   = "ACCEPT"
    protocol = "TCP"
    ports    = "22"
    ipv4     = [var.admin_cidr]
  }

  # ICMP from GCP VPC — for ping/connectivity tests
  inbound {
    label    = "allow-icmp-gcp"
    action   = "ACCEPT"
    protocol = "ICMP"
    ipv4     = ["10.20.0.0/16"]
  }

  # iperf3 from GCP VPC — bandwidth tests from probe VM
  inbound {
    label    = "allow-iperf3-gcp"
    action   = "ACCEPT"
    protocol = "TCP"
    ports    = "5201"
    ipv4     = ["10.20.0.0/16"]
  }

  inbound_policy  = "DROP"
  outbound_policy = "ACCEPT"
}
