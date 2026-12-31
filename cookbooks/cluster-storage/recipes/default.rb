# Provision and mount the cluster's storage disks at stable paths for persistent
# volumes (local-path today, the NFS export for the bulk subtree). Mirrors the
# manual setup from plan-zendesk-to-k8s.md Phase 2.4, extended to the SSD tier
# and extra bulk HDDs added later.
#
# SAFETY: the partition and format steps only ever run on a blank disk. Before
# each one, at converge time, ClusterStorage::Disk (libraries/disk.rb) looks for
# signatures on the disk and its partitions:
#   - The volume, by its UUID: both steps are skipped, whatever its label, so
#     re-running chef, listing an already-provisioned disk, or reinstalling the OS
#     while keeping a data disk never reformats live data.
#   - Nothing: the disk is partitioned and formatted.
#   - Only the empty partition step 1 makes: an earlier converge stopped there, so
#     the disk is formatted.
#   - Anything else, or a disk that is missing or can't be read: the converge fails,
#     saying what was found, and the disk is left as it was.

volumes = node['cluster_storage']['volumes']
defaults = node['cluster_storage']['defaults']

# sgdisk (gdisk) + partprobe (parted) drive partition creation; install once.
package %w( gdisk parted ) unless volumes.empty?

volumes.each do |vol|
  by_id       = vol['by_id']
  uuid        = vol['uuid']
  label       = vol['label']
  mount_point = vol['mount_point']

  raise "cluster_storage volume missing 'by_id' (label=#{label.inspect})" if by_id.nil? || by_id.empty?
  raise "cluster_storage volume missing 'uuid' (label=#{label.inspect})" if uuid.nil? || uuid.empty?
  raise "cluster_storage volume missing 'label'" if label.nil? || label.empty?
  raise "cluster_storage volume missing 'mount_point' (label=#{label.inspect})" if mount_point.nil? || mount_point.empty?

  fstype  = vol['fstype'] || defaults['fstype']
  options = vol['mount_options'] || defaults['mount_options']
  reserve = vol['reserved_blocks_percentage'] || defaults['reserved_blocks_percentage']
  subdirs = vol['subdirs'] || []

  disk_device = "/dev/disk/by-id/#{by_id}"
  part_device = "#{disk_device}-part1"

  disk = ClusterStorage::Disk.new(disk_device, uuid: uuid, label: label)

  # 1. Single GPT partition spanning the whole disk; GPT name == label. Waits for
  #    udev to make the partition's by-id link, which the next steps use.
  read_partitions = "partprobe #{disk_device} && udevadm settle"

  execute "partition #{label} disk" do
    command "sgdisk --zap-all #{disk_device} && " \
            "sgdisk -n 1:0:0 -t 1:8300 -c 1:#{label} #{disk_device} && " \
            "#{read_partitions}"
    only_if { disk.state == :blank }
  end

  # An earlier converge can have stopped before the kernel saw the partition.
  execute "read #{label} disk's partitions" do
    command read_partitions
    only_if { disk.state == :partitioned && !::File.exist?(part_device) }
  end

  # 2. Format with a stable label and a pinned UUID.
  mkfs_command =
    if fstype == 'ext4'
      "mkfs.ext4 -m #{reserve} -L #{label} -U #{uuid} #{part_device}"
    else
      "mkfs.#{fstype} -L #{label} #{part_device}"
    end

  execute "format #{label} disk" do
    command mkfs_command
    only_if { disk.state == :partitioned }
  end

  # 3. Mount point and persistent mount by UUID. The fstab entry outlives the
  #    volume's place in the list; remove it by hand (see attributes/default.rb).
  directory mount_point do
    recursive true
    mode '0755'
  end

  mount mount_point do
    device uuid
    device_type :uuid
    fstype fstype
    options options
    action [:mount, :enable]
  end

  # 4. Subtrees on the disk, created AFTER the mount so they live on the disk,
  #    not the underlying root filesystem. The 'nfs' subtree is the only path the
  #    nfs-server cookbook exports; siblings (e.g. bitcoind) are node-local.
  subdirs.each do |sub|
    sub_path = ::File.join(mount_point, sub['path'])

    directory sub_path do
      owner sub['owner'] || 'root'
      group sub['group'] || 'root'
      mode sub['mode'] || '0755'
      recursive true
    end

    # Optional mount-proof sentinel, written INSIDE the subdir on the mounted
    # disk. A `local` Kubernetes PV does not check that its path is a real
    # mountpoint, and these disks mount with `nofail` -- so if a disk fails to
    # mount, kubelet serves the empty root-fs fallback dir instead, which once
    # let bitcoind come up with an empty chainstate. A consumer (e.g. the
    # bitcoind initContainer) asserts this file's presence before using the
    # path: it exists only when the disk is actually mounted, so its absence
    # makes the consumer fail loudly instead of silently running on empty data.
    next unless sub['sentinel']

    sentinel_name = sub['sentinel'].is_a?(String) ? sub['sentinel'] : '.cluster-disk-ok'
    file ::File.join(sub_path, sentinel_name) do
      content "cluster-storage mount marker -- managed by Chef (cluster-storage cookbook).\n" \
              "Presence proves #{mount_point} is mounted; its absence means the disk is not.\n"
      owner sub['owner'] || 'root'
      group sub['group'] || 'root'
      mode '0444'
    end
  end
end

# 5. Keep opted-in HDDs spinning. A drive whose firmware APM level allows
#    spin-down (zendesk's WD10JPVT ships at 96) sleeps after a short idle, and a
#    sleeping drive answers SMART reads without waking but doesn't advance its
#    power-on counter -- which is how tdg5/infrastructure's
#    DiskSmartReadingFrozen alert tells a live reading from the smartctl
#    exporter's cached one. A drive at APM 128 keeps spinning but may park its
#    heads whenever it is briefly idle, which wears them out (zendesk's 4 TB
#    Seagate did it 1,320 times a day). APM 254 is the highest level that still
#    uses APM, and stops both; `-S 0` turns the standby timer off. The drive
#    resets both at power-off, so they're applied by a udev rule on every
#    add/change of the whole disk, matched by its by-id link (69: after
#    60-persistent-storage.rules creates it). With no opted-in volume the rule
#    file is removed.
keep_awake_rules = '/etc/udev/rules.d/69-cluster-storage-keep-awake.rules'
keep_awake = volumes.select { |vol| vol['keep_awake'] }

if keep_awake.empty?
  file keep_awake_rules do
    action :delete
  end
else
  package 'hdparm'

  file keep_awake_rules do
    content "# Managed by Chef (cluster-storage). Keep these drives spinning.\n" +
            keep_awake.map { |vol|
              %(ACTION=="add|change", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", ) +
                %(SYMLINK=="disk/by-id/#{vol['by_id']}", RUN+="/usr/sbin/hdparm -B 254 -S 0 /dev/%k")
            }.join("\n") + "\n"
    mode '0644'
    owner 'root'
    group 'root'
    notifies :run, 'execute[cluster-storage apply keep-awake]', :immediately
  end
end

execute 'cluster-storage apply keep-awake' do
  command 'udevadm control --reload && ' \
          'udevadm trigger --action=change --subsystem-match=block --property-match=DEVTYPE=disk && ' \
          'udevadm settle'
  action :nothing
end
