# Node-specific host prep for `zelle` -- a System76 Gazelle Professional (gazp9)
# laptop run headless on AC power as a light k3s agent on cerberus. Its battery
# is dead, its fans are driven by the laptop's own embedded controller and its
# NIC is the onboard Realtek RTL8111, so unlike crackbook it needs only the lid
# override. The k3s join + node-token stay manual.

root_username = node['root_user']['username']
root_group = node['root_user']['group']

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
