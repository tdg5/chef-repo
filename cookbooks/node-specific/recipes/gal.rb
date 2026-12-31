# Node-specific host prep for `gal` -- a System76 Galago Pro laptop run
# headless as cerberus's dev jig worker. Its LAN is a USB ASIX gigabit
# adapter, not the onboard NIC (which wouldn't reliably do gigabit). It needs
# the lid override and console blanking; node-specific::usb-lan configures the
# USB adapter. The k3s join + node-token stay manual.

root_username = node['root_user']['username']
root_group = node['root_user']['group']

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
