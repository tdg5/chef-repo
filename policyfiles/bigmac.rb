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
cookbook 'smartd', path: '../cookbooks/smartd'
cookbook 'swap', path: '../cookbooks/swap'
cookbook 'ufw', path: '../cookbooks/ufw'
cookbook 'ups', path: '../cookbooks/ups'
cookbook 'vim_plugins', path: '../cookbooks/vim_plugins'
cookbook 'vim_wrapper', path: '../cookbooks/vim_wrapper'

# A bare-metal cerberus worker: a 27" late-2012 iMac (iMac13,2) with an
# i7-3770 (4C/8T, Ivy Bridge) and 32 GiB of DDR3 (all four slots filled).
# Ubuntu 26.04 on a Transcend ESD270C 500 GB USB SSD, installed 2026-12-09
# with no disk encryption, so it boots unattended. Its internal 1 TB HDD was
# zero-wiped and is unused (see cluster_storage_volumes below).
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
  # iMac host prep: keep the Broadcom radios off, drive the fan, keep the USB
  # boot SSD awake and trimmed, keep the IOMMU off and blank the panel.
  'node-specific::bigmac',
  # Follows the UPS through java; only logs for now.
  'ups::client',
  'node-specific::power-on-after-outage',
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
#
# None today. The internal HDD (by-id ata-APPLE_HDD_ST1000DM003_S1D98NJG, a
# Seagate ST1000DM003 with Apple firmware, 1 TB, 22,089 power-on hours by
# 2026-12-04) was zero-wiped in cerberus feature 04 and is unused. It stays
# out until a feature adds it back here, with its required_mounts guard; being
# old, it must then only ever hold scratch data.
cluster_storage_volumes = []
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
# rotating DHCPv6 address as a secondary node IP.
#
# bigmac hosts tdg5/jig's and tdg5/jig-workflows' feature runs
# (tdg5/infrastructure's workerpool-jig-feature-workers-bigmac.yaml), so it is a
# dedicated jig-worker node like iffy: the taint keeps everything but that pool,
# atelet and the DaemonSets that tolerate it off the node. The self-set
# `jig-worker=feature` label keeps the cluster's `k3s-agent` Plan off it from
# registration; the operator then sets
# `node-restriction.kubernetes.io/jig-worker=feature` by `kubectl label` (a
# kubelet cannot set or remove that one itself), which places atelet here and
# lets the dedicated `k3s-jig-worker` Plan upgrade the node. `node-tier=light`
# stays beside the taint, as on zelle: an older 4C/8T box that heavier
# workloads should avoid.
default['k3s']['config'] = {
  'node-ip' => '192.168.1.12',
  'node-label' => ['jig-worker=feature', 'node-tier=light'],
  'node-taint' => ['jig-worker=feature:NoSchedule'],
}

# Gate k3s-agent startup on every cluster-storage disk being mounted, so a
# `nofail` disk that failed to mount never lets the kubelet serve an empty
# root-fs fallback dir for a local/local-path volume. No required_mounts today:
# bigmac carries no cluster storage.
default['k3s']['required_mounts'] =
  cluster_storage_volumes.map { |vol| vol['mount_point'] }

# Broadcom radios node-specific::bigmac keeps off: the BCM4331 Wi-Fi's b43
# driver and its bcma bus, Broadcom's wl in case it is ever installed, and the
# Bluetooth's btusb.
default['bigmac']['blacklist_modules'] = %w( b43 bcma wl btusb )

# consoleblank timeout (seconds) appended to the kernel cmdline: the 27" panel
# turns off after a minute without console input and back on at a key press.
# The node runs headless.
default['bigmac']['consoleblank'] = 60

# PCI address of the PCH device whose AFTERG3_EN bit
# node-specific::power-on-after-outage clears at boot to power back on after an
# outage. Mac firmware has no setting for this and sets the bit again on every
# boot. Confirmed on the node: `lspci -s 00:1f.0` reads
# "ISA bridge: Intel Corporation Z77 Express Chipset LPC Controller".
default['power_on_after_outage']['pch_pm_device'] = '00:1f.0'

# The Transcend ESD270C USB boot SSD, matched by USB id to keep it out of
# autosuspend and enable TRIM. `lsusb` reads "2174:2000 Transcend StoreJet
# Transcend".
default['bigmac']['usb_ssd']['id_vendor'] = '2174'
default['bigmac']['usb_ssd']['id_product'] = '2000'

# Files sourced from the generated ~/.bashrc. The template guards each with
# `[ -e <path> ]`, so entries whose file is absent are simply skipped.
default['bash']['bashrc']['extra_sources']['standard bash aliases'] = '~/.bash_aliases'
default['bash']['bashrc']['extra_sources']['extra, env dependent aliases'] = '~/.bash/extra_aliases'
default['bash']['bashrc']['extra_sources']['liquidprompt'] = '/opt/liquidprompt/liquidprompt'
default['bash']['bashrc']['extra_sources']['ssh agent'] = '~/.sshagentrc'

# Hour (UTC) the weekly SMART self-tests start; staggered across the nodes.
default['smartd']['start_hour'] = 7
