# Akamai ↔ GCP HA VPN Demo — Dual NVA

Cost-optimized, fully redundant BGP-routed IPsec site-to-site VPN between
Akamai Cloud Computing (Linode) and Google Cloud Platform. Designed for
on-demand demos: bring up in the morning, destroy at night.

## Architecture

```
┌─────────────────────────────────────┐      ┌──────────────────────────────────┐
│      Akamai Cloud (Newark/us-east)  │      │   Google Cloud (us-central1)     │
│                                     │      │                                  │
│  ┌──────────────────────────────┐   │      │  ┌───────────────────────────┐   │
│  │  NVA-1 (Primary)             │   │      │  │  HA VPN Gateway           │   │
│  │  StrongSwan IKEv2            ├───┼──T0──┼─▶│  IP-0          IP-1       │   │
│  │  FRR BGP AS 65002            ├───┼──T1──┼─▶│                           │   │
│  │  BGP local-pref 200          │   │      │  └────────────┬──────────────┘   │
│  │  MSS clamp 1350              │   │      │               │ BGP (4 sessions) │
│  └──────────────────────────────┘   │      │  ┌────────────▼──────────────┐   │
│              ▲ Failover             │      │  │  Cloud Router AS 65001    │   │
│              ▼                      │      │  └────────────┬──────────────┘   │
│  ┌──────────────────────────────┐   │      │               │                  │
│  │  NVA-2 (Secondary)           │   │      │  ┌────────────▼──────────────┐   │
│  │  StrongSwan IKEv2            ├───┼──T2──┼─▶│  Probe VM (e2-micro)      │   │
│  │  FRR BGP AS 65002            ├───┼──T3──┼─▶│  iperf3 / net-tools       │   │
│  │  BGP local-pref 100          │   │      │  └───────────────────────────┘   │
│  │  MSS clamp 1350              │   │      │                                  │
│  └──────────────────────────────┘   │      │  Cloud NAT  (min 64 ports/VM)    │
│                                     │      │  PSC 10.20.2.100                 │
│  Akamai Cloud Firewall              │      │  → private.googleapis.com        │
│  VPC 10.10.0.0/16                   │      │  VPC 10.20.0.0/16                │
└─────────────────────────────────────┘      └──────────────────────────────────┘

T0: NVA-1 → GCP IP-0  BGP 169.254.100.1 <-> 169.254.100.2  (Active)
T1: NVA-1 → GCP IP-1  BGP 169.254.100.5 <-> 169.254.100.6  (Active)
T2: NVA-2 → GCP IP-0  BGP 169.254.101.1 <-> 169.254.101.2  (Standby)
T3: NVA-2 → GCP IP-1  BGP 169.254.101.5 <-> 169.254.101.6  (Standby)
```

### Tunnel / BGP mapping

| Tunnel | NVA | GCP VPN IF | VTI | Mark | Akamai BGP IP | GCP BGP IP | Role |
|--------|-----|-----------|-----|------|--------------|------------|------|
| T0 | NVA-1 | IF-0 | vti0 | 100 | 169.254.100.1 | 169.254.100.2 | Active |
| T1 | NVA-1 | IF-1 | vti1 | 200 | 169.254.100.5 | 169.254.100.6 | Active |
| T2 | NVA-2 | IF-0 | vti0 | 100 | 169.254.101.1 | 169.254.101.2 | Standby |
| T3 | NVA-2 | IF-1 | vti1 | 200 | 169.254.101.5 | 169.254.101.6 | Standby |

## Prerequisites

- `terraform >= 1.5` installed
- `gcloud` CLI authenticated:
  ```bash
  gcloud auth application-default login
  ```
- GCP APIs enabled:
  ```bash
  gcloud services enable compute.googleapis.com \
    servicenetworking.googleapis.com \
    bigquery.googleapis.com \
    billingbudgets.googleapis.com \
    --project=YOUR_PROJECT_ID
  ```
- Linode API token exported:
  ```bash
  export LINODE_TOKEN=<your-token>
  ```
- `jq` installed (used by demo scripts for output parsing)

## Setup

1. Copy the example tfvars and fill in your values:
   ```bash
   cp demo.tfvars.example demo.tfvars
   ```
2. Add `demo.tfvars` to `.gitignore` — it contains the PSK:
   ```bash
   echo "demo.tfvars" >> .gitignore
   ```
3. Generate a strong PSK:
   ```bash
   openssl rand -base64 32
   ```
4. Make scripts executable:
   ```bash
   chmod +x demo-up.sh demo-down.sh
   ```
5. Initialize Terraform:
   ```bash
   terraform init
   ```
6. Preview the plan:
   ```bash
   terraform plan -var-file=demo.tfvars
   ```

## Daily Workflow (Cost Control)

**Morning (bring up):**
```bash
./demo-up.sh
```
- Takes ~10–12 minutes for dual NVA provisioning
- GCP HA VPN IPs change on every apply — always use fresh script output
- Both NVAs are provisioned in parallel — cloud-init runs concurrently

**Evening (tear down):**
```bash
./demo-down.sh
```
- Destroys all billable resources including both NVAs and all 4 tunnels
- `terraform.tfstate` is preserved locally — no configuration lost
- Re-apply the next morning to rebuild

## Validation Steps

**1. Verify IPsec tunnels on NVA-1 (primary):**
```bash
ssh root@<akamai_nva1_public_ip>
sudo ipsec statusall
# Look for BOTH connections showing ESTABLISHED and INSTALLED
# gcp-tunnel-0 and gcp-tunnel-1 must both be ESTABLISHED
```

**2. Verify IPsec tunnels on NVA-2 (secondary):**
```bash
ssh root@<akamai_nva2_public_ip>
sudo ipsec statusall
# Same check — both tunnels should show ESTABLISHED
```

**3. Verify BGP sessions on NVA-1:**
```bash
sudo vtysh -c "show bgp summary"
# Neighbors 169.254.100.2 and 169.254.100.6 — state: Established
sudo vtysh -c "show bgp ipv4 unicast detail"
# Confirm local-preference is 200 on outbound advertisements
```

**4. Verify BGP sessions on NVA-2:**
```bash
sudo vtysh -c "show bgp summary"
# Neighbors 169.254.101.2 and 169.254.101.6 — state: Established
# Confirm local-preference is 100
```

**5. Verify GCP sees all 4 BGP peers:**
```bash
gcloud compute routers get-status vpn-demo-router \
  --region=us-central1 \
  --project=YOUR_PROJECT_ID \
  --format=json | jq '.result.bgpPeerStatus'
# All 4 peers should show status: ESTABLISHED
# NVA-1 peers should show as preferred (higher local-pref)
```

**6. Verify learned routes on each NVA:**
```bash
ip route show
# NVA-1: should see 10.20.0.0/16 via 169.254.100.2
# NVA-2: should see 10.20.0.0/16 via 169.254.101.2
```

**7. SSH to GCP Probe VM via IAP and start iperf3 server:**
```bash
gcloud compute ssh vpn-demo-probe \
  --zone=us-central1-a \
  --tunnel-through-iap \
  --project=YOUR_PROJECT_ID
iperf3 -s -p 5201
```

**8. iperf3 bandwidth test from NVA-1 (active path):**
```bash
ssh root@<akamai_nva1_public_ip>
iperf3 -c <gcp_probe_internal_ip> -p 5201 -t 30 -P 4
# -P 4 = 4 parallel streams for realistic throughput measurement
```

**9. iperf3 bandwidth test from NVA-2 (standby path):**
```bash
ssh root@<akamai_nva2_public_ip>
iperf3 -c <gcp_probe_internal_ip> -p 5201 -t 30 -P 4
# Compare results — both paths should show similar throughput
```

**10. Failover demonstration (recommended for customer demos):**
```bash
# Step 1: Start a continuous ping from NVA-2 toward GCP probe
ssh root@<akamai_nva2_public_ip>
ping <gcp_probe_internal_ip>

# Step 2: In a separate terminal, disable NVA-1 StrongSwan
ssh root@<akamai_nva1_public_ip>
sudo systemctl stop strongswan-starter

# Step 3: Watch GCP reroute traffic via NVA-2 automatically.
#         DPD detects the failure within ~30s and BGP reconverges.
#         The ping from NVA-2 should continue with brief interruption.

# Step 4: Verify GCP now routes via NVA-2 BGP peers only:
gcloud compute routers get-status vpn-demo-router \
  --region=us-central1 --project=YOUR_PROJECT_ID \
  --format=json | jq '.result.bgpPeerStatus'

# Step 5: Restore NVA-1 — traffic shifts back automatically
ssh root@<akamai_nva1_public_ip>
sudo systemctl start strongswan-starter
```

**11. Verify PSC endpoint (from GCP probe via IAP):**
```bash
curl -v --resolve bigquery.googleapis.com:443:10.20.2.100 \
  -H "Authorization: Bearer $(gcloud auth print-access-token)" \
  https://bigquery.googleapis.com/bigquery/v2/projects/YOUR_PROJECT/datasets
```

## PSC DNS Note

Cloud DNS is not automated in this project to keep scope minimal.
To resolve `*.googleapis.com` to the PSC IP from within GCP:

```bash
gcloud dns managed-zones create googleapis-private \
  --dns-name="googleapis.com." \
  --visibility=private \
  --networks=vpn-demo-vpc \
  --project=YOUR_PROJECT_ID

gcloud dns record-sets create "*.googleapis.com." \
  --zone=googleapis-private \
  --type=A --ttl=300 \
  --rrdatas=10.20.2.100 \
  --project=YOUR_PROJECT_ID
```

## Tear Down

```bash
./demo-down.sh
```

> **Warning:** This destroys ALL resources: both NVAs, all 4 tunnels, probe VM,
> Cloud NAT, PSC endpoint, and budget alert. GCP billing stops immediately.
> Re-run `./demo-up.sh` to rebuild the next morning.

## Cost Notes

| Resource | Est. daily cost (8 hrs) |
|----------|------------------------|
| 2× g6-standard-2 Linode | ~$0.30 |
| GCP e2-micro | ~$0.01 |
| GCP HA VPN (4 tunnels) | ~$0.36 |
| Cloud NAT | ~$0.01 |
| **Total** | **< $1.00/day** |

GCP HA VPN IPs are ephemeral — no reserved IP charges apply.

## Cost Control

Budget alerts are not managed by Terraform in this project. Set one manually so you get an email before costs run away:

1. Go to [console.cloud.google.com/billing](https://console.cloud.google.com/billing)
2. Select your billing account → **Budgets & alerts** → **Create budget**
3. Scope it to your project under **Projects**
4. Set amount to **$15 USD** (well above the expected < $1/day demo cost)
5. Add a threshold at **80%** and enter your email under **Manage notifications**
6. Click **Save**

The alert fires once per threshold crossing — it does not stop resources, it just notifies you. If you forget to run `./demo-down.sh` overnight, this is your safety net.
