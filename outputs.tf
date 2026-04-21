output "gcp_ha_vpn_ip_0" {
  description = "GCP HA VPN Gateway interface 0 external IP — ephemeral, changes on every apply."
  value       = google_compute_ha_vpn_gateway.gateway.vpn_interfaces[0].ip_address
  sensitive   = true
}

output "gcp_ha_vpn_ip_1" {
  description = "GCP HA VPN Gateway interface 1 external IP — ephemeral, changes on every apply."
  value       = google_compute_ha_vpn_gateway.gateway.vpn_interfaces[1].ip_address
  sensitive   = true
}

output "akamai_nva1_public_ip" {
  description = "NVA-1 (primary) public IPv4 — IKE initiator for tunnels T0 and T1."
  value       = tolist(linode_instance.nva1.ipv4)[0]
  sensitive   = true
}

output "akamai_nva2_public_ip" {
  description = "NVA-2 (secondary) public IPv4 — IKE initiator for tunnels T2 and T3."
  value       = tolist(linode_instance.nva2.ipv4)[0]
  sensitive   = true
}

output "gcp_probe_internal_ip" {
  description = "Internal IP of the GCP e2-micro probe VM used for iperf3 tests."
  value       = google_compute_instance.probe.network_interface[0].network_ip
}

output "psc_googleapis_ip" {
  description = "Private Service Connect IP for Google APIs (static at 10.20.2.100)."
  value       = "10.20.2.100"
}

output "iperf3_test_command_nva1" {
  description = "iperf3 command to run from NVA-1 (primary path) toward the GCP probe VM."
  value       = "iperf3 -c ${google_compute_instance.probe.network_interface[0].network_ip} -p 5201 -t 30 -P 4"
}

output "iperf3_test_command_nva2" {
  description = "iperf3 command to run from NVA-2 (standby path) toward the GCP probe VM."
  value       = "iperf3 -c ${google_compute_instance.probe.network_interface[0].network_ip} -p 5201 -t 30 -P 4"
}
