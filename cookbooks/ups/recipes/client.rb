# A node that has no battery of its own: follows the UPS over the network from
# ups::server. For now it ONLY LOGS the moment it would shut down
# (`journalctl -t ups-event`); nothing here can power the node off.
#
# Real shutdowns wait until the UPS is known to cut its own output and come back
# with the mains. Without that, a node that shut down cleanly just before the
# power returned would never see it go away, and would stay off.
root_group = node['root_user']['group']
root_username = node['root_user']['username']

package 'nut-client' do
  options '--no-install-recommends'
  notifies :run, 'execute[clear the failed first start]', :immediately
end

# Installing the package starts NUT before it is configured. It fails five times
# within a second, and systemd then refuses every start for 10 seconds, the ones
# below included.
execute 'clear the failed first start' do
  command 'systemctl stop nut-monitor; systemctl reset-failed nut-monitor || true'
  action :nothing
end

# The battery also reads as low while it recharges after an outage, with the
# mains back on. Shutting down then would be wrong, so the script acts on a low
# battery only when the UPS is on battery at that moment. Missing a real shutdown
# is worse than an early one, though, so what can't be ruled out counts as real.
file '/usr/local/sbin/ups-event' do
  content <<~SH
    #!/bin/sh
    # Managed by Chef (ups::client). upssched runs this as the nut user when the
    # power goes out, when it has been out for a while and when the battery gets
    # low. It decides whether this node would shut down, and only logs.

    # The UPS's status words, such as "OB DISCHRG LB". Empty when they can't be
    # read: the server is unreachable or has lost the UPS.
    read_status() {
      status=$(timeout 10 upsc '#{node['ups']['name']}@#{node['ups']['server']}:#{node['ups']['port']}' ups.status 2>/dev/null) || status=''
    }

    # Whether the status has the word $1.
    has() {
      case " $status " in
        *" $1 "*) return 0 ;;
      esac
      return 1
    }

    case "$1" in
      # The timer is dropped when the power comes back, so it needs no check.
      on-battery) why='the power has been out for #{node['ups']['client']['act_after_seconds']} seconds' ;;
      low-battery)
        read_status
        if has FSD; then
          # The UPS is about to cut its output, whether or not the mains is on.
          why="the UPS battery is low and a shutdown has been ordered ($status)"
        elif has OB; then
          why="the UPS battery is low ($status)"
        elif [ -z "$status" ]; then
          # The server said "low battery" seconds ago and is now silent, which is
          # what an outage looks like when the server or the network goes first.
          why='the UPS battery is low and its status can no longer be read'
        else
          exec logger -t ups-event -p daemon.notice "the UPS battery is low but it is not on battery ($status), so not shutting down"
        fi
        ;;
      # NUT reports a low battery once, until it is no longer low. If that was on
      # mains power, before this outage, it was ignored and won't come again. When
      # the status can't be read, the on-battery timer still covers the outage.
      power-out)
        read_status
        has OB && has LB || exit 0
        why="the power went out with the UPS battery already low ($status)"
        ;;
      *) why="unknown event '$1'" ;;
    esac
    exec logger -t ups-event -p daemon.warning "would shut down now: $why (log only)"
  SH
  group root_group
  mode '0755'
  owner root_username
end

{
  'nut.conf' => { mode: 'netclient' },
  'upsmon.conf' => {
    client: node['ups']['client'],
    port: node['ups']['port'],
    server: node['ups']['server'],
    ups_name: node['ups']['name'],
  },
  'upssched.conf' => { act_after: node['ups']['client']['act_after_seconds'] },
}.each do |name, vars|
  template "/etc/nut/#{name}" do
    source "#{name}.erb"
    group 'nut'
    mode '0640'
    owner root_username
    variables vars
    notifies :restart, 'service[nut-monitor]', :delayed
  end
end

service 'nut-monitor' do
  action [:enable, :start]
end
