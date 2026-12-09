# Power a cerberus node back on by itself after a power outage, with no keyboard
# or display. Shared by the bare-metal nodes; each policyfile sets the
# node['power_on_after_outage'] attributes (see attributes/default.rb).
#
# Three parts, each opt-in by attribute:
#   - every node: a one-shot boot service clears the PCH's AFTERG3_EN bit, so the
#     chipset powers on when AC returns after a full loss of power (G3);
#   - laptops: upower lets the battery run flat instead of powering off at 2%, so
#     a long outage still ends in a G3 the chipset recovers from;
#   - Apple laptops: the firmware's AutoBoot flag, which boots the machine when
#     power is connected.

root_username = node['root_user']['username']
root_group = node['root_user']['group']
cfg = node['power_on_after_outage']

# --- Chipset: power on after G3 ---------------------------------------------------
# One-shot at boot. AFTERG3_EN is bit 0 of config offset 0xA4 on every Intel PCH
# in the fleet: GEN_PMCON_3 on the LPC bridge (00:1f.0) for the 6 and 8 Series
# and C610/X99, GEN_PMCON_B on the PMC (00:1f.2) for the 100 Series and later
# (coreboot's bd82x6x/lynxpoint pch.h and skylake pmc.h). Set, the chipset stays
# off when AC returns. Most firmware writes the bit from its own setting on every
# boot, so it is cleared on every boot rather than once.
#
# Bit 1 (PWR_FLR, "power failed") is write-1-to-clear, so it is written as 0 to
# leave it as found. bigmac's `=0:1` mask form would write it back as read and
# clear it. Bit 2 (RTC battery dead) is written back as read. The script logs
# both flags so the journal records boots that followed a power failure.
package 'pciutils'

file '/usr/local/sbin/power-on-after-outage.sh' do
  content <<~SH
    #!/usr/bin/env bash
    # Managed by Chef (node-specific::power-on-after-outage). One-shot at boot.
    set -eu

    dev=#{cfg['pch_pm_device']}
    v=$((0x$(setpci -s "$dev" 0xa4.b)))
    echo "GEN_PMCON 0xa4 on $dev: 0x$(printf '%02x' "$v") (AFTERG3_EN=$((v & 1)) PWR_FLR=$(((v >> 1) & 1)) RTC_BATTERY_DEAD=$(((v >> 2) & 1)))"

    if (( v & 1 )); then
      setpci -s "$dev" "0xa4.b=$(printf '%02x' $((v & ~0x03)))"
      v=$((0x$(setpci -s "$dev" 0xa4.b)))
      if (( v & 1 )); then
        echo "AFTERG3_EN is still set (0x$(printf '%02x' "$v")): the node will stay off after an outage" >&2
        exit 1
      fi
      echo "Cleared AFTERG3_EN: 0x$(printf '%02x' "$v")"
    fi
  SH
  mode '0755'
  owner root_username
  group root_group
end

file '/etc/systemd/system/power-on-after-outage.service' do
  content <<~UNIT
    # Managed by Chef (node-specific::power-on-after-outage).
    [Unit]
    Description=Power back on after a power outage (clear the PCH's AFTERG3_EN)
    After=multi-user.target

    [Service]
    Type=oneshot
    RemainAfterExit=yes
    ExecStart=/usr/local/sbin/power-on-after-outage.sh

    [Install]
    WantedBy=multi-user.target
  UNIT
  mode '0644'
  owner root_username
  group root_group
  notifies :run, 'execute[power-on-after-outage daemon-reload]', :immediately
end

execute 'power-on-after-outage daemon-reload' do
  command 'systemctl daemon-reload'
  action :nothing
end

# :start runs the one-shot on the first converge. Later converges find it
# active (RemainAfterExit) and leave it be; the next boot runs it again.
service 'power-on-after-outage' do
  action [:enable, :start]
end

# --- Laptops: let the battery run flat ------------------------------------------
# A laptop rides out a short outage on its battery. In a long one, upower's
# CriticalPowerAction fires at 2%. With no swap it can neither HybridSleep nor
# Hibernate, so it falls back to PowerOff, a clean shutdown to S5 with the
# battery still connected. That is not a G3, so AFTERG3_EN never applies, and
# the laptop stays off when AC returns unless its EC powers it on at AC attach,
# a business-laptop feature none of these is known to have. Ignore instead lets
# the battery run to its cutoff, so the chipset sees a G3 and boots when AC
# returns.
# The cost is an unclean power-off, which the desktops take on every outage
# anyway. upower only honours Ignore with AllowRiskyCriticalPowerAction.
if cfg['run_battery_flat']
  file '/etc/UPower/UPower.conf.d/60-power-on-after-outage.conf' do
    content <<~CONF
      # Managed by Chef (node-specific::power-on-after-outage).
      [UPower]
      AllowRiskyCriticalPowerAction=true
      CriticalPowerAction=Ignore
    CONF
    mode '0644'
    owner root_username
    group root_group
    notifies :restart, 'service[upower]', :delayed
  end

  service 'upower' do
    action :nothing
  end
end

# --- Apple laptops: AutoBoot ----------------------------------------------------
# On the 2016-and-later MacBook Pros the firmware boots the machine when the lid
# opens or power is connected unless the NVRAM AutoBoot flag is %00 (`nvram
# AutoBoot=%00` in macOS); %03 is the default. Written through efivarfs: four
# attribute bytes and the one-byte value, in a single write, after clearing the
# immutable flag efivarfs sets on every variable. Apple's firmware reports the
# attributes as 0x80000007; efivarfs rejects any bit outside the UEFI mask
# (0x7f) with EINVAL, so only those bits (NV|BS|RT) are written back.
if cfg['apple_autoboot']
  autoboot_efivar = '/sys/firmware/efi/efivars/AutoBoot-7c436110-ab2a-4bbb-a880-fe41995c9f82'

  ruby_block 'power-on-after-outage Apple AutoBoot=%03' do
    block do
      attrs = [::File.binread(autoboot_efivar, 4).unpack1('V') & 0x7f].pack('V')
      shell_out!('chattr', '-i', autoboot_efivar)
      ::File.open(autoboot_efivar, 'wb') { |f| f.syswrite(attrs + "\x03") }
    end
    only_if { ::File.exist?(autoboot_efivar) && ::File.binread(autoboot_efivar)[4..] != "\x03" }
  end
end
