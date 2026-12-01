name 'blackrock'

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
cookbook 'swap', path: '../cookbooks/swap'
cookbook 'ufw', path: '../cookbooks/ufw'
cookbook 'vim_plugins', path: '../cookbooks/vim_plugins'
cookbook 'vim_wrapper', path: '../cookbooks/vim_wrapper'

# A bare-metal cerberus worker: an HP Pavilion dv7 (2011) laptop with an
# i7-2630QM (4C/8T, Sandy Bridge) and 16 GiB of DDR3. Ubuntu 26.04 on its
# 240 GB Intel 530 SSD, with the root LV grown across the whole PV; its second
# bay's 750 GB HDD is cluster scratch storage.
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
  'cluster-storage',
  # Laptop host prep: ignore the lid switch, keep the Broadcom Wi-Fi off and the
  # discrete Radeon in runtime power-off, and cap the CPU clock for its cooling.
  'node-specific::blackrock',
  'k3s::agent'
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

# Cluster storage, provisioned like iffy's (single GPT partition, ext4, mounted
# by UUID with defaults,nofail). Held in a local so the k3s required_mounts list
# below derives from it.
cluster_storage_volumes = [
  # Bulk HDD #5 (Seagate ST9750420AS, 750 GB, 2.5"). Cluster bulk SCRATCH only:
  # the drive is old (53,946 power-on hours by 2026-12-01, and SMART logs its
  # airflow temperature past threshold in the past), so it must never hold the
  # only copy of anything. It held a stale Ubuntu install, wiped before the first
  # converge, since the cookbook skips partitioning whenever -part1 already
  # exists. The provisioner creates per-PVC dirs at the mount root, so no
  # pre-created subdirs.
  {
    'by_id' => 'ata-ST9750420AS_5WS1HQ20',
    'uuid' => '1deeb99a-9b51-48a5-9ea7-c6ed925ec216',
    'label' => 'cluster-bulk5',
    'mount_point' => '/srv/cluster-storage',
  },
]
default['cluster_storage']['volumes'] = cluster_storage_volumes

# k3s networking: routed pod/service traffic needs FORWARD ACCEPT, and the pod
# (10.42.0.0/16) and service (10.43.0.0/16) CIDRs are trusted for all ports.
default['ufw']['forward_policy'] = 'ACCEPT'
default['ufw']['allow_from'] = ['10.42.0.0/16', '10.43.0.0/16']

# The ufw cookbook's default allow list (which Chef unions with this one) leaves
# NFSv4 closed, and blackrock serves no NFS. SSH is LAN-only (no router forward).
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
# (192.168.1.129 on eno1, MAC 2c:27:d7:b3:49:a1; must stay stable, i.e. a router
# DHCP reservation), as every cerberus node does, so k3s doesn't also pick up a
# rotating DHCPv6 address as a secondary node IP. `node-tier=light`, like zelle:
# an older 4C/8T, 16 GiB worker that heavier workloads should avoid in favour of
# the primary-tier nodes.
#
# blackrock joins iffy in hosting tdg5/jig's planning runs, so it is a dedicated
# jig-worker node: the taint keeps everything but what tolerates
# `jig-worker=plan` off the node. The self-set `jig-worker=plan` label keeps the
# cluster's `k3s-agent` Plan off it from registration; the operator then sets
# `node-restriction.kubernetes.io/jig-worker=plan` by `kubectl label` (a kubelet
# cannot set or remove that one itself), which places atelet here and lets the
# dedicated `k3s-jig-worker` Plan upgrade the node. k3s applies labels and
# taints only at registration, so a change here needs `kubectl` on the live node
# too.
default['k3s']['config'] = {
  'node-ip' => '192.168.1.129',
  'node-label' => ['jig-worker=plan', 'node-tier=light'],
  'node-taint' => ['jig-worker=plan:NoSchedule'],
}

# Gate k3s-agent startup on every cluster-storage disk being mounted, so a
# `nofail` disk that failed to mount never lets the kubelet serve an empty
# root-fs fallback dir for a local/local-path volume.
default['k3s']['required_mounts'] =
  cluster_storage_volumes.map { |vol| vol['mount_point'] }

# node-specific::blackrock caps the CPU (turbo off) at this clock, as its cooling
# cannot carry full load. Measured with all 8 threads busy for 5 minutes on
# 2026-12-01: 1.4 GHz holds ~71°C, 1.6 GHz ~81°C, and 2.0 GHz climbs to ~94°C
# with the firmware throttling, against a 99°C ACPI critical (shutdown) trip.
# Revisit after the heatsink is cleaned and repasted.
default['blackrock']['cpu_max_freq_khz'] = 1_600_000

# Files sourced from the generated ~/.bashrc. The template guards each with
# `[ -e <path> ]`, so entries whose file is absent are simply skipped.
default['bash']['bashrc']['extra_sources']['standard bash aliases'] = '~/.bash_aliases'
default['bash']['bashrc']['extra_sources']['extra, env dependent aliases'] = '~/.bash/extra_aliases'
default['bash']['bashrc']['extra_sources']['liquidprompt'] = '/opt/liquidprompt/liquidprompt'
default['bash']['bashrc']['extra_sources']['ssh agent'] = '~/.sshagentrc'
