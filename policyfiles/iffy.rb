name 'iffy'

default_source :supermarket

cookbook 'brew-cask', path: '../cookbooks/brew-cask'
cookbook 'bash_config', path: '../cookbooks/bash_config'
cookbook 'cluster-storage', path: '../cookbooks/cluster-storage'
cookbook 'config', path: '../cookbooks/config'
cookbook 'exuberant-ctags', path: '../cookbooks/exuberant-ctags'
cookbook 'k3s', path: '../cookbooks/k3s'
cookbook 'kube-prep', path: '../cookbooks/kube-prep'
cookbook 'liquidprompt', path: '../cookbooks/liquidprompt'
cookbook 'node-specific', path: '../cookbooks/node-specific'
cookbook 'simple-packages', path: '../cookbooks/simple-packages'
cookbook 'smartd', path: '../cookbooks/smartd'
cookbook 'swap', path: '../cookbooks/swap'
cookbook 'ufw', path: '../cookbooks/ufw'
cookbook 'ups', path: '../cookbooks/ups'
cookbook 'vim_plugins', path: '../cookbooks/vim_plugins'
cookbook 'vim_wrapper', path: '../cookbooks/vim_wrapper'

# A bare-metal cerberus worker (i7-2700K, 8 threads, 30 GiB): the old proxima
# box, re-imaged as Ubuntu 26.04 with the OS on its Crucial m4 SSD. Modelled on
# zendesk, minus the NFS server: iffy's one data disk is node-local scratch.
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

# Storage disks on iffy, consumed by the cluster-storage cookbook; same shape as
# zendesk's (single GPT partition, ext4, mounted by UUID with defaults,nofail).
# Held in a local so the k3s required_mounts list below derives from it.
cluster_storage_volumes = [
  # Bulk HDD #4 (WD WD20EARS, 2 TB). Cluster bulk SCRATCH only: the drive is old
  # (40,707 power-on hours by 2026-11-29), so it must never hold the only copy of
  # anything. Formerly proxima's LUKS disk; its keys were erased and the stale
  # LUKS partition was wiped before the first converge, since the cookbook skips
  # partitioning whenever -part1 already exists. Backs the `local-path-bulk`
  # StorageClass on iffy (tdg5/infrastructure's local-path-bulk values.yaml); the
  # provisioner creates per-PVC dirs at the mount root, so no pre-created subdirs.
  {
    'by_id' => 'ata-WDC_WD20EARS-00MVWB0_WD-WMAZA2144628',
    'uuid' => 'b2e84055-0b98-44c5-ae3d-334e157205d8',
    'label' => 'cluster-bulk4',
    'mount_point' => '/srv/cluster-storage',
  },
]
default['cluster_storage']['volumes'] = cluster_storage_volumes

# k3s networking: routed pod/service traffic needs FORWARD ACCEPT, and the pod
# (10.42.0.0/16) and service (10.43.0.0/16) CIDRs are trusted for all ports.
default['ufw']['forward_policy'] = 'ACCEPT'
default['ufw']['allow_from'] = ['10.42.0.0/16', '10.43.0.0/16']

# The ufw cookbook's default allow list (which Chef unions with this one) leaves
# NFSv4 closed, and iffy serves no NFS. SSH is LAN-only (no router forward).
# node-exporter (9100) is needed from the LAN, not just the pod CIDR: Prometheus
# scrapes the hostNetwork node-exporter at the node's host IP, which flannel
# masquerades to a 192.168.1.x source. MetalLB's hostNetwork speakers gossip over
# memberlist on 7946 (UDP probes, TCP push/pull), LAN-scoped.
default['ufw']['allow'] = [
  { 'port' => 22,    'proto' => 'tcp', 'comment' => 'SSH from LAN' },
  { 'port' => 8472,  'proto' => 'udp', 'comment' => 'k3s flannel VXLAN' },
  { 'port' => 10250, 'proto' => 'tcp', 'comment' => 'k3s kubelet' },
  { 'port' => 9100,  'proto' => 'tcp', 'comment' => 'k3s node-exporter scrape' },
  { 'port' => 7946,  'proto' => 'tcp', 'comment' => 'MetalLB memberlist' },
  { 'port' => 7946,  'proto' => 'udp', 'comment' => 'MetalLB memberlist' },
]

# Declarative k3s node config. The server URL + secret token stay in the
# manually-created k3s-agent.service.env; until k3s is installed, the k3s cookbook
# only writes this config.yaml. `node-ip` pins the node to its LAN IPv4
# (192.168.1.111 on enp5s0; must stay stable, i.e. a router DHCP reservation), as
# every cerberus node does, so k3s doesn't also pick up a rotating DHCPv6 address
# as a secondary node IP.
#
# iffy hosts tdg5/jig's planning runs (tdg5/infrastructure's
# workerpool-jig-plan-workers-iffy.yaml), so it is a dedicated jig-worker node
# like titan-worker-1: the taint keeps everything but that pool, atelet and the
# DaemonSets that tolerate it off the node. The self-set `jig-worker=plan` label
# keeps the cluster's `k3s-agent` Plan off it from registration; the operator
# then sets `node-restriction.kubernetes.io/jig-worker=plan` by `kubectl label`
# (a kubelet cannot set or remove that one itself), which places atelet here
# and lets the dedicated `k3s-jig-worker` Plan upgrade the node.
default['k3s']['config'] = {
  'node-ip' => '192.168.1.111',
  'node-label' => ['jig-worker=plan'],
  'node-taint' => ['jig-worker=plan:NoSchedule'],
}

# Gate k3s-agent startup on every cluster-storage disk being mounted, so a
# `nofail` disk that failed to mount never lets the kubelet serve an empty
# root-fs fallback dir for a local/local-path volume.
default['k3s']['required_mounts'] =
  cluster_storage_volumes.map { |vol| vol['mount_point'] }

# PCI address of the PCH device whose AFTERG3_EN bit
# node-specific::power-on-after-outage clears at boot to power back on after an
# outage. Confirmed on the node: `lspci -s 00:1f.0` reads
# "ISA bridge: Intel Corporation H67 Express Chipset LPC Controller".
default['power_on_after_outage']['pch_pm_device'] = '00:1f.0'

# Files sourced from the generated ~/.bashrc. The template guards each with
# `[ -e <path> ]`, so entries whose file is absent are simply skipped.
default['bash']['bashrc']['extra_sources']['standard bash aliases'] = '~/.bash_aliases'
default['bash']['bashrc']['extra_sources']['extra, env dependent aliases'] = '~/.bash/extra_aliases'
default['bash']['bashrc']['extra_sources']['liquidprompt'] = '/opt/liquidprompt/liquidprompt'
default['bash']['bashrc']['extra_sources']['ssh agent'] = '~/.sshagentrc'

# Hour (UTC) the weekly SMART self-tests start; staggered across the nodes.
default['smartd']['start_hour'] = 6
