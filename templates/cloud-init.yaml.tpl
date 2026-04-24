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
    # base64 encoding avoids YAML escaping issues with heredocs, dollar signs,
    # and special characters in the setup script.
    encoding: b64
    content: ${nva_setup_script}

runcmd:
  # Full output logged to /var/log/cloud-init-output.log on the instance.
  - bash /usr/local/bin/nva-setup.sh
