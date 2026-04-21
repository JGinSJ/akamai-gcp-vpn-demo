frr version 8.1
frr defaults traditional
hostname ${hostname}
log syslog informational
!
router bgp 65002
  bgp router-id ${nva_public_ip}
  no bgp ebgp-requires-policy
  !
  neighbor ${bgp_tunnel0_peer} remote-as 65001
  neighbor ${bgp_tunnel0_peer} description gcp-tunnel-0
  neighbor ${bgp_tunnel0_peer} timers 10 30
  !
  neighbor ${bgp_tunnel1_peer} remote-as 65001
  neighbor ${bgp_tunnel1_peer} description gcp-tunnel-1
  neighbor ${bgp_tunnel1_peer} timers 10 30
  !
  address-family ipv4 unicast
    network 10.10.0.0/16
    neighbor ${bgp_tunnel0_peer} activate
    neighbor ${bgp_tunnel0_peer} route-map SET-LOCAL-PREF out
    neighbor ${bgp_tunnel1_peer} activate
    neighbor ${bgp_tunnel1_peer} route-map SET-LOCAL-PREF out
  exit-address-family
!
! local-preference ${bgp_local_pref}:
!   NVA-1 = 200 (GCP selects this as preferred path)
!   NVA-2 = 100 (GCP falls back here when NVA-1 DPD triggers)
route-map SET-LOCAL-PREF permit 10
  set local-preference ${bgp_local_pref}
!
line vty
!
