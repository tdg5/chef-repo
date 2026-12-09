# Node-specific host prep for `bigmac` -- a 27" late-2012 iMac (iMac13,2,
# i7-3770) run headless as cerberus's jig feature worker. It boots Ubuntu from a
# Transcend ESD270C USB SSD; the internal 1 TB HDD is unused. It needs the
# unused Broadcom radios kept off, the 27" panel dark, mbpfan driving the fan,
# its USB boot disk kept awake and trimmed, and the IOMMU off so the USB
# controller survives; node-specific::power-on-after-outage tells the chipset to
# power back on after an outage. The k3s join + node-token stay manual.

root_username = node['root_user']['username']
root_group = node['root_user']['group']

# --- Modules: radios off ------------------------------------------------------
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

# --- Fan + temperature sensors -------------------------------------------------
# Under Linux the SMC leaves the fan at its 1200 RPM minimum: in the 2026-12-09
# soak, `stress-ng --cpu 8` took the package to 92°C. So, as on crackbook,
# mbpfan drives the fan from the `coretemp` CPU temps, on its stock curve
# (rising from 66°C, full speed from 86°C); under the same load the fan ran at
# about 2600 RPM (max 2640) and the package held 79-80°C. `applesmc` exposes
# the one SMC fan ("Main") and board sensors, and lm-sensors provides the
# `sensors` CLI for spot checks and node-exporter's hwmon metrics.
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

package %w( lm-sensors mbpfan )

service 'mbpfan' do
  action [:enable, :start]
end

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

# --- Kernel cmdline: IOMMU off, console blanking -------------------------------
# `intel_iommu=off`: with VT-d on (Ubuntu's default), the IOMMU faulted a DMA
# read by the 7-series xHCI controller (00:14.0) and the controller died,
# dropping every USB disk, the root SSD included (`DMAR: [DMA Read NO_PASID]
# Request device [00:14.0] fault`, then `xHCI host controller not responding,
# assume dead`). It killed the first installs; with the IOMMU off a 6-hour
# verified fio soak of the SSD ran clean. The installer was booted with it, so
# /etc/default/grub carries it too; this keeps it if that file is reset.
# `consoleblank` turns the 27" panel off after that many seconds without
# console input, and a key press turns it back on: blanking puts nouveau's
# panel output (DP-1) into DPMS Off, which cuts the backlight (checked on the
# node: `setterm --blank force` reads `Off` in
# /sys/class/drm/card0-DP-1/dpms, `--blank poke` reads `On`). nouveau exposes
# no /sys/class/backlight device here, so there is no separate backlight
# control to switch. Ubuntu sources /etc/default/grub.d/*.cfg from
# /etc/default/grub.
file '/etc/default/grub.d/99-bigmac.cfg' do
  content %(# Managed by Chef (node-specific::bigmac).\n) +
          %(GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT intel_iommu=off consoleblank=#{node['bigmac']['consoleblank']}"\n)
  mode '0644'
  owner root_username
  group root_group
  notifies :run, 'execute[bigmac update-grub]', :immediately
end

execute 'bigmac update-grub' do
  command 'update-grub'
  action :nothing
end

# --- Remove the retired boot-tuning unit ---------------------------------------
# Power-on after an outage now comes from node-specific::power-on-after-outage,
# shared with the other bare-metal nodes. This recipe's own one-shot cleared
# AFTERG3_EN with setpci's value:mask form, which writes the write-1-to-clear
# PWR_FLR bit back as read and so erased the record of a power failure. Stop and
# remove it. Stopping the one-shot only marks it inactive; the bit stays clear.
service 'bigmac-boot-tuning' do
  action [:stop, :disable]
  only_if { ::File.exist?('/etc/systemd/system/bigmac-boot-tuning.service') }
end

file '/etc/systemd/system/bigmac-boot-tuning.service' do
  action :delete
  notifies :run, 'execute[bigmac daemon-reload]', :immediately
end

file '/usr/local/sbin/bigmac-boot-tuning.sh' do
  action :delete
end

execute 'bigmac daemon-reload' do
  command 'systemctl daemon-reload'
  action :nothing
end
