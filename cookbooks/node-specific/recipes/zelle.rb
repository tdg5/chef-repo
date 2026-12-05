# Node-specific host prep for `zelle` -- a System76 Gazelle Professional (gazp9)
# laptop run headless on AC power as a light k3s agent on cerberus. Its battery
# is dead, its fans are driven by the laptop's own embedded controller and its
# LAN is a USB ASIX AX88179 gigabit adapter, not the onboard Realtek RTL8111. It
# needs the USB adapter configured, the lid override and console blanking. The
# k3s join + node-token stay manual.

root_username = node['root_user']['username']
root_group = node['root_user']['group']

# --- LAN on the USB adapter ---------------------------------------------------
# The k3s node IP is 192.168.1.122, the router's DHCP reservation for the USB
# adapter (MAC 9c:69:d3:bd:b8:72; its kernel name enx9c69d3bdb872 is derived
# from that MAC, so it is stable). The netplan id `usb-eth` matches the one
# hand-added to subiquity's 00-installer-config.yaml when the adapter went in,
# so netplan merges the two rather than generating a second networkd unit for
# the same NIC. The onboard enp4s0f2 (192.168.1.89) is disconnected: it is
# marked optional so systemd-networkd-wait-online doesn't fail boot waiting for
# a link with no cable, and the USB adapter's DHCP routes get a lower metric
# than enp4s0f2's (100) so it carries traffic should both ever be cabled.
file '/etc/netplan/60-zelle-usb-lan.yaml' do
  content <<~YAML
    # Managed by Chef (node-specific::zelle).
    network:
      version: 2
      ethernets:
        enp4s0f2:
          optional: true
        usb-eth:
          dhcp-identifier: mac
          dhcp4: true
          dhcp4-overrides:
            route-metric: 50
          match:
            macaddress: 9c:69:d3:bd:b8:72
  YAML
  mode '0600'
  owner root_username
  group root_group
  notifies :run, 'execute[zelle netplan reconfigure]', :immediately
end

# Regenerate the networkd units and reconfigure only the USB adapter, rather
# than `netplan apply`, which touches every interface on a live k3s node. The
# DHCP reservation gives it the same address, so this only changes the route
# metric. Runs immediately so the network is settled before k3s::agent restarts
# on the new node-ip.
execute 'zelle netplan reconfigure' do
  command 'netplan generate && networkctl reload && networkctl reconfigure enx9c69d3bdb872'
  action :nothing
end

# --- Never suspend on lid close -----------------------------------------------
# Without this the node suspends the moment the lid shuts (it dropped off the
# network that way before its first converge). Written as a logind drop-in
# rather than rewriting the shipped logind.conf; all three states are covered.
directory '/etc/systemd/logind.conf.d' do
  mode '0755'
  owner root_username
  group root_group
end

file '/etc/systemd/logind.conf.d/10-zelle-lid.conf' do
  content <<~CONF
    # Managed by Chef (node-specific::zelle). Ignore the lid switch so closing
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
file '/etc/default/grub.d/99-zelle.cfg' do
  content %(# Managed by Chef (node-specific::zelle).\n) +
          %(GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT consoleblank=#{node['zelle']['consoleblank']}"\n)
  mode '0644'
  owner root_username
  group root_group
  notifies :run, 'execute[zelle update-grub]', :immediately
end

execute 'zelle update-grub' do
  command 'update-grub'
  action :nothing
end
