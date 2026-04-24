#!/bin/bash
set -euo pipefail

# Pre-answer interactive prompts
echo "iptables-persistent iptables-persistent/autosave_v4 boolean true" | debconf-set-selections
echo "iptables-persistent iptables-persistent/autosave_v6 boolean false" | debconf-set-selections
echo "iperf3 iperf3/start_daemon boolean false" | debconf-set-selections

# Install packages
# charon-systemd: provides strongswan.service for direct charon/vici management.
# strongswan-starter is not installed — it only supports the legacy stroke interface
# and does not expose a vici socket compatible with swanctl.
DEBIAN_FRONTEND=noninteractive apt-get update -y
DEBIAN_FRONTEND=noninteractive apt-get install -y \
  strongswan strongswan-pki strongswan-swanctl charon-systemd frr \
  iptables-persistent net-tools iperf3

# IP forwarding and rp_filter required for XFRM routing.
# conf.all must be 0 in addition to per-interface settings — the kernel uses
# the maximum of all.rp_filter and the interface-specific value.
sysctl -w net.ipv4.ip_forward=1
sysctl -w net.ipv4.conf.all.rp_filter=0
sysctl -w net.ipv4.conf.eth0.rp_filter=0
# tcp_mtu_probing detects PMTUD black holes — important for BigQuery/Spanner
# which return large payloads that stall silently if PMTUD is broken.
sysctl -w net.ipv4.tcp_mtu_probing=1
echo "net.ipv4.ip_forward=1" >> /etc/sysctl.conf
echo "net.ipv4.conf.all.rp_filter=0" >> /etc/sysctl.conf
echo "net.ipv4.conf.eth0.rp_filter=0" >> /etc/sysctl.conf
echo "net.ipv4.tcp_mtu_probing=1" >> /etc/sysctl.conf

# Detect public IP (IPv4 forced — Linode returns IPv6 without -4)
PUBLIC_IP=$(curl -4 -s ifconfig.me)

# Write FRR config before any service starts.
# apt post-install hooks can start FRR immediately after installation with the
# default daemons file (bgpd=no). Writing the file here and stopping FRR below
# ensures bgpd=yes is in place before the final restart.
cat > /etc/frr/daemons << 'FRR_DAEMONS_EOF'
zebra=yes
bgpd=yes
ospfd=no
ospf6d=no
ripd=no
ripngd=no
isisd=no
pimd=no
ldpd=no
nhrpd=no
eigrpd=no
babeld=no
sharpd=no
staticd=yes
pbrd=no
bfdd=no
fabricd=no
vrrpd=no
pathd=no
FRR_DAEMONS_EOF

# FRR BGP config — __ROUTER_ID__ replaced at runtime once PUBLIC_IP is known
cat > /etc/frr/frr.conf << FRR_CONF_EOF
${frr_conf}
FRR_CONF_EOF
sed -i "s/__ROUTER_ID__/$PUBLIC_IP/" /etc/frr/frr.conf
chown frr:frr /etc/frr/frr.conf
chmod 640 /etc/frr/frr.conf

# Enable FRR for boot but stop it now — xfrmi interfaces do not exist yet.
# FRR bgpd will fail to bind to xfrmi0/xfrmi1 if started before StrongSwan
# brings the tunnels up. It is restarted at the end of this script after
# the tunnels are established.
systemctl enable frr
systemctl stop frr 2>/dev/null || true

# XFRM interface updown script called by charon on tunnel up/down events.
# XFRM interfaces (type xfrm if_id N) are used instead of VTI because the
# StrongSwan stroke plugin's mark_in directive is broken on kernel 6.8
# (Ubuntu 24.04 / StrongSwan 5.9.13): inbound SAs are not associated with
# the correct VTI, causing all inbound ESP to be dropped. XFRM interfaces
# use if_id matching instead of marks, which works correctly.
# $1=iface $2=local_ip/30 $3=remote_ip/30 $4=if_id
mkdir -p /var/lib/strongswan
cat > /var/lib/strongswan/ipsec-xfrmi.sh << 'UPDOWN_EOF'
#!/bin/bash
IFACE=$1; LOCAL_IP=$2; REMOTE_IP=$3; IF_ID=$4
case "$${PLUTO_VERB}" in
  up-client)
    ip link add $${IFACE} type xfrm dev eth0 if_id $${IF_ID}
    # MTU 1400 provides headroom for ESP + UDP encapsulation overhead.
    # GCP BigQuery and Spanner return large payloads; oversized segments
    # are silently dropped without PMTUD if the interface MTU is too high.
    ip link set $${IFACE} up mtu 1400
    ip addr add $${LOCAL_IP} peer $${REMOTE_IP} dev $${IFACE}
    sysctl -w net.ipv4.conf.$${IFACE}.disable_policy=1
    sysctl -w net.ipv4.conf.$${IFACE}.rp_filter=0
    # Linode uses policy routing table 220 with higher priority than the main
    # table. The BGP peer host route must be in table 220 so the kernel finds
    # it before falling through to the default route.
    ip route add $${REMOTE_IP%%/*}/32 dev $${IFACE} table 220
    # MSS clamp ensures TCP SYN/SYN-ACK negotiate a segment size that fits
    # within the tunnel MTU. Clamping both FORWARD (transit) and INPUT (reply
    # segments terminating on this host) covers all BigQuery/Spanner flows.
    iptables -A FORWARD -o $${IFACE} -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1350
    iptables -A INPUT  -i $${IFACE} -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1350
    ;;
  down-client)
    ip link del $${IFACE} 2>/dev/null || true
    ;;
esac
UPDOWN_EOF
chmod +x /var/lib/strongswan/ipsec-xfrmi.sh

# Prevent charon from installing its own routes into the kernel routing table.
# Charon's auto-installed routes conflict with the explicit host routes added
# by the updown script above.
cat > /etc/strongswan.d/charon-routes.conf << 'CHARON_ROUTES_EOF'
charon {
  install_routes = no
}
CHARON_ROUTES_EOF

# Disable the stroke plugin. charon-systemd does not ship stroke, and loading
# it produces startup errors. swanctl/vici is the correct interface for
# charon-systemd.
cat > /etc/strongswan.d/charon/stroke.conf << 'STROKE_EOF'
charon {
  load = no
}
STROKE_EOF

# swanctl tunnel config loaded via vici on strongswan.service start.
# start_action=start in each child causes charon to initiate the tunnel
# automatically on swanctl --load-all, eliminating the need for explicit
# swanctl --initiate calls (which produce "duplicate CHILD_SA" errors if
# the tunnel is already establishing).
mkdir -p /etc/swanctl/conf.d
cat > /etc/swanctl/conf.d/gcp-vpn.conf << SWANCTL_EOF
connections {
  gcp-tunnel-0 {
    local_addrs  = $PUBLIC_IP
    remote_addrs = ${gcp_vpn_ip_0}
    local {
      auth = psk
      id   = $PUBLIC_IP
    }
    remote {
      auth = psk
      id   = ${gcp_vpn_ip_0}
    }
    version    = 2
    mobike     = no
    proposals  = aes256gcm16-prfsha512-modp2048
    rekey_time = 36000
    dpd_delay  = 30s
    children {
      gcp-tunnel-0 {
        local_ts      = 0.0.0.0/0
        remote_ts     = 0.0.0.0/0
        updown        = "/var/lib/strongswan/ipsec-xfrmi.sh xfrmi0 ${bgp_tunnel0_local}/30 ${bgp_tunnel0_peer}/30 100"
        esp_proposals = aes256gcm16-sha512-modp8192
        mode          = tunnel
        if_id_in      = 100
        if_id_out     = 100
        dpd_action    = restart
        close_action  = restart
        start_action  = start
        rekey_time    = 10800
      }
    }
  }

  gcp-tunnel-1 {
    local_addrs  = $PUBLIC_IP
    remote_addrs = ${gcp_vpn_ip_1}
    local {
      auth = psk
      id   = $PUBLIC_IP
    }
    remote {
      auth = psk
      id   = ${gcp_vpn_ip_1}
    }
    version    = 2
    mobike     = no
    proposals  = aes256gcm16-prfsha512-modp2048
    rekey_time = 36000
    dpd_delay  = 30s
    children {
      gcp-tunnel-1 {
        local_ts      = 0.0.0.0/0
        remote_ts     = 0.0.0.0/0
        updown        = "/var/lib/strongswan/ipsec-xfrmi.sh xfrmi1 ${bgp_tunnel1_local}/30 ${bgp_tunnel1_peer}/30 200"
        esp_proposals = aes256gcm16-sha512-modp8192
        mode          = tunnel
        if_id_in      = 200
        if_id_out     = 200
        dpd_action    = restart
        close_action  = restart
        start_action  = start
        rekey_time    = 10800
      }
    }
  }

  bypass-ssh {
    children {
      bypass-ssh-out {
        local_ts     = 0.0.0.0/0[tcp/22]
        remote_ts    = 0.0.0.0/0
        mode         = pass
        start_action = route
      }
      bypass-ssh-in {
        local_ts     = 0.0.0.0/0
        remote_ts    = 0.0.0.0/0[tcp/22]
        mode         = pass
        start_action = route
      }
    }
  }
}

secrets {
  ike-gcp-0 {
    id     = ${gcp_vpn_ip_0}
    secret = "${ipsec_psk}"
  }
  ike-gcp-1 {
    id     = ${gcp_vpn_ip_1}
    secret = "${ipsec_psk}"
  }
}
SWANCTL_EOF

# Allow inbound ESP from GCP VPN gateway IPs.
# Note: Linode hardware firewall processes before iptables. These rules take
# effect only if the hardware policy is ACCEPT or NAT-T encapsulation is used.
iptables -I INPUT -p esp -s ${gcp_vpn_ip_0} -j ACCEPT
iptables -I INPUT -p esp -s ${gcp_vpn_ip_1} -j ACCEPT
iptables-save > /etc/iptables/rules.v4

# StrongSwan service startup.
# strongswan-starter is disabled — it manages the legacy charon-starter process
# which does not support vici/swanctl. strongswan.service (from charon-systemd)
# runs charon directly and exposes the vici socket at /run/charon.vici.
# The drop-in override waits for the vici socket to be ready before loading
# the swanctl config, avoiding a race between charon startup and swanctl.
systemctl daemon-reload
systemctl disable strongswan-starter --now
mkdir -p /etc/systemd/system/strongswan.service.d
cat > /etc/systemd/system/strongswan.service.d/override.conf << 'EOF'
[Service]
ExecStartPost=
ExecStartPost=/bin/sh -c 'until swanctl --list-conns >/dev/null 2>&1; do sleep 1; done && swanctl --load-all --noprompt'
EOF

systemctl daemon-reload
systemctl enable strongswan
systemctl restart strongswan
sleep 3
swanctl --load-all
sleep 5
swanctl --load-all
sleep 10

# Blackhole route prevents the kernel from using the default route to forward
# 10.10.0.0/16 traffic before BGP converges. Without it, FRR will not
# advertise the network (no matching route in the RIB) and GCP Cloud Router
# will not install a return path.
ip route add blackhole 10.10.0.0/16 2>/dev/null || true

# FRR restart — xfrmi0/xfrmi1 now exist (created by updown on tunnel up),
# so bgpd can bind to them and open BGP sessions to GCP Cloud Router.
systemctl restart frr || true
