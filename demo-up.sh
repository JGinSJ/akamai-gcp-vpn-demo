#!/bin/bash
set -e
echo "==> Bringing up VPN demo infrastructure (Dual NVA)..."
terraform apply -var-file=demo.tfvars -auto-approve

echo ""
echo "==> Capturing outputs..."
terraform output -json > .last-outputs.json

echo ""
echo "=================================================="
echo "  DEMO ENVIRONMENT READY — DUAL NVA ACTIVE"
echo "=================================================="
echo "  NVA-1 Public IP  (Primary)   : $(terraform output -raw akamai_nva1_public_ip)"
echo "  NVA-2 Public IP  (Secondary) : $(terraform output -raw akamai_nva2_public_ip)"
echo "  Probe Internal IP            : $(terraform output -raw gcp_probe_internal_ip)"
echo "  PSC API IP                   : $(terraform output -raw psc_googleapis_ip)"
echo "  GCP VPN IP 0                 : $(terraform output -raw gcp_ha_vpn_ip_0)"
echo "  GCP VPN IP 1                 : $(terraform output -raw gcp_ha_vpn_ip_1)"
echo "  iperf3 (from NVA-1)          : $(terraform output -raw iperf3_test_command_nva1)"
echo "  iperf3 (from NVA-2)          : $(terraform output -raw iperf3_test_command_nva2)"
echo "=================================================="
echo ""
echo "NOTE: GCP HA VPN IPs are ephemeral and change on every apply."
echo "      Always use the values above — do not rely on prior outputs."
