name 'bigmac'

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

# A bare-metal cerberus light worker: a 27" late-2012 iMac (iMac13,2) with an
# i7-3770 (4C/8T, Ivy Bridge) and 16 GiB of DDR3 (two of four slots filled).
# Ubuntu 26.04 on a Transcend ESD270C 500 GB USB SSD; its internal 1 TB HDD is
# cluster scratch storage.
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
  # iMac host prep: keep the Broadcom radios off, load the SMC sensors, keep the
  # USB boot SSD awake and trimmed, blank the panel and power back on after an
  # outage.
  'node-specific::bigmac',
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

# Cluster storage, provisioned like blackrock's (single GPT partition, ext4,
# mounted by UUID with defaults,nofail). Held in a local so the k3s
# required_mounts list below derives from it.
cluster_storage_volumes = [
  # Bulk HDD #6 (Seagate ST1000DM003, Apple firmware AP15, 1 TB, 3.5"), the
  # iMac's original internal drive. Cluster bulk SCRATCH only: it is old (22,089
  # power-on hours by 2026-12-04, though SMART shows no reallocated, pending or
  # uncorrectable sectors), so it must never hold the only copy of anything.
  #
  # Wipe it (`sgdisk --zap-all`) before the first converge: it still carries the
  # Mac's EFI/HFS+/Recovery/Boot Camp partitions, and the cookbook skips
  # partitioning whenever -part1 already exists, so it would format the old EFI
  # partition instead. The provisioner creates per-PVC dirs at the mount root,
  # so no pre-created subdirs.
  #
  # TODO(on host): confirm the by-id name with `ls /dev/disk/by-id/`.
  {
    'by_id' => 'ata-APPLE_HDD_ST1000DM003_S1D98NJG',
    'uuid' => 'e51e1111-bc61-4699-91c7-58007d9bda39',
    'label' => 'cluster-bulk6',
    'mount_point' => '/srv/cluster-storage',
  },
]
default['cluster_storage']['volumes'] = cluster_storage_volumes

# k3s networking: routed pod/service traffic needs FORWARD ACCEPT, and the pod
# (10.42.0.0/16) and service (10.43.0.0/16) CIDRs are trusted for all ports.
default['ufw']['forward_policy'] = 'ACCEPT'
default['ufw']['allow_from'] = ['10.42.0.0/16', '10.43.0.0/16']

# The ufw cookbook's default allow list (which Chef unions with this one) leaves
# NFSv4 closed, and bigmac serves no NFS. SSH is LAN-only (no router forward).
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
# only writes this config.yaml. `node-ip` pins the node to its LAN IPv4 (on the
# onboard BCM57766, MAC 10:dd:b1:a5:4e:78; must stay stable, i.e. a router DHCP
# reservation), as every cerberus node does, so k3s doesn't also pick up a
# rotating DHCPv6 address as a secondary node IP. `node-tier=light`, like
# blackrock and crackbook: a general, untainted worker for always-on, low-CPU
# services, which heavier workloads should avoid in favour of the primary-tier
# nodes.
#
# TODO(operator): 192.168.1.237 is macOS's DHCP lease on 2026-12-04; replace it
# with the reserved address once the router reservation exists.
default['k3s']['config'] = {
  'node-ip' => '192.168.1.237',
  'node-label' => ['node-tier=light'],
}

# Gate k3s-agent startup on every cluster-storage disk being mounted, so a
# `nofail` disk that failed to mount never lets the kubelet serve an empty
# root-fs fallback dir for a local/local-path volume.
default['k3s']['required_mounts'] =
  cluster_storage_volumes.map { |vol| vol['mount_point'] }

# Broadcom radios node-specific::bigmac keeps off: the BCM4331 Wi-Fi's b43
# driver and its bcma bus, Broadcom's wl in case it is ever installed, and the
# Bluetooth's btusb.
default['bigmac']['blacklist_modules'] = %w( b43 bcma wl btusb )

# consoleblank timeout (seconds) appended to the kernel cmdline; blanks the
# 27" panel since the node runs headless.
default['bigmac']['consoleblank'] = 60

# PCI address of the Intel 7 Series PCH's LPC bridge, whose GEN_PMCON_3
# register node-specific::bigmac writes at boot to power back on after an
# outage. TODO(on host): confirm with `lspci -s 00:1f.0` (an ISA bridge).
default['bigmac']['lpc_bridge'] = '00:1f.0'

# The Transcend ESD270C USB boot SSD, matched by USB id to keep it out of
# autosuspend and enable TRIM. TODO(on host): set both from `lsusb`; until then
# node-specific::bigmac writes no rule for it.
default['bigmac']['usb_ssd']['id_vendor'] = nil
default['bigmac']['usb_ssd']['id_product'] = nil

# Files sourced from the generated ~/.bashrc. The template guards each with
# `[ -e <path> ]`, so entries whose file is absent are simply skipped.
default['bash']['bashrc']['extra_sources']['standard bash aliases'] = '~/.bash_aliases'
default['bash']['bashrc']['extra_sources']['extra, env dependent aliases'] = '~/.bash/extra_aliases'
default['bash']['bashrc']['extra_sources']['liquidprompt'] = '/opt/liquidprompt/liquidprompt'
default['bash']['bashrc']['extra_sources']['ssh agent'] = '~/.sshagentrc'
