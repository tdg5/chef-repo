# The node the UPS's USB cable is plugged into: reads the UPS and shares its
# status with ups::client on the other nodes. It never shuts this node down or
# commands the UPS.
#
# The first install of nut-server stalls for a few minutes: its setup script
# waits on services that can't start until ups.conf names a UPS.
root_username = node['root_user']['username']

package %w(nut-client nut-server) do
  options '--no-install-recommends'
  notifies :run, 'execute[clear the failed first start]', :immediately
end

# Installing the package starts NUT before it is configured. It fails five times
# within a second, and systemd then refuses every start for 10 seconds, the ones
# below included.
execute 'clear the failed first start' do
  command 'systemctl stop nut-server nut-monitor; systemctl reset-failed nut-server nut-monitor || true'
  action :nothing
end

{
  'nut.conf' => { mode: 'netserver' },
  'ups.conf' => {
    low_battery: node['ups']['low_battery'],
    ups_name: node['ups']['name'],
    usb: node['ups']['usb'],
  },
  'upsd.conf' => { port: node['ups']['port'] },
  'upsd.users' => { client: node['ups']['client'] },
}.each do |name, vars|
  template "/etc/nut/#{name}" do
    source "#{name}.erb"
    group 'nut'
    mode '0640'
    owner root_username
    variables vars
    notifies :restart, "service[nut-driver@#{node['ups']['name']}]", :delayed if name == 'ups.conf'
    notifies :restart, 'service[nut-server]', :delayed
  end
end

# NUT makes a nut-driver@<name> unit for each UPS in ups.conf by itself, when it
# sees the file change. Running its enumerator here has the unit in place before
# the services below start.
execute 'nut-driver-enumerator' do
  command '/usr/libexec/nut-driver-enumerator.sh --reconfigure'
  not_if { ::File.exist?("/etc/systemd/system/nut-driver.target.wants/nut-driver@#{node['ups']['name']}.service") }
  # It exits 42 when it changed something.
  returns [0, 42]
end

# It can't start while the UPS's cable is out, which is no reason to fail the
# rest of the node's Chef run. systemd keeps retrying it.
service "nut-driver@#{node['ups']['name']}" do
  action [:enable, :start]
  ignore_failure true
end

service 'nut-server' do
  action [:enable, :start]
end

# upsmon is the part of NUT that shuts a machine down. This node rides out an
# outage on its own battery.
service 'nut-monitor' do
  action [:disable, :stop]
end
