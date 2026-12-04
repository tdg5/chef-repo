# Node-specific host prep for `bigmac` -- a 27" late-2012 iMac (iMac13,2,
# i7-3770) run headless as a light k3s agent on cerberus. It boots Ubuntu from a
# Transcend ESD270C USB SSD; the internal 1 TB HDD is cluster scratch storage.
# It needs the unused Broadcom radios kept off, the 27" panel dark, the SMC's
# sensors loaded for monitoring, its USB boot disk kept awake and trimmed, and
# the chipset told to power back on after an outage. The k3s join + node-token
# stay manual.

root_username = node['root_user']['username']
root_group = node['root_user']['group']

# --- Modules: radios off, Apple SMC sensors on ---------------------------------
# Takes effect on the next boot. The BCM4331 Wi-Fi (b43, on the bcma bus) and
# the Broadcom Bluetooth (btusb) are unused on this wired-only node; the NIC is
# the onboard BCM57766 (tg3), which does not sit on bcma.
file '/etc/modprobe.d/bigmac.conf' do
  content "# Managed by Chef (node-specific::bigmac). Wired-ethernet-only node.\n" +
          node['bigmac']['blacklist_modules'].map { |m| "blacklist #{m}" }.join("\n") + "\n"
  mode '0644'
  owner root_username
  group root_group
  notifies :run, 'execute[bigmac update-initramfs]', :delayed
end

# The initramfs carries its own copy of /etc/modprobe.d; keep it in step.
execute 'bigmac update-initramfs' do
  command 'update-initramfs -u'
  action :nothing
end

# `applesmc` exposes the SMC's fans and board sensors and `coretemp` the CPU
# temps, for `sensors` spot checks and node-exporter's hwmon metrics. Unlike
# crackbook, no mbpfan: the iMac has three fans (CPU, HDD, ODD) and the SMC
# drives them from its own sensors, including the HDD's Apple-firmware
# temperature, while mbpfan would drive every fan from CPU temperature alone.
# Add mbpfan only if a full-load test shows the SMC under-cooling.
sensor_modules = %w( coretemp applesmc )

file '/etc/modules-load.d/bigmac-sensors.conf' do
  content "# Managed by Chef (node-specific::bigmac).\n" +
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

package 'lm-sensors'

# --- USB boot disk: never autosuspend, TRIM via UNMAP --------------------------
# The Transcend ESD270C (ASMedia ASM235CM USB-to-SATA bridge) holds the root
# filesystem, so it is pinned out of USB autosuspend. Its bridge reports the
# SATA SSD's TRIM support, but the kernel leaves provisioning_mode at `full`
# for USB disks, so fstrim fails until it is set to `unmap`. Both rules match
# the drive by USB id, and are written only once the id is set in the
# policyfile (read it from `lsusb` on the installed node).
ssd = node['bigmac']['usb_ssd']

if ssd['id_vendor'] && ssd['id_product']
  file '/etc/udev/rules.d/80-bigmac-usb-ssd.rules' do
    content <<~RULE
      # Managed by Chef (node-specific::bigmac). Transcend ESD270C USB boot SSD.
      ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="#{ssd['id_vendor']}", ATTR{idProduct}=="#{ssd['id_product']}", ATTR{power/control}="on"
      ACTION=="add|change", SUBSYSTEM=="scsi_disk", ATTRS{idVendor}=="#{ssd['id_vendor']}", ATTRS{idProduct}=="#{ssd['id_product']}", ATTR{provisioning_mode}="unmap"
    RULE
    mode '0644'
    owner root_username
    group root_group
    notifies :run, 'execute[bigmac reload udev]', :immediately
  end
end

execute 'bigmac reload udev' do
  command 'udevadm control --reload && ' \
          'udevadm trigger --subsystem-match=usb --action=add && ' \
          'udevadm trigger --subsystem-match=scsi_disk --action=change'
  action :nothing
end

# Ubuntu ships fstrim.timer (weekly) enabled; keep it that way rather than
# mounting with `discard`, so TRIM never interleaves with live I/O on the bridge.
service 'fstrim.timer' do
  action [:enable, :start]
end

# --- Console blanking via kernel cmdline --------------------------------------
# Blank the 27" panel; the box runs headless. Ubuntu sources
# /etc/default/grub.d/*.cfg from /etc/default/grub.
file '/etc/default/grub.d/99-bigmac.cfg' do
  content %(# Managed by Chef (node-specific::bigmac).\n) +
          %(GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT consoleblank=#{node['bigmac']['consoleblank']}"\n)
  mode '0644'
  owner root_username
  group root_group
  notifies :run, 'execute[bigmac update-grub]', :immediately
end

execute 'bigmac update-grub' do
  command 'update-grub'
  action :nothing
end

# --- Boot-time host tuning -----------------------------------------------------
# One-shot at boot:
#
# - Backlight off. The panel is the iMac's largest power draw. Which backlight
#   interface the GTX 675MX exposes under nouveau (acpi_video0, nv_backlight,
#   ...) is unverified, so every one present is turned off.
# - Power back on after an outage. Mac firmware has no BIOS setting for this;
#   macOS's "start up automatically after a power failure" clears the
#   AFTERG3_EN bit (bit 0 of GEN_PMCON_3, config offset 0xA4) on the Intel 7
#   Series PCH's LPC bridge, and the firmware sets it again on every boot. The
#   value:mask form clears bit 0 alone. The LPC bridge's address (00:1f.0) is
#   an assumption to verify with `lspci` on the node.
package 'pciutils'

file '/usr/local/sbin/bigmac-boot-tuning.sh' do
  content <<~SH
    #!/usr/bin/env bash
    # Managed by Chef (node-specific::bigmac). One-shot host tuning at boot.
    set -u

    # Turn the 27" panel's backlight off (headless -- screen unused).
    for bl in /sys/class/backlight/*; do
      [ -w "$bl/bl_power" ]   && echo 4 > "$bl/bl_power"   || true
      [ -w "$bl/brightness" ] && echo 0 > "$bl/brightness" || true
    done

    # Power back on after a power failure: clear AFTERG3_EN on the LPC bridge.
    setpci -s #{node['bigmac']['lpc_bridge']} 0xa4.b=0:1 || true
  SH
  mode '0755'
  owner root_username
  group root_group
end

file '/etc/systemd/system/bigmac-boot-tuning.service' do
  content <<~UNIT
    # Managed by Chef (node-specific::bigmac).
    [Unit]
    Description=bigmac one-shot host tuning (backlight off, power-on after outage)
    After=multi-user.target

    [Service]
    Type=oneshot
    RemainAfterExit=yes
    ExecStart=/usr/local/sbin/bigmac-boot-tuning.sh

    [Install]
    WantedBy=multi-user.target
  UNIT
  mode '0644'
  owner root_username
  group root_group
  notifies :run, 'execute[bigmac daemon-reload]', :immediately
end

execute 'bigmac daemon-reload' do
  command 'systemctl daemon-reload'
  action :nothing
end

service 'bigmac-boot-tuning' do
  action [:enable, :start]
end
