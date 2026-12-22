# Keep a brief loss of IPv6 from leaving chrony with no NTP sources.
#
# Ubuntu's chrony package hooks networkd-dispatcher to run `chronyc onoffline`,
# which marks each source online or offline by whether the host has a route to it
# at that moment. The dispatcher runs it when a link becomes routable, which the
# DHCPv4 lease alone satisfies; IPv6 arrives a moment later without changing that
# state, so nothing runs it again until some link next changes state. When chrony
# has resolved every NTP pool to an IPv6 address, as it may on a dual-stack host,
# one `networkctl reconfigure` can leave all of its sources offline for hours.
#
# networkd-dispatcher has no hook for IPv6 coming up, so a timer brings the
# sources back online instead. `online` rather than `onoffline`: it never takes a
# source offline, and chrony only replaces an unreachable source, with an IPv4
# address say, while it is online and being polled.
#
# For nodes whose recipes reconfigure the LAN adapter through netplan. Like
# config::chrony, only acts when chrony's unit is installed.
chrony_unit = 'chrony.service'

if ::File.exist?("/usr/lib/systemd/system/#{chrony_unit}")
  # The `-` keeps a run while chrony is stopped from leaving a failed unit behind.
  systemd_unit 'chrony-online.service' do
    content <<~UNIT
      # Managed by Chef (config::chrony-online). Do not edit by hand.
      [Unit]
      Description=Bring chrony's NTP sources back online
      After=#{chrony_unit}

      [Service]
      Type=oneshot
      ExecStart=-/usr/bin/chronyc online
    UNIT
    action :create
  end

  systemd_unit 'chrony-online.timer' do
    content <<~UNIT
      # Managed by Chef (config::chrony-online). Do not edit by hand.
      [Unit]
      Description=Periodically bring chrony's NTP sources back online

      [Timer]
      OnCalendar=*:0/2
      AccuracySec=10s

      [Install]
      WantedBy=timers.target
    UNIT
    action [:create, :enable, :start]
  end
else
  log "skipping chrony-online: #{chrony_unit} not installed" do
    level :info
  end
end
