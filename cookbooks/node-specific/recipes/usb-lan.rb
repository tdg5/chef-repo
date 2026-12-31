# The LAN on a USB network adapter, for the cerberus nodes whose only cabled
# adapter is one. Each policyfile sets the node['usb_lan'] attributes (see
# attributes/default.rb).
#
# With a gateway set, the node holds its address, default route and nameservers
# itself and asks no DHCP server for them. The k3s servers do: k3s and etcd bind
# to node-ip, so neither can start without the address. The address is k3s's own
# node-ip, so the two cannot differ. The router's reservation for the adapter
# stays, to keep the address out of its pool. Without a gateway, the adapter uses
# DHCP.

root_username = node['root_user']['username']
root_group = node['root_user']['group']
cfg = node['usb_lan']
mac = cfg['mac'] or raise 'usb-lan: set node[usb_lan][mac]'
gateway = cfg['gateway']
# The name systemd gives a USB adapter, enx<mac>, so it is as stable as the MAC.
iface = "enx#{mac.delete(':')}"

# `set-name` is for the wait at boot as much as for the name. The initramfs calls
# the adapter by its USB port (enp0s20u2c2), and it only becomes enx<mac> after
# netplan has written the interface name systemd-networkd-wait-online waits for.
# Matched by MAC alone, netplan writes the first name and the wait runs into its
# two-minute timeout; matched by the final name alone, it finds no such adapter
# and doesn't wait at all. Given both the MAC and the name, it writes the final
# name.
adapter = {
  'match' => { 'macaddress' => mac },
  'set-name' => iface,
}

if gateway
  node_ip = node['k3s']['config']['node-ip'] or raise 'usb-lan: a gateway needs a k3s node-ip'
  nameservers = node['k3s']['nameservers'].to_a
  raise 'usb-lan: a gateway needs k3s.nameservers' if nameservers.empty?

  adapter.merge!(
    # Said outright, because the installer's file may turn DHCP on for the same
    # netplan id, and a key left out here would keep its value.
    'dhcp4' => false,
    'addresses' => ["#{node_ip}/#{node['ufw']['lan_cidr'].split('/').last}"],
    'routes' => [{ 'to' => 'default', 'via' => gateway, 'metric' => 50 }],
    'nameservers' => { 'addresses' => nameservers },
    # Keep the address while the cable or the switch is out, and take it at boot
    # without them. networkd otherwise drops it as soon as the link goes.
    'ignore-carrier' => true
  )
else
  adapter.merge!(
    'dhcp-identifier' => 'mac',
    'dhcp4' => true,
    'dhcp4-overrides' => { 'route-metric' => 50 }
  )
end

# The unused onboard adapter has no cable. Optional, so the boot doesn't wait for
# it. The metric of 50 above beats its DHCP routes' 100, so the USB adapter
# carries the traffic should both ever be cabled.
netplan_id = cfg['netplan_id'] || iface
ethernets = { netplan_id => adapter }
ethernets[cfg['unused_adapter']] = { 'optional' => true } if cfg['unused_adapter']

# netplan reads every file in /etc/netplan and merges them by id, a later file's
# keys replacing an earlier one's, so this goes over the installer's
# 00-installer-config.yaml. Renaming this file would leave the old one in force:
# delete it in the same change.
file "/etc/netplan/60-#{node['hostname']}-usb-lan.yaml" do
  content "# Managed by Chef (node-specific::usb-lan).\n" +
          YAML.dump('network' => { 'version' => 2, 'ethernets' => ethernets }).delete_prefix("---\n")
  mode '0600'
  owner root_username
  group root_group
  notifies :run, 'execute[usb-lan netplan reconfigure]', :immediately
end

# Regenerate the networkd units and reconfigure only the USB adapter, rather
# than `netplan apply`, which touches every interface on a live k3s node. The
# address goes away and comes back the same within moments. Runs immediately so
# the network is settled before k3s could restart. It can leave chrony's sources
# offline, so a policy that runs this also runs config::chrony-online.
execute 'usb-lan netplan reconfigure' do
  command "netplan generate && networkctl reload && networkctl reconfigure #{iface}"
  action :nothing
end
