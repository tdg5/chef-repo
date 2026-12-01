# Node-specific host prep for `blackrock` -- an HP Pavilion dv7 (2011, i7-2630QM)
# laptop run headless on AC power as a light k3s agent on cerberus. Its battery
# is dead, its fans are driven by the laptop's own embedded controller and its
# NIC is the onboard Realtek RTL8111. It needs the lid override, the unused
# Broadcom Wi-Fi kept off, its discrete Radeon held powered down, and its CPU
# clock capped for its weak cooling. The k3s join + node-token stay manual.

root_username = node['root_user']['username']
root_group = node['root_user']['group']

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

# --- CPU frequency cap: the cooling cannot carry full load ---------------------
# The EC fan runs and ramps, but the heatsink cannot shed the i7-2630QM's heat:
# with all 8 threads busy the package passed 93°C in 40 s at stock (turbo) and
# sat at ~94°C at 2.0 GHz with turbo off, with the firmware already throttling,
# 5°C under the ACPI critical trip (99°C, which shuts the box down). RAPL power
# limits are locked by the BIOS, so cap the clock instead: turbo off and
# scaling_max_freq pinned to node['blackrock']['cpu_max_freq_khz'] on every
# boot. Raise it (or drop it) once the heatsink is cleaned and repasted.
max_freq_khz = node['blackrock']['cpu_max_freq_khz']

file '/etc/systemd/system/blackrock-cpu-cap.service' do
  content <<~UNIT
    # Managed by Chef (node-specific::blackrock).
    [Unit]
    Description=blackrock CPU cap (turbo off, max #{max_freq_khz} kHz) for its weak cooling

    [Service]
    Type=oneshot
    RemainAfterExit=yes
    ExecStart=/bin/sh -c 'echo 1 > /sys/devices/system/cpu/intel_pstate/no_turbo'
    ExecStart=/bin/sh -c 'for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_max_freq; do echo #{max_freq_khz} > "$$f"; done'

    [Install]
    WantedBy=multi-user.target
  UNIT
  mode '0644'
  owner root_username
  group root_group
  notifies :run, 'execute[blackrock daemon-reload]', :immediately
  notifies :restart, 'service[blackrock-cpu-cap]', :delayed
end

execute 'blackrock daemon-reload' do
  command 'systemctl daemon-reload'
  action :nothing
end

service 'blackrock-cpu-cap' do
  action [:enable, :start]
end
