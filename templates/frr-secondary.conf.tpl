frr version 8.1
frr defaults traditional
hostname ${hostname}
log syslog informational
!
router bgp 65002
  ! __ROUTER_ID__ is replaced at cloud-init time with the instance public IP
  bgp router-id __ROUTER_ID__
  ! Required — FRR 8.x enforces route policies by default; disable for simplicity
  no bgp ebgp-requires-policy
  neighbor ${bgp_tunnel0_peer} remote-as 65001
  neighbor ${bgp_tunnel0_peer} description gcp-tunnel-0
  ! 20s keepalive / 60s hold — more tolerant of transient tunnel flaps than 10/30
  neighbor ${bgp_tunnel0_peer} timers 20 60
  ! BGP source must be the xfrmi address so packets route back through the tunnel
  neighbor ${bgp_tunnel0_peer} update-source xfrmi0
  ! Peer is not directly connected (tunnel endpoint); multihop 2 + disable check required
  neighbor ${bgp_tunnel0_peer} ebgp-multihop 2
  neighbor ${bgp_tunnel0_peer} disable-connected-check
  neighbor ${bgp_tunnel1_peer} remote-as 65001
  neighbor ${bgp_tunnel1_peer} description gcp-tunnel-1
  neighbor ${bgp_tunnel1_peer} timers 20 60
  neighbor ${bgp_tunnel1_peer} update-source xfrmi1
  neighbor ${bgp_tunnel1_peer} ebgp-multihop 2
  neighbor ${bgp_tunnel1_peer} disable-connected-check
  address-family ipv4 unicast
    ! Advertise the Akamai VPC prefix — requires blackhole 10.10.0.0/16 in RIB
    network 10.10.0.0/16
    neighbor ${bgp_tunnel0_peer} activate
    ! AS-path prepend makes NVA-2 routes less preferred than NVA-1 at GCP.
    ! local-preference was tried first but is an iBGP attribute — sending it
    ! outbound to an eBGP peer (GCP Cloud Router) causes a NOTIFICATION and
    ! session reset. AS-path prepend is the correct eBGP mechanism.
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
