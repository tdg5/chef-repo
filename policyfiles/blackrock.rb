name 'blackrock'

default_source :supermarket

include_policy 'k3s-bare-metal-server', path: '.'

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

# A bare-metal cerberus light worker: an HP Pavilion dv7 (2011) laptop with an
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
  # Laptop host prep: the USB LAN adapter, ignore the lid switch, keep the
  # Broadcom Wi-Fi off, the discrete Radeon in runtime power-off and the
  # console blanked so the panel turns off.
  'node-specific::blackrock',
  'k3s::server'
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

# No host ufw.allow here: it would duplicate the ufw cookbook's own default
# allow list (cookbooks/ufw/attributes/default.rb), which already covers SSH,
# flannel VXLAN, kubelet, node-exporter, and MetalLB memberlist -- identical to
# what this host used to declare. The server-only ports (kube-apiserver, etcd,
# etcd metrics) come from the included k3s-bare-metal-server policy.

# Declarative k3s node config -- the host-specific keys only; the shared
# control-plane flags (disable, tls-san, etc.) live in the included
# k3s-bare-metal-server policy and must not be repeated here (an array set in
# both an included and an including policy fails the policy build with an
# attribute merge conflict). The join token stays in the manually-created
# k3s.service.env; until k3s is installed, the k3s cookbook only writes this
# config.yaml. `node-ip` pins the node to its LAN IPv4 (192.168.1.184 on the USB
# adapter enx9c69d32871ea, MAC 9c:69:d3:28:71:ea; must stay stable, i.e. a
# router DHCP reservation), as every cerberus node does, so k3s doesn't also
# pick up a rotating DHCPv6 address as a secondary node IP. flannel follows
# node-ip's interface. The onboard eno1 (192.168.1.129) was the node IP until
# 2026-12-05 and is being retired (see node-specific::blackrock).
# `node-tier=light`, like crackbook: a general, untainted worker for always-on,
# low-CPU services, which heavier workloads should avoid in favour of the
# primary-tier nodes. `kubelet-arg` reserves CPU/memory for the system and for
# kubelet/container-runtime overhead on this host, separate from the shared
# server config since reservations are sized per host.
default['k3s']['config'] = {
  'kubelet-arg' => [
    'system-reserved=cpu=250m,memory=1Gi',
    'kube-reserved=cpu=500m,memory=2560Mi',
  ],
  'node-ip' => '192.168.1.184',
  'node-label' => ['node-tier=light'],
}

# Gate k3s startup on every cluster-storage disk being mounted, so a `nofail`
# disk that failed to mount never lets the kubelet serve an empty root-fs
# fallback dir for a local/local-path volume. Unchanged by the agent->server
# move: the k3s cookbook's required_mounts drop-in
# (10-require-storage-mounts.conf) only lands under k3s.service.d once
# /etc/systemd/system/k3s.service exists, i.e. after the manual server install
# -- so the agent-to-server conversion converges a second time to place it.
default['k3s']['required_mounts'] =
  cluster_storage_volumes.map { |vol| vol['mount_point'] }

# consoleblank timeout (seconds) appended to the kernel cmdline; blanks the
# internal panel since the node runs headless.
default['blackrock']['consoleblank'] = 60

# Files sourced from the generated ~/.bashrc. The template guards each with
# `[ -e <path> ]`, so entries whose file is absent are simply skipped.
default['bash']['bashrc']['extra_sources']['standard bash aliases'] = '~/.bash_aliases'
default['bash']['bashrc']['extra_sources']['extra, env dependent aliases'] = '~/.bash/extra_aliases'
default['bash']['bashrc']['extra_sources']['liquidprompt'] = '/opt/liquidprompt/liquidprompt'
default['bash']['bashrc']['extra_sources']['ssh agent'] = '~/.sshagentrc'
