# Node-specific host prep for `blackrock` -- an HP Pavilion dv7 (2011, i7-2630QM)
# laptop run headless on AC power as a light k3s agent on cerberus. Its battery
# is dead, its fans are driven by the laptop's own embedded controller and its
# LAN is a USB ASIX AX88179 gigabit adapter, not the onboard Realtek RTL8111. It
# needs the USB adapter configured, the lid override, the unused Broadcom Wi-Fi
# kept off, its discrete Radeon held powered down and its console blanked. The
# k3s join + node-token stay manual.

root_username = node['root_user']['username']
root_group = node['root_user']['group']

# --- LAN on the USB adapter ---------------------------------------------------
# The k3s node IP is 192.168.1.184, the router's DHCP reservation for the USB
# adapter (MAC 9c:69:d3:28:71:ea; its kernel name enx9c69d32871ea is derived
# from that MAC, so it is stable). Without this file the adapter only got an
# address from dracut's catch-all zzzz-dracut-default.network. The onboard eno1
# (192.168.1.129, configured by subiquity's 00-installer-config.yaml) is being
# disconnected: it is marked optional so systemd-networkd-wait-online doesn't
# stall boot waiting for a link with no cable, and the USB adapter's DHCP routes
# get a lower metric than eno1's (100) so it carries traffic while both are up.
file '/etc/netplan/60-blackrock-usb-lan.yaml' do
  content <<~YAML
    # Managed by Chef (node-specific::blackrock).
    network:
      version: 2
      ethernets:
        eno1:
          optional: true
        enx9c69d32871ea:
          dhcp4: true
          dhcp4-overrides:
            route-metric: 50
  YAML
  mode '0600'
  owner root_username
  group root_group
  notifies :run, 'execute[blackrock netplan reconfigure]', :immediately
end

# Regenerate the networkd units and reconfigure only the USB adapter, rather
# than `netplan apply`, which touches every interface on a live k3s node. The
# DHCP reservation already gives it the same address, so this only reorders the
# routes. Runs immediately so the network is settled before k3s::agent restarts
# on the new node-ip.
execute 'blackrock netplan reconfigure' do
  command 'netplan generate && networkctl reload && networkctl reconfigure enx9c69d32871ea'
  action :nothing
end

# --- Never suspend on lid close -----------------------------------------------
# Written as a logind drop-in rather than rewriting the shipped logind.conf; all
# three states are covered.
directory '/etc/systemd/logind.conf.d' do
  mode '0755'
  owner root_username
  group root_group
end

file '/etc/systemd/logind.conf.d/10-blackrock-lid.conf' do
  content <<~CONF
    # Managed by Chef (node-specific::blackrock). Ignore the lid switch so
    # closing the lid never suspends this headless node.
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

# --- Modules: radios off, discrete GPU held in runtime power-off ---------------
# Takes effect on the next boot. The BCM4313 Wi-Fi is unused (wired-only node)
# and both of its drivers fail to bring it up anyway: b43 refuses the core
# revision and brcmsmac errors in brcms_up(). bcma and ssb are only the buses
# those two sit on here.
#
# The Radeon HD 6770M (TeraScale 2) is a muxless hybrid-graphics dGPU. `radeon`
# must stay loaded: it is what runtime-suspends the card into D3cold
# (vgaswitcheroo `DynOff`). Blacklisting it would leave the card powered with
# nothing to turn it off. runpm=1 forces that runtime power-off rather than
# relying on the auto (-1) detection. amdgpu cannot drive TeraScale 2 at all, so
# it is blacklisted rather than left loaded for nothing.
file '/etc/modprobe.d/blackrock.conf' do
  content <<~CONF
    # Managed by Chef (node-specific::blackrock).
    blacklist b43
    blacklist brcmsmac
    blacklist bcma
    blacklist ssb
    blacklist amdgpu
    options radeon runpm=1
  CONF
  mode '0644'
  owner root_username
  group root_group
  notifies :run, 'execute[blackrock update-initramfs]', :delayed
end

# The initramfs carries its own copy of /etc/modprobe.d; keep it in step.
execute 'blackrock update-initramfs' do
  command 'update-initramfs -u'
  action :nothing
end

# --- Remove the retired CPU frequency cap ------------------------------------
# Before its heatsink was cleaned and repasted, the cooling could not carry full
# load, so a blackrock-cpu-cap unit held turbo off and the clock at 1.6 GHz. On
# 2026-12-04, after the repaste, all 8 threads at full turbo for 5 minutes
# plateaued at ~75°C (2.5-2.6 GHz), well under the 99°C ACPI critical trip, so
# the cap is gone. Stop and remove the unit, and lift its runtime settings now
# rather than waiting for a reboot, since its oneshot leaves them in place.
service 'blackrock-cpu-cap' do
  action [:stop, :disable]
  only_if { ::File.exist?('/etc/systemd/system/blackrock-cpu-cap.service') }
end

file '/etc/systemd/system/blackrock-cpu-cap.service' do
  action :delete
  notifies :run, 'execute[blackrock daemon-reload]', :immediately
  notifies :run, 'execute[blackrock lift cpu cap]', :immediately
end

execute 'blackrock daemon-reload' do
  command 'systemctl daemon-reload'
  action :nothing
end

execute 'blackrock lift cpu cap' do
  command <<~SH
    echo 0 > /sys/devices/system/cpu/intel_pstate/no_turbo
    for d in /sys/devices/system/cpu/cpu*/cpufreq; do cat "$d/cpuinfo_max_freq" > "$d/scaling_max_freq"; done
  SH
  action :nothing
end

# --- Console blanking via kernel cmdline --------------------------------------
# Blank the internal panel; the node runs headless, and with the lid ignored
# nothing else ever turns the panel or its backlight off.
# Ubuntu sources /etc/default/grub.d/*.cfg from /etc/default/grub.
file '/etc/default/grub.d/99-blackrock.cfg' do
  content %(# Managed by Chef (node-specific::blackrock).\n) +
          %(GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT consoleblank=#{node['blackrock']['consoleblank']}"\n)
  mode '0644'
  owner root_username
  group root_group
  notifies :run, 'execute[blackrock update-grub]', :immediately
end

execute 'blackrock update-grub' do
  command 'update-grub'
  action :nothing
end
