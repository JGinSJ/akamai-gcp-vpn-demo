#!/bin/bash
set -e
echo "==> Tearing down VPN demo infrastructure (Dual NVA)..."
terraform destroy -var-file=demo.tfvars -auto-approve
echo ""
echo "All resources destroyed. Run ./demo-up.sh to rebuild."
echo "Note: GCP HA VPN IPs and both NVA public IPs will change on next apply."
