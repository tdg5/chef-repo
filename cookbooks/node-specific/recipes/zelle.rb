# Node-specific host prep for `zelle` -- a System76 Gazelle Professional (gazp9)
# laptop run headless on AC power as a light k3s agent on cerberus. Its battery
# is dead, its fans are driven by the laptop's own embedded controller and its
# LAN is a USB ASIX AX88179 gigabit adapter, not the onboard Realtek RTL8111. It
# needs the lid override and console blanking; node-specific::usb-lan configures
# the USB adapter. The k3s join + node-token stay manual.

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
