# Run scheduled SMART self-tests on every drive (tdg5/infrastructure
# plans/disk-health-alerting, D9): short on Sundays, long once a month.
#
# Self-tests only read. A failed one flips the drive's overall health to FAILED,
# which tdg5/infrastructure's DiskSmartHealthFailed alert reads through
# smartctl-exporter; smartd itself only logs to the journal.
#
# For bare-metal nodes only: the packaged unit doesn't start in a VM.
start_hour = Integer(node['smartd']['start_hour'])

# The long tests start an hour later, so 23 would push them into the next day.
raise "smartd.start_hour must be 0-22, got #{start_hour}" unless (0..22).cover?(start_hour)

package 'smartmontools'

template '/etc/smartd.conf' do
  source 'smartd.conf.erb'
  group node['root_user']['group']
  mode '0644'
  notifies :restart, 'service[smartmontools]', :delayed
  owner node['root_user']['username']
  variables(
    long_hour: format('%02d', start_hour + 1),
    short_hour: format('%02d', start_hour)
  )
end

service 'smartmontools' do
  action [:enable, :start]
end
