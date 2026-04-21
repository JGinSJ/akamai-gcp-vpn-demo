#cloud-config
hostname: ${hostname}
manage_etc_hosts: true

ssh_authorized_keys:
  - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGBpz8IlR05L2oqDoujG2hhlQ1ECNjcv3DaN5YclbRCY vpn-demo

users:
  - name: root
    ssh_authorized_keys:
      - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGBpz8IlR05L2oqDoujG2hhlQ1ECNjcv3DaN5YclbRCY vpn-demo

write_files:
  - path: /usr/local/bin/nva-setup.sh
    permissions: '0755'
    encoding: b64
    content: ${nva_setup_script}

runcmd:
  - bash /usr/local/bin/nva-setup.sh
