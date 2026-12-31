# --- crackbook (2016 MacBookPro13,1 -> cerberus k3s light worker) -------------
# Host-specific tuning consumed by recipes/crackbook.rb. Defaults are the
# expected values for that machine; override per-node in the policyfile. These
# attributes are namespaced and unused by other node-specific recipes (e.g.
# ::gal), so defining them globally here is harmless.

# Realtek RTL8153 USB gigabit adapter -- the node's ONLY NIC (in-kernel r8152
# driver). Pinned out of USB autosuspend (see recipes/crackbook.rb) so
# `powertop --auto-tune` never powers it down, which would drop the node to
# NotReady. Confirmed on the box via `lsusb` (0bda:8153). The rule matches by
# id, so the driver name is irrelevant.
default['crackbook']['usb_nic']['id_vendor'] = '0bda'
default['crackbook']['usb_nic']['id_product'] = '8153'

# Broadcom Wi-Fi/BT kernel modules we deliberately do NOT use (wired-ethernet-
# only node) -- blacklisted so they never load.
default['crackbook']['blacklist_modules'] = %w( brcmfmac brcmfmac_wcc b43 wl btusb )

# consoleblank timeout (seconds) appended to the kernel cmdline; blanks the
# internal panel since the box runs clamshell (lid closed).
default['crackbook']['consoleblank'] = 60

# --- usb-lan (shared by the cerberus nodes on a USB network adapter) ---------
# Consumed by recipes/usb-lan.rb; each policyfile that runs it sets these for its
# node.

# The USB adapter's MAC, which also names the interface (enx<mac>).
default['usb_lan']['mac'] = nil

# The netplan id of the USB adapter in the installer's 00-installer-config.yaml,
# when that file has one, so that netplan merges the two definitions instead of
# writing a second networkd unit for the same adapter. nil uses the interface
# name.
default['usb_lan']['netplan_id'] = nil

# The netplan id of an onboard adapter with no cable, which the boot must not
# wait for. nil if the node has none.
default['usb_lan']['unused_adapter'] = nil

# The LAN's router. Set, the node holds its address (k3s's node-ip), this default
# route and its nameservers (k3s.nameservers) without a DHCP server; nil, the
# adapter uses DHCP. The k3s servers get it from policyfiles/k3s-bare-metal-server.rb.
default['usb_lan']['gateway'] = nil

# --- power-on-after-outage (shared by the bare-metal cerberus nodes) ---------
# Consumed by recipes/power-on-after-outage.rb; each policyfile that runs it
# sets these for its node.

# PCI address of the PCH device holding AFTERG3_EN (config offset 0xA4, bit 0):
# the LPC bridge 00:1f.0 on the 6 and 8 Series and C610/X99, the PMC 00:1f.2 on
# the 100 Series and later.
default['power_on_after_outage']['pch_pm_device'] = '00:1f.0'

# Laptops with a battery: let it run flat in a long outage instead of powering
# off at 2%, so the outage ends in a G3 the chipset recovers from.
default['power_on_after_outage']['run_battery_flat'] = false

# Apple laptops: set the firmware's AutoBoot flag, which boots the machine when
# power is connected.
default['power_on_after_outage']['apple_autoboot'] = false
