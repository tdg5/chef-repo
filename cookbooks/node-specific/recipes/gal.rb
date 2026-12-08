# Node-specific host prep for `gal` -- a System76 Galago Pro laptop run
# headless as cerberus's dev jig worker. Its LAN is a USB ASIX gigabit
# adapter, not the onboard NIC (which wouldn't reliably do gigabit). It needs
# the USB adapter configured, the lid override and console blanking. The k3s
# join + node-token stay manual.

root_username = node['root_user']['username']
root_group = node['root_user']['group']
usb_nic_mac = node['gal']['usb_nic']['mac']
# The kernel names a USB NIC enx<mac>, so the name is as stable as the MAC.
usb_nic_iface = "enx#{usb_nic_mac.delete(':')}"

# --- LAN on the USB adapter ---------------------------------------------------
# The k3s node IP is the router's DHCP reservation for the USB adapter's MAC.
# The netplan id `usb-eth` matches the one hand-added to subiquity's
# 00-installer-config.yaml at the re-image, so netplan merges the two rather
# than generating a second networkd unit for the same NIC. The onboard
# enp58s0f1 has no cable (that file gives it `dhcp4: false`: a stale onboard
# lease once took gal's replies off the LAN). It is marked optional so
# systemd-networkd-wait-online doesn't fail boot waiting for a link with no
# cable, and the USB adapter's DHCP routes get a lower metric than the default
# (100) so it carries traffic should both ever be cabled.
file '/etc/netplan/60-gal-usb-lan.yaml' do
  content <<~YAML
    # Managed by Chef (node-specific::gal).
    network:
      version: 2
      ethernets:
        enp58s0f1:
          optional: true
        usb-eth:
          dhcp-identifier: mac
          dhcp4: true
          dhcp4-overrides:
            route-metric: 50
          match:
            macaddress: #{usb_nic_mac}
  YAML
  mode '0600'
  owner root_username
  group root_group
  notifies :run, 'execute[gal netplan reconfigure]', :immediately
end

# Regenerate the networkd units and reconfigure only the USB adapter, rather
# than `netplan apply`, which touches every interface on a live k3s node. The
# DHCP reservation gives it the same address, so this only changes the route
# metric. Runs immediately so the network is settled before k3s::agent starts.
execute 'gal netplan reconfigure' do
  command "netplan generate && networkctl reload && networkctl reconfigure #{usb_nic_iface}"
  action :nothing
end

# --- Never suspend on lid close -----------------------------------------------
# Without this the node suspends the moment the lid shuts (it did after the
# re-image, before its first converge). Written as a logind drop-in rather than
# rewriting the shipped logind.conf; all three states are covered.
directory '/etc/systemd/logind.conf.d' do
  mode '0755'
  owner root_username
  group root_group
end

file '/etc/systemd/logind.conf.d/10-gal-lid.conf' do
  content <<~CONF
    # Managed by Chef (node-specific::gal). Ignore the lid switch so closing
    # the lid never suspends this headless node.
    [Login]
    HandleLidSwitch=ignore
    HandleLidSwitchExternalPower=ignore
    HandleLidSwitchDocked=ignore
  CONF
  mode '0644'
  owner root_username
  group root_group
  notifies :restart, 'service[systemd-logind]', :delayed
end

service 'systemd-logind' do
  action :nothing
end

# --- Console blanking via kernel cmdline --------------------------------------
# Blank the internal panel; the node runs headless with the lid shut, and with
# the lid ignored nothing else ever turns the panel or its backlight off.
# Ubuntu sources /etc/default/grub.d/*.cfg from /etc/default/grub.
file '/etc/default/grub.d/99-gal.cfg' do
  content %(# Managed by Chef (node-specific::gal).\n) +
          %(GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT consoleblank=#{node['gal']['consoleblank']}"\n)
  mode '0644'
  owner root_username
  group root_group
  notifies :run, 'execute[gal update-grub]', :immediately
end

execute 'gal update-grub' do
  command 'update-grub'
  action :nothing
end
