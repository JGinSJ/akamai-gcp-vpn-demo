frr version 8.1
frr defaults traditional
hostname ${hostname}
log syslog informational
!
router bgp 65002
  bgp router-id __ROUTER_ID__
  no bgp ebgp-requires-policy
  neighbor ${bgp_tunnel0_peer} remote-as 65001
  neighbor ${bgp_tunnel0_peer} description gcp-tunnel-0
  neighbor ${bgp_tunnel0_peer} timers 10 30
  neighbor ${bgp_tunnel0_peer} update-source vti0
  neighbor ${bgp_tunnel0_peer} ebgp-multihop 2
  neighbor ${bgp_tunnel0_peer} disable-connected-check
  neighbor ${bgp_tunnel1_peer} remote-as 65001
  neighbor ${bgp_tunnel1_peer} description gcp-tunnel-1
  neighbor ${bgp_tunnel1_peer} timers 10 30
  neighbor ${bgp_tunnel1_peer} update-source vti1
  neighbor ${bgp_tunnel1_peer} ebgp-multihop 2
  neighbor ${bgp_tunnel1_peer} disable-connected-check
  address-family ipv4 unicast
    network 10.10.0.0/16
    neighbor ${bgp_tunnel0_peer} activate
    neighbor ${bgp_tunnel0_peer} route-map PREPEND-AS out
    neighbor ${bgp_tunnel1_peer} activate
    neighbor ${bgp_tunnel1_peer} route-map PREPEND-AS out
  exit-address-family
!
route-map PREPEND-AS permit 10
  set as-path prepend 65002 65002
!
line vty
!
