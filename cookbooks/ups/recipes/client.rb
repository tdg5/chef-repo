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

file '/usr/local/sbin/ups-event' do
  content <<~SH
    #!/bin/sh
    # Managed by Chef (ups::client). upssched runs this as the nut user when this
    # node would shut down. It only logs.
    case "$1" in
      on-battery) why='the power has been out for #{node['ups']['client']['act_after_seconds']} seconds' ;;
      low-battery) why='the UPS battery is low' ;;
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
