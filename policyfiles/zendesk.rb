name 'zendesk'

default_source :supermarket

cookbook 'brew-cask', path: '../cookbooks/brew-cask'
cookbook 'bash_config', path: '../cookbooks/bash_config'
cookbook 'cluster-storage', path: '../cookbooks/cluster-storage'
cookbook 'config', path: '../cookbooks/config'
cookbook 'exuberant-ctags', path: '../cookbooks/exuberant-ctags'
cookbook 'k3s', path: '../cookbooks/k3s'
cookbook 'kube-prep', path: '../cookbooks/kube-prep'
cookbook 'liquidprompt', path: '../cookbooks/liquidprompt'
cookbook 'nfs-server', path: '../cookbooks/nfs-server'
cookbook 'node-specific', path: '../cookbooks/node-specific'
cookbook 'simple-packages', path: '../cookbooks/simple-packages'
cookbook 'smartd', path: '../cookbooks/smartd'
cookbook 'swap', path: '../cookbooks/swap'
cookbook 'ufw', path: '../cookbooks/ufw'
cookbook 'ups', path: '../cookbooks/ups'
cookbook 'vim_plugins', path: '../cookbooks/vim_plugins'
cookbook 'vim_wrapper', path: '../cookbooks/vim_wrapper'

run_list(
  # Standard interactive shell environment (subset of ubuntu-base; no
  # docker/desktop, server-safe on 26.04).
  'bash_config',
  'config::git',
  'config::sshagent',
  'vim_wrapper',
  'vim_plugins',
  'config::vim',
  'config::tmux',
  'liquidprompt',
  # Host infrastructure.
  'swap::disable',
  'config::sshd',
  'ufw',
  'kube-prep',
  'smartd',
  'cluster-storage',
  'nfs-server',
  'k3s::agent',
  # Follows the UPS through java; only logs for now.
  'ups::client',
  'node-specific::power-on-after-outage'
)

username = 'tdg5'
group = username

default['user'] = {
  email: 'dannyguinther@gmail.com',
  group: group,
  home_directory: '/home/tdg5',
  username: username,
}

default['root_user'] = {
  group: 'root',
  username: 'root',
}

# Storage disks on zendesk, consumed by the cluster-storage cookbook. Each is a
# single-GPT-partition ext4 volume mounted by UUID (defaults,nofail). The
# partition/format steps are guarded, so listing an already-provisioned disk is a
# safe no-op. Held in a local so the k3s required_mounts list below can be
# derived from the same source of truth.
cluster_storage_volumes = [
  # 4 TB bulk HDD (Seagate ST4000DM000), relocated from proxima. Only the 'nfs'
  # subtree is served over NFS; anything else on the disk stays node-local.
  # (bitcoind's block-data sibling was retired with bitcoind on 2026-09-21; the
  # cookbook never deletes a subdir, so its removal from here was paired with a
  # manual wipe.)
  # At its default APM 128 it parked its heads about 1,320 times a day (46,965
  # load cycles by 2026-12-22), so it is held at APM 254, which stops that.
  {
    'by_id' => 'ata-ST4000DM000-1F2168_W3002BF7',
    'uuid' => '0adb1308-714a-4af6-980a-e7b7f22df022',
    'label' => 'cluster-bulk',
    'mount_point' => '/srv/cluster-storage',
    # The export keeps root_squash, so the NFS provisioner's root writes land
    # as nobody:nogroup; the export root must be owned by that user or it
    # can't create per-PVC directories ("mkdir ... permission denied").
    'subdirs' => [
      { 'path' => 'nfs', 'owner' => 'nobody', 'group' => 'nogroup', 'mode' => '0755' },
    ],
    'keep_awake' => true,
  },
  # SSD tier (OCZ Vertex 3, 80 GB). Fast random-IO storage for the shared
  # Postgres instance. (It also held bitcoind's chainstate until bitcoind was
  # retired on 2026-09-21 — this is the disk that once came up unmounted and left
  # that chainstate empty, which is what the k3s mount guard below is for.)
  {
    'by_id' => 'ata-OCZ-VERTEX3_OCZ-Z1NV0AX5ZHN6VSSL',
    'uuid' => '120e6ace-5016-404d-9f61-79b1fd0efc66',
    'label' => 'cluster-ssd',
    'mount_point' => '/srv/cluster-ssd',
    'subdirs' => [
      # The shared Postgres PV's root. The CNPG pod's fsGroup 26 makes kubelet
      # set it to root:26 02775 on every mount, and Postgres (uid 26) needs that
      # group write to create anything beside pgdata. Match it, so a converge
      # doesn't reset it to root:root 0755. gid 26 is 'tape' on Ubuntu.
      { 'path' => 'postgres', 'owner' => 'root', 'group' => 'tape', 'mode' => '02775' },
    ],
  },
  # Bulk HDD #2 (WD WD10EAVS, 1 TB). Node-local dynamic bulk capacity backing the
  # `local-path-bulk` StorageClass; the provisioner creates per-PVC dirs at the
  # mount root, so no pre-created subdirs.
  {
    'by_id' => 'ata-WDC_WD10EAVS-00D7B1_WD-WCAU45839341',
    'uuid' => '3fc28a74-bac3-4cd7-9cac-a02220b048a2',
    'label' => 'cluster-bulk2',
    'mount_point' => '/srv/cluster-storage-2',
  },
  # Bulk HDD #3 (WD WD10JPVT, 1 TB). Second disk behind `local-path-bulk`; the
  # provisioner spreads volumes across this and cluster-bulk2. A 2.5" laptop
  # drive that ships at APM 96 and spins itself down after a short idle, which
  # froze its power-on counter and fired DiskSmartReadingFrozen (2026-12-17);
  # kept spinning (about 1 W idle) instead.
  {
    'by_id' => 'ata-WDC_WD10JPVT-22A1YT0_WD-WX21C6280059',
    'uuid' => '6e74648b-26d1-43a1-beb2-9d6cdda18e1f',
    'label' => 'cluster-bulk3',
    'mount_point' => '/srv/cluster-storage-3',
    'keep_awake' => true,
  },
]
default['cluster_storage']['volumes'] = cluster_storage_volumes

# The hosts that may mount the NFS export: every cluster node, by its node-ip. The
# kubelet mounts an NFS volume from the node its pod runs on, and those pods aren't
# pinned, so a node missing here leaves any that land on it in ContainerCreating.
# Tainted nodes are listed too, since a pod can tolerate a taint. Both the export
# and the ufw rules below are built from this list, and bin/nfs-clients-test.sh
# checks it against the node-ip in every policy.
# The ufw recipe only adds rules: removing a client here also needs, on zendesk,
# `sudo ufw delete allow from <ip> to any port 2049 proto tcp`.
nfs_clients = {
  'zelle' => '192.168.1.122',
  'blackrock' => '192.168.1.184',
  'crackbook' => '192.168.1.124',
  # The NFS provisioner runs on zendesk and mounts the export by this address.
  'zendesk' => '192.168.1.119',
  'iffy' => '192.168.1.111',
  'gal' => '192.168.1.34',
  'bigmac' => '192.168.1.12',
  'boba' => '192.168.1.18',
  'java' => '192.168.1.23',
  'titan-worker-1' => '192.168.1.236',
  'titan-worker-2' => '192.168.1.93',
}

# Export ONLY the nfs subtree, for the cluster's `nfs` StorageClass. NFSv4 clients
# reach this on port 2049, opened by the ufw allow list below.
default['nfs_server']['exports'] = nfs_clients.values.map do |ip|
  {
    'path' => '/srv/cluster-storage/nfs',
    'network' => ip,
    'options' => 'rw,sync,no_subtree_check',
  }
end

# k3s networking: routed pod/service traffic needs FORWARD ACCEPT, and the pod
# (10.42.0.0/16) and service (10.43.0.0/16) CIDRs are trusted for all ports.
default['ufw']['forward_policy'] = 'ACCEPT'
default['ufw']['allow_from'] = ['10.42.0.0/16', '10.43.0.0/16']

# Extend the cookbook default allow list (Chef unions the two) so SSH is
# reachable from the internet and NFSv4 from the clients above:
# the router forwards external 61922 -> this host:22, and the forwarded packet
# keeps the remote client's public source IP, so a LAN-scoped rule would drop it.
# SSH therefore uses `from => 'any'`; everything but NFSv4 stays LAN-scoped. Password
# auth is disabled (config::sshd), so this is key-only exposure. NOTE: `from any`
# also opens port 22 on IPv6 if the host has routable v6. MetalLB's speakers
# gossip over memberlist on 7946 (UDP probes, TCP push/pull), LAN-scoped.
default['ufw']['allow'] = [
  { 'port' => 22,    'proto' => 'tcp', 'from' => 'any', 'comment' => 'SSH (router-forwarded 61922)' },
  { 'port' => 8472,  'proto' => 'udp', 'comment' => 'k3s flannel VXLAN' },
  { 'port' => 10250, 'proto' => 'tcp', 'comment' => 'k3s kubelet' },
  { 'port' => 9100,  'proto' => 'tcp', 'comment' => 'k3s node-exporter scrape' },
  { 'port' => 7946,  'proto' => 'tcp', 'comment' => 'MetalLB memberlist' },
  { 'port' => 7946,  'proto' => 'udp', 'comment' => 'MetalLB memberlist' },
] + nfs_clients.map do |client, ip|
  { 'port' => 2049, 'proto' => 'tcp', 'from' => ip, 'comment' => "NFSv4 (#{client})" }
end

# Declarative k3s node config. Labels mirror what the agent was joined with
# (--node-label); managing them here makes a rebuilt node come up labelled. The
# server URL + secret token stay in the manually-created service env file.
# `node-ip` pins the node to its LAN IPv4 (192.168.1.119; must stay stable, i.e.
# a router DHCP reservation), as every cerberus node does. Unset, k3s also
# auto-detects the host's DHCPv6 address as a secondary node IP; the cluster is
# IPv4-only, and once that v6 lease rotates the kubelet errors on every status
# sync ("failed to validate secondaryNodeIP"). Changing this restarts
# k3s-agent on converge (running pods survive: KillMode=process).
default['k3s']['config'] = {
  'node-ip' => '192.168.1.119',
  'node-label' => ['node-tier=primary', 'storage-node=true'],
}

# Gate k3s-agent startup on every cluster-storage disk being mounted. These disks
# back `local`/local-path PVs, and the agent must not serve an empty root-fs
# fallback dir when a `nofail` disk failed to mount (the failure mode that once
# wiped bitcoind's chainstate). Rendered as RequiresMountsFor in a systemd
# drop-in; `nofail` still keeps the box booting/reachable if a disk is missing.
default['k3s']['required_mounts'] =
  cluster_storage_volumes.map { |vol| vol['mount_point'] }

# PCI address of the PCH device whose AFTERG3_EN bit
# node-specific::power-on-after-outage clears at boot to power back on after an
# outage. Its BIOS already leaves the bit clear; this keeps it so through a CMOS
# reset. Confirmed on the node: `lspci -s 00:1f.0` reads
# "ISA bridge: Intel Corporation C610/X99 series chipset LPC Controller".
default['power_on_after_outage']['pch_pm_device'] = '00:1f.0'

# Files sourced from the generated ~/.bashrc. The template guards each with
# `[ -e <path> ]`, so entries whose file is absent are simply skipped.
default['bash']['bashrc']['extra_sources']['standard bash aliases'] = '~/.bash_aliases'
default['bash']['bashrc']['extra_sources']['extra, env dependent aliases'] = '~/.bash/extra_aliases'
default['bash']['bashrc']['extra_sources']['liquidprompt'] = '/opt/liquidprompt/liquidprompt'
default['bash']['bashrc']['extra_sources']['ssh agent'] = '~/.sshagentrc'

# Hour (UTC) the weekly SMART self-tests start; staggered across the nodes.
default['smartd']['start_hour'] = 5
