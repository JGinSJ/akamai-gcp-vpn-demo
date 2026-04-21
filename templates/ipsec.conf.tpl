config setup
  charondebug="ike 1, knl 1, cfg 1"

conn %default
  ikeversion=2
  ike=aes256-sha256-modp2048!
  esp=aes256-sha256!
  keyingtries=%forever
  # DPD: detect dead peer within ~30s, restart immediately
  dpdaction=restart
  dpddelay=30s
  dpdtimeout=120s
  rekey=yes
  leftid=${nva_public_ip}
  leftsubnet=10.10.0.0/16
  rightsubnet=10.20.0.0/16
  authby=secret
  auto=start
  mark=%unique

conn gcp-tunnel-0
  right=${gcp_vpn_ip_0}
  leftupdown=/usr/lib/ipsec/_updown_espmark
  # mark 100 is per-instance — same value on NVA-1 and NVA-2 without collision
  leftmark=${vti0_mark}
  rightmark=${vti0_mark}
  vti-interface=vti0
  vti-routing=no

conn gcp-tunnel-1
  right=${gcp_vpn_ip_1}
  leftupdown=/usr/lib/ipsec/_updown_espmark
  # mark 200 is per-instance — same value on NVA-1 and NVA-2 without collision
  leftmark=${vti1_mark}
  rightmark=${vti1_mark}
  vti-interface=vti1
  vti-routing=no
