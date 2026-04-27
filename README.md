# Akamai ↔ GCP HA VPN Demo — Dual NVA

BGP-routed IPsec site-to-site VPN between Akamai Cloud Computing (Linode) and
Google Cloud Platform. Two NVAs provide active/standby redundancy via eBGP
AS-path prepend. Designed for on-demand demos: bring up in the morning, destroy
at night.

## Architecture

```
┌─────────────────────────────────────┐      ┌──────────────────────────────────┐
│      Akamai Cloud (us-east)         │      │   Google Cloud (us-central1)     │
│                                     │      │                                  │
│  ┌──────────────────────────────┐   │      │  ┌───────────────────────────┐   │
│  │  NVA-1 (Primary)             │   │      │  │  HA VPN Gateway           │   │
│  │  StrongSwan + charon-systemd ├───┼──T0──┼─▶│  IP-0          IP-1       │   │
│  │  swanctl / XFRM interfaces   ├───┼──T1──┼─▶│                           │   │
│  │  FRR BGP AS 65002            │   │      │  └────────────┬──────────────┘   │
│  │  No AS-path prepend (active) │   │      │               │ BGP (4 sessions) │
│  │  MSS clamp 1350 / MTU 1400   │   │      │  ┌────────────▼──────────────┐   │
│  └──────────────────────────────┘   │      │  │  Cloud Router AS 65001    │   │
│              ▲ Failover             │      │  └────────────┬──────────────┘   │
│              ▼                      │      │               │                  │
│  ┌──────────────────────────────┐   │      │  ┌────────────▼──────────────┐   │
│  │  NVA-2 (Secondary)           │   │      │  │  Probe VM (e2-micro)      │   │
│  │  StrongSwan + charon-systemd ├───┼──T2──┼─▶│  iperf3 / net-tools       │   │
│  │  swanctl / XFRM interfaces   ├───┼──T3──┼─▶│  10.20.1.2 (internal)     │   │
│  │  FRR BGP AS 65002            │   │      │  └───────────────────────────┘   │
│  │  AS-path prepend ×2 (standby)│   │      │                                  │
│  │  MSS clamp 1350 / MTU 1400   │   │      │  Cloud NAT  (min 64 ports/VM)    │
│  └──────────────────────────────┘   │      │  PSC 10.20.2.100                 │
│                                     │      │  → private.googleapis.com        │
│  Akamai Firewall (UDP 500/4500)     │      │  VPC 10.20.0.0/16                │
│  VPC 10.10.0.0/16                   │      └──────────────────────────────────┘
└─────────────────────────────────────┘
```

### Tunnel and BGP mapping

| Tunnel | NVA | GCP VPN IF | XFRM iface | if_id | Akamai BGP IP | GCP BGP IP | Role |
|--------|-----|------------|------------|-------|---------------|------------|------|
| T0 | NVA-1 | IF-0 | xfrmi0 | 100 | 169.254.100.1 | 169.254.100.2 | Active |
| T1 | NVA-1 | IF-1 | xfrmi1 | 200 | 169.254.100.5 | 169.254.100.6 | Active |
| T2 | NVA-2 | IF-0 | xfrmi0 | 100 | 169.254.101.1 | 169.254.101.2 | Standby |
| T3 | NVA-2 | IF-1 | xfrmi1 | 200 | 169.254.101.5 | 169.254.101.6 | Standby |

### Key design decisions

- **XFRM interfaces** instead of VTI: the StrongSwan stroke plugin's `mark_in`
  directive is broken on kernel 6.8 (Ubuntu 24.04 / StrongSwan 5.9.13). Inbound
  SAs are not associated with the correct VTI, dropping all inbound ESP. XFRM
  interfaces use `if_id` matching instead of marks and work correctly.
- **charon-systemd** instead of strongswan-starter: `strongswan-starter` manages
  the legacy `charon-starter` process which does not expose a vici socket.
  `charon-systemd` runs charon directly and is required for `swanctl` / vici.
- **eBGP AS-path prepend** for active/standby preference: local-preference is an
  iBGP attribute. Sending it outbound to GCP Cloud Router (an eBGP peer) causes
  a BGP NOTIFICATION and session reset.

---

## Prerequisites

### Tools

- `terraform >= 1.5`
- `gcloud` CLI authenticated:
  ```bash
  gcloud auth application-default login
  ```
- `jq` (used by demo scripts for output parsing)
- SSH key at `~/.ssh/vpn-demo-key` (see First-time Setup)

### GCP

Enable required APIs (replace `YOUR_PROJECT_ID` with your GCP project ID):
```bash
gcloud services enable compute.googleapis.com \
  servicenetworking.googleapis.com \
  bigquery.googleapis.com \
  --project=YOUR_PROJECT_ID
```

Set a budget alert so you are notified if the environment is left running:
1. [console.cloud.google.com/billing](https://console.cloud.google.com/billing) → your billing account → **Budgets & alerts** → **Create budget**
2. Scope to your project, amount **$15 USD**, threshold at **80%**, add your email
3. Click **Save**

### Akamai / Linode

[Create a personal access token](https://www.linode.com/docs/products/tools/api/guides/manage-api-tokens/) in Akamai Cloud Manager (read/write on Linodes, VPCs, and Firewalls is sufficient), then export it:
```bash
export LINODE_TOKEN=<your-token>
```

---

## First-time Setup

1. **Generate the SSH key** (one time only):
   ```bash
   ssh-keygen -t ed25519 -f ~/.ssh/vpn-demo-key -C vpn-demo
   ```

2. **Copy and fill in tfvars:**
   ```bash
   cp demo.tfvars.example demo.tfvars
   ```
   Edit `demo.tfvars` — required values:
   - `gcp_project_id` — your GCP project
   - `admin_cidr` — your workstation IP as `x.x.x.x/32` (find it: `curl -s https://checkip.amazonaws.com`)
   - `ipsec_psk` — generate with `openssl rand -base64 32`
   - `ssh_public_key` — paste the contents of `~/.ssh/vpn-demo-key.pub`

3. **Make scripts executable:**
   ```bash
   chmod +x demo-up.sh demo-down.sh
   ```

4. **Initialize Terraform:**
   ```bash
   terraform init
   ```

---

## Daily Workflow

**Morning (bring up):**
```bash
./demo-up.sh
```
- Loads `~/.ssh/vpn-demo-key` into the SSH agent automatically
- Takes ~3 minutes for Terraform to provision all resources
- Cloud-init then runs in the background — allow **8–10 minutes** for IPsec
  tunnels and BGP to converge before running validation steps
- GCP HA VPN IPs change on every apply — always use the IPs printed by the script

**Evening (tear down):**
```bash
./demo-down.sh
```
- Destroys all billable resources: both NVAs, all 4 tunnels, probe VM, Cloud NAT,
  PSC endpoint
- `terraform.tfstate` is preserved locally — no configuration lost
- Re-apply the next morning to rebuild

---

## Validation

Run these steps in order after `demo-up.sh`. Allow 8–10 minutes post-apply before
starting. SSH uses the key loaded by `demo-up.sh`; no password required.

Set a shell variable for your project ID (used in several commands below):
```bash
PROJECT=$(grep 'gcp_project_id' demo.tfvars | awk -F'"' '{print $2}')
```

### 1. Verify IPsec tunnels on NVA-1

```bash
ssh root@$(terraform output -raw akamai_nva1_public_ip)
swanctl --list-sas
```

Expected: both `gcp-tunnel-0` and `gcp-tunnel-1` show `ESTABLISHED` with
`AES_GCM_16/HMAC_SHA2_512_256/MODP_8192` ESP SAs installed.

### 2. Verify IPsec tunnels on NVA-2

```bash
ssh root@$(terraform output -raw akamai_nva2_public_ip)
swanctl --list-sas
```

Expected: same as NVA-1 — both tunnels `ESTABLISHED`.

### 3. Verify XFRM interfaces are up

On each NVA:
```bash
ip link show xfrmi0
ip link show xfrmi1
```

Expected: both interfaces `UP`, MTU 1400.

### 4. Verify BGP sessions on NVA-1

```bash
vtysh -c "show bgp summary"
```

Expected:
```
Neighbor        V         AS   MsgRcvd   MsgSent   ...  State/PfxRcd
169.254.100.2   4      65001       ...       ...        1
169.254.100.6   4      65001       ...       ...        1
```
Both neighbors in `Established` state with `1` prefix received (10.20.0.0/16).

### 5. Verify BGP sessions on NVA-2

```bash
vtysh -c "show bgp summary"
```

Expected: neighbors `169.254.101.2` and `169.254.101.6`, both `Established`.

### 6. Verify GCP sees all 4 BGP peers

```bash
gcloud compute routers get-status vpn-demo-router \
  --region=us-central1 \
  --project=$PROJECT \
  --format="json" | jq '.result.bgpPeerStatus[] | {name,status,advertisedRoutes}'
```

Expected: all 4 peers show `"status": "UP"`. NVA-2 peers will show the Akamai
prefix (10.10.0.0/16) with a longer AS path (`65002 65002 65002`) than NVA-1
(`65002`), making NVA-1 the preferred path.

### 7. Verify learned routes

On NVA-1:
```bash
ip route show | grep 10.20
```
Expected: `10.20.0.0/16` via `169.254.100.2` (or `169.254.100.6`).

### 8. Verify MSS clamping

```bash
iptables -L FORWARD -n -v | grep TCPMSS
iptables -L INPUT  -n -v | grep TCPMSS
```
Expected: two rules each — one per xfrmi interface — with `--set-mss 1350`.

### 9. Start iperf3 server on the GCP probe VM

```bash
gcloud compute ssh vpn-demo-probe \
  --zone=us-central1-a \
  --tunnel-through-iap \
  --project=$PROJECT \
  -- iperf3 -s -p 5201
```

### 10. Run iperf3 from NVA-1 (active path)

```bash
ssh root@$(terraform output -raw akamai_nva1_public_ip)
iperf3 -c 10.20.1.2 -p 5201 -t 30 -P 4
```

Expected: sustained throughput (typically 200–600 Mbps depending on Linode
instance and region). `-P 4` uses 4 parallel streams.

### 11. Run iperf3 from NVA-2 (standby path)

```bash
ssh root@$(terraform output -raw akamai_nva2_public_ip)
iperf3 -c 10.20.1.2 -p 5201 -t 30 -P 4
```

### 12. Failover demonstration

```bash
# Step 1: Start continuous ping from NVA-2 toward probe
ssh root@$(terraform output -raw akamai_nva2_public_ip)
ping 10.20.1.2

# Step 2: In a separate terminal, stop StrongSwan on NVA-1
ssh root@$(terraform output -raw akamai_nva1_public_ip)
systemctl stop strongswan

# Step 3: Watch GCP reroute via NVA-2. DPD detects failure within ~30s;
#         BGP reconverges within the hold time (60s). The ping from NVA-2
#         continues with a brief interruption.

# Step 4: Confirm GCP now routes via NVA-2 only
gcloud compute routers get-status vpn-demo-router \
  --region=us-central1 --project=$PROJECT \
  --format="json" | jq '.result.bgpPeerStatus[] | {name,status}'

# Step 5: Restore NVA-1 — traffic shifts back automatically
ssh root@$(terraform output -raw akamai_nva1_public_ip)
systemctl start strongswan
```

### 13. Verify PSC endpoint (from probe VM)

```bash
gcloud compute ssh vpn-demo-probe \
  --zone=us-central1-a --tunnel-through-iap --project=$PROJECT \
  -- curl -s --resolve bigquery.googleapis.com:443:10.20.2.100 \
       -H "Authorization: Bearer $(gcloud auth print-access-token)" \
       https://bigquery.googleapis.com/bigquery/v2/projects/$PROJECT/datasets
```

---

## Cost Profile

| Resource | Est. cost (8 hrs/day) | Est. cost (5 days/week) |
|----------|----------------------|------------------------|
| 2× g6-standard-2 Linode | ~$0.30/day | ~$1.50/week |
| GCP e2-micro probe | ~$0.01/day | ~$0.05/week |
| GCP HA VPN (4 tunnels) | ~$0.36/day | ~$1.80/week |
| Cloud NAT | ~$0.01/day | ~$0.05/week |
| **Total** | **~$0.68/day** | **~$3.40/week** |

GCP HA VPN IPs are ephemeral — no reserved IP charges. Running `demo-down.sh`
each evening keeps weekly cost under $4.

---

## PSC DNS

Cloud DNS is not automated in this project. To resolve `*.googleapis.com` to the
PSC IP from within GCP:

```bash
gcloud dns managed-zones create googleapis-private \
  --dns-name="googleapis.com." \
  --visibility=private \
  --networks=vpn-demo-vpc \
  --project=$PROJECT

gcloud dns record-sets create "*.googleapis.com." \
  --zone=googleapis-private \
  --type=A --ttl=300 \
  --rrdatas=10.20.2.100 \
  --project=$PROJECT
```

---

## Troubleshooting

### bgpd not running after cloud-init

**Symptom:** `systemctl status frr` shows `bgpd` not listed in watchfrr, or
`vtysh` reports no BGP process.

**Cause:** FRR's apt post-install hook can start `frr` with the default
`daemons` file (`bgpd=no`) before cloud-init writes the correct one.

**Fix (already applied):** The setup script writes `/etc/frr/daemons` with
`bgpd=yes` immediately after `apt-get install`, runs `systemctl stop frr` to
kill any prematurely started instance, then restarts FRR at the very end after
XFRM interfaces are up.

**Verify:**
```bash
grep bgpd /etc/frr/daemons        # must show bgpd=yes
systemctl status frr              # active (running), watchfrr includes bgpd
```

### BGP not advertising 10.10.0.0/16

**Symptom:** GCP Cloud Router shows no prefixes received from an NVA, or
`vtysh -c "show bgp ipv4 unicast"` shows the network but it is not being
advertised.

**Cause:** FRR only advertises a `network` statement if a matching route exists
in the kernel RIB. Without the blackhole route, 10.10.0.0/16 has no RIB entry
on a freshly booted NVA.

**Fix (already applied):** The setup script adds
`ip route add blackhole 10.10.0.0/16` before `systemctl restart frr`.

**Verify:**
```bash
ip route show | grep blackhole    # blackhole 10.10.0.0/16
vtysh -c "show bgp ipv4 unicast"  # 10.10.0.0/16 with > (best) flag
```

### XfrmInTmplMismatch — inbound ESP dropped

**Symptom:** `swanctl --list-sas` shows tunnels `ESTABLISHED` but no traffic
passes. `cat /proc/net/xfrm_stat` shows `XfrmInTmplMismatch` incrementing.

**Cause:** This was the original failure mode that drove the migration from VTI
to XFRM interfaces. On kernel 6.8 / StrongSwan 5.9.13, the stroke plugin's
`mark_in` directive does not correctly associate inbound SAs with VTI
interfaces. Inbound ESP packets arrive but are dropped by the XFRM policy
engine.

**Fix (already applied):** The entire tunnel stack uses XFRM interfaces
(`type xfrm dev eth0 if_id N`) with `if_id_in`/`if_id_out` in swanctl, which
bypasses the mark matching path entirely.

**If you see this again:** verify `if_id_in` and `if_id_out` are set in
`/etc/swanctl/conf.d/gcp-vpn.conf` and that `ipsec-xfrmi.sh` creates the
interface with the matching `if_id`.

### vici socket not ready — swanctl load fails at startup

**Symptom:** `swanctl --list-conns` returns `Failed to connect to
/run/charon.vici` in journalctl at boot, tunnels do not come up automatically.

**Cause:** `strongswan.service` starts charon asynchronously. Without a wait
loop, `swanctl --load-all` runs before the vici socket exists.

**Fix (already applied):** A systemd drop-in at
`/etc/systemd/system/strongswan.service.d/override.conf` polls
`swanctl --list-conns` in a loop until the socket is ready, then loads all
connections.

**Verify:**
```bash
cat /etc/systemd/system/strongswan.service.d/override.conf
journalctl -u strongswan --no-pager | grep "loaded successfully"
```

### GCP VPN IPs change after every apply — tunnels do not come up

**Symptom:** After `demo-up.sh`, `swanctl --list-sas` shows `CONNECTING` but
never `ESTABLISHED`. The NVA is trying to connect to stale GCP IPs from a
previous apply.

**Cause:** GCP HA VPN gateway IPs are ephemeral. If the Linode instances are
recreated before the GCP gateway, `templatefile()` receives the old IPs. The
`depends_on = [google_compute_ha_vpn_gateway.gateway]` in `main_akamai.tf`
prevents this by ensuring the gateway (and its fresh IPs) exist before the NVA
user_data is rendered.

**Verify:** If tunnels are stuck, check the GCP IPs baked into the NVA:
```bash
grep remote_addrs /etc/swanctl/conf.d/gcp-vpn.conf
terraform output gcp_ha_vpn_ip_0
terraform output gcp_ha_vpn_ip_1
# These must match. If they don't, run terraform apply again.
```
