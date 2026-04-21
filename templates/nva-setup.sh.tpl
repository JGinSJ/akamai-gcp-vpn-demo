#!/bin/bash
set -euo pipefail

# Pre-answer interactive prompts
echo "iptables-persistent iptables-persistent/autosave_v4 boolean true" | debconf-set-selections
echo "iptables-persistent iptables-persistent/autosave_v6 boolean false" | debconf-set-selections
echo "iperf3 iperf3/start_daemon boolean false" | debconf-set-selections

# Install packages
DEBIAN_FRONTEND=noninteractive apt-get update -y
DEBIAN_FRONTEND=noninteractive apt-get install -y \
  strongswan strongswan-pki frr \
  iptables-persistent net-tools iperf3

# IP forwarding and rp_filter on eth0 (required for VTI routing)
sysctl -w net.ipv4.ip_forward=1
sysctl -w net.ipv4.conf.eth0.rp_filter=0
echo "net.ipv4.ip_forward=1" >> /etc/sysctl.conf
echo "net.ipv4.conf.eth0.rp_filter=0" >> /etc/sysctl.conf

# Detect public IP (IPv4 forced — Linode returns IPv6 without -4)
PUBLIC_IP=$(curl -4 -s ifconfig.me)

# VTI updown script — Google-validated pattern (sruffilli/fast-onprem-lab)
# $1 = interface name (vti0/vti1), $2 = local BGP IP/30, $3 = peer BGP IP/30
# PLUTO_* env vars are set by StrongSwan charon at tunnel up/down time.
mkdir -p /var/lib/strongswan
cat > /var/lib/strongswan/ipsec-vti.sh << 'UPDOWN_EOF'
#!/bin/bash
set -o nounset
set -o errexit

IP=$(which ip)
IPTABLES=$(which iptables)

# Derive fixed VTI key from interface name — must match mark= in ipsec.conf
case "$1" in
  vti0) KEY=100 ;;
  vti1) KEY=200 ;;
  *) echo "Unknown VTI interface: $1" >&2; exit 1 ;;
esac

case "$PLUTO_VERB" in
  up-client)
    $IP link add "$1" type vti \
      local "$PLUTO_ME" \
      remote "$PLUTO_PEER" \
      okey "$KEY" \
      ikey "$KEY"
    sysctl -w "net.ipv4.conf.$1.disable_policy=1"
    sysctl -w "net.ipv4.conf.$1.rp_filter=0"
    $IP addr add "$2" dev "$1"
    $IP link set "$1" up mtu 1450
    $IP route add "$${3%%/*}/32" dev "$1" table 220
    $IP route add "$${3%%/*}/32" dev "$1"
    $IPTABLES -t mangle -A FORWARD -o "$1" \
      -p tcp -m tcp --tcp-flags SYN,RST SYN \
      -j TCPMSS --set-mss 1350
    ;;
  down-client)
    $IP route del "$${3%%/*}/32" dev "$1" table 220 2>/dev/null || true
    $IP link del "$1" 2>/dev/null || true
    $IPTABLES -t mangle -D FORWARD -o "$1" \
      -p tcp -m tcp --tcp-flags SYN,RST SYN \
      -j TCPMSS --set-mss 1350 2>/dev/null || true
    ;;
esac
UPDOWN_EOF
chmod +x /var/lib/strongswan/ipsec-vti.sh

# Prevent charon from installing its own routes (conflicts with VTI routing)
cat > /etc/strongswan.d/vti.conf << 'VTI_CONF_EOF'
charon {
  install_routes = no
}
VTI_CONF_EOF

# StrongSwan ipsec.conf
# exclude-ssh passthrough conns before tunnel conns — SSH must not be tunneled
cat > /etc/ipsec.conf << IPSEC_EOF
config setup
  charondebug="ike 1, knl 1, cfg 1"

conn %default
  ikelifetime=600m
  keylife=180m
  rekeymargin=3m
  keyingtries=3
  keyexchange=ikev2
  mobike=no
  ike=aes256gcm16-sha512-modp2048!
  esp=aes256gcm16-sha512-modp8192!
  authby=psk
  leftsubnet=0.0.0.0/0
  rightsubnet=0.0.0.0/0
  type=tunnel
  auto=start
  dpdaction=restart
  closeaction=restart

conn exclude-ssh
  left=%any
  right=%any
  leftprotoport=tcp/22
  rightprotoport=%any
  type=passthrough
  auto=route

conn exclude-ssh-return
  left=%any
  right=%any
  leftprotoport=%any
  rightprotoport=tcp/22
  type=passthrough
  auto=route

conn gcp-tunnel-0
  left=$PUBLIC_IP
  leftid=$PUBLIC_IP
  right=${gcp_vpn_ip_0}
  mark=100
  leftupdown="/var/lib/strongswan/ipsec-vti.sh vti0 ${bgp_tunnel0_local}/30 ${bgp_tunnel0_peer}/30"

conn gcp-tunnel-1
  left=$PUBLIC_IP
  leftid=$PUBLIC_IP
  right=${gcp_vpn_ip_1}
  mark=200
  leftupdown="/var/lib/strongswan/ipsec-vti.sh vti1 ${bgp_tunnel1_local}/30 ${bgp_tunnel1_peer}/30"
IPSEC_EOF

# StrongSwan secrets
cat > /etc/ipsec.secrets << SECRETS_EOF
$PUBLIC_IP ${gcp_vpn_ip_0} : PSK "${ipsec_psk}"
$PUBLIC_IP ${gcp_vpn_ip_1} : PSK "${ipsec_psk}"
SECRETS_EOF
chmod 600 /etc/ipsec.secrets

# Allow inbound ESP from GCP VPN gateway IPs
# Note: Linode hardware firewall processes before iptables, so this only helps
# if the hardware firewall policy is changed to ACCEPT or NAT-T is in use.
iptables -I INPUT -p esp -s ${gcp_vpn_ip_0} -j ACCEPT
iptables -I INPUT -p esp -s ${gcp_vpn_ip_1} -j ACCEPT
iptables-save > /etc/iptables/rules.v4

# FRR daemons — enable BGP
sed -i 's/^bgpd=no/bgpd=yes/' /etc/frr/daemons

# FRR BGP config — content rendered by Terraform from frr-primary/secondary.conf.tpl
# __ROUTER_ID__ is replaced at runtime once PUBLIC_IP is known
cat > /etc/frr/frr.conf << FRR_CONF_EOF
${frr_conf}
FRR_CONF_EOF
sed -i "s/__ROUTER_ID__/$PUBLIC_IP/" /etc/frr/frr.conf
chown frr:frr /etc/frr/frr.conf
chmod 640 /etc/frr/frr.conf

# Service startup — StrongSwan brings up VTI interfaces via updown script on tunnel
# establishment; FRR starts after to find vti0/vti1 already present for BGP peering.
systemctl daemon-reload
systemctl enable frr
systemctl enable strongswan-starter
systemctl restart strongswan-starter
sleep 10
systemctl restart frr
