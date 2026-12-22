# Keep a brief loss of IPv6 from leaving chrony with no NTP sources.
#
# Ubuntu's chrony package hooks networkd-dispatcher to run `chronyc onoffline`,
# which marks each source online or offline by whether the host has a route to it
# at that moment. The dispatcher runs it when a link becomes routable, which the
# DHCPv4 lease alone satisfies; IPv6 arrives a moment later without changing that
# state, so nothing runs it again. When chrony has resolved every NTP pool to an
# IPv6 address, as it may on a dual-stack host, one `networkctl reconfigure`
# takes all of its sources offline for good.
#
# networkd-dispatcher has no hook for IPv6 coming up, so a timer repeats the
# command instead. It changes nothing while every source's state is already
# right, and it recovers from any other route flap too.
#
# Like config::chrony, only acts when chrony's unit is installed.
chrony_unit = 'chrony.service'

if ::File.exist?("/usr/lib/systemd/system/#{chrony_unit}")
  # Requisite, not Requires: never start a chrony that was stopped on purpose.
  systemd_unit 'chrony-onoffline.service' do
    content <<~UNIT
      # Managed by Chef (config::chrony-onoffline). Do not edit by hand.
      [Unit]
      Description=Set chrony's NTP sources online or offline by current routes
      Requisite=#{chrony_unit}
      After=#{chrony_unit}

      [Service]
      Type=oneshot
      ExecStart=/usr/bin/chronyc onoffline
    UNIT
    action :create
  end

  systemd_unit 'chrony-onoffline.timer' do
    content <<~UNIT
      # Managed by Chef (config::chrony-onoffline). Do not edit by hand.
      [Unit]
      Description=Periodically set chrony's NTP sources online or offline

      [Timer]
      OnCalendar=*:0/2
      AccuracySec=10s

      [Install]
      WantedBy=timers.target
    UNIT
    action [:create, :enable, :start]
  end
else
  log "skipping chrony-onoffline: #{chrony_unit} not installed" do
    level :info
  end
end
