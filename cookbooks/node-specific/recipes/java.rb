# Node-specific host prep for `java` -- a 13" Mid 2012 MacBook Pro
# (MacBookPro9,2, i5-3210M, 16 GB) run headless on wired ethernet as a candidate
# cerberus node. Today it runs an interim Ubuntu on the original Apple HDD,
# pending a SATA SSD. It needs the lid switch ignored, the unused Broadcom
# radios kept off, mbpfan driving the fan, and the panel blanked;
# node-specific::power-on-after-outage tells the chipset to power back on after
# an outage.

root_username = node['root_user']['username']
root_group = node['root_user']['group']

# --- Lid: never suspend on lid close -------------------------------------------
# As on crackbook: a headless laptop must not sleep when its lid shuts. All
# three states are covered so it holds on AC, on battery and "docked".
directory '/etc/systemd/logind.conf.d' do
  mode '0755'
  owner root_username
  group root_group
end

file '/etc/systemd/logind.conf.d/10-java-lid.conf' do
  content <<~CONF
    # Managed by Chef (node-specific::java). Headless laptop: ignore the lid
    # switch so closing the lid never suspends the node.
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

# --- Modules: radios off ------------------------------------------------------
# Takes effect on the next boot. The BCM4331 Wi-Fi (b43, on the bcma bus) has
# no firmware installed and the Broadcom Bluetooth (btusb) is unused; the NIC is
# the onboard BCM57765 (tg3), which does not sit on bcma.
file '/etc/modprobe.d/java.conf' do
  content "# Managed by Chef (node-specific::java). Wired-ethernet-only node.\n" +
          node['java']['blacklist_modules'].map { |m| "blacklist #{m}" }.join("\n") + "\n"
  mode '0644'
  owner root_username
  group root_group
  notifies :run, 'execute[java update-initramfs]', :delayed
end

# The initramfs carries its own copy of /etc/modprobe.d; keep it in step.
execute 'java update-initramfs' do
  command 'update-initramfs -u'
  action :nothing
end

# --- Fan + temperature sensors -------------------------------------------------
# Under Linux the SMC leaves the one fan ("Exhaust") at its 2000 RPM minimum
# (max 6200): on 2026-12-16 four busy loops took the package from 48°C to 96°C
# in four minutes while the fan never left 2000 RPM. So, as on bigmac and
# crackbook, mbpfan drives the fan from the `coretemp` CPU temps on its stock
# curve. `applesmc` exposes the SMC fan and board sensors, and lm-sensors
# provides the `sensors` CLI for spot checks and node-exporter's hwmon metrics.
sensor_modules = %w( coretemp applesmc )

file '/etc/modules-load.d/java-sensors.conf' do
  content "# Managed by Chef (node-specific::java).\n" +
          sensor_modules.join("\n") + "\n"
  mode '0644'
  owner root_username
  group root_group
end

sensor_modules.each do |mod|
  execute "modprobe #{mod}" do
    not_if "lsmod | grep -q '^#{mod}\\b'"
  end
end

package %w( lm-sensors mbpfan )

service 'mbpfan' do
  action [:enable, :start]
end

# --- Kernel cmdline: console blanking ------------------------------------------
# `consoleblank` turns the panel off after that many seconds without console
# input; a key press turns it back on. Ubuntu sources /etc/default/grub.d/*.cfg
# from /etc/default/grub.
file '/etc/default/grub.d/99-java.cfg' do
  content %(# Managed by Chef (node-specific::java).\n) +
          %(GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT consoleblank=#{node['java']['consoleblank']}"\n)
  mode '0644'
  owner root_username
  group root_group
  notifies :run, 'execute[java update-grub]', :immediately
end

execute 'java update-grub' do
  command 'update-grub'
  action :nothing
end
