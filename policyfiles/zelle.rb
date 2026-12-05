name 'zelle'

default_source :supermarket

cookbook 'brew-cask', path: '../cookbooks/brew-cask'
cookbook 'bash_config', path: '../cookbooks/bash_config'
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

# A bare-metal cerberus worker: a System76 Gazelle Professional (gazp9, a Clevo
# W650SZ) laptop with an i7-4900MQ (4C/8T) and 16 GiB of DDR3, which is the
# board's ceiling (two SODIMM slots, 8 GiB each). Re-imaged as Ubuntu 26.04 with
# the root LV grown across its 512 GB Samsung 840 PRO. Modelled on crackbook: a
# laptop with no separate data disk, so no cluster-storage.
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
  # Laptop host prep: the USB LAN adapter, ignore the lid switch so closing it
  # never suspends the node, and blank the console so the panel turns off.
  'node-specific::zelle',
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

# k3s networking: routed pod/service traffic needs FORWARD ACCEPT, and the pod
# (10.42.0.0/16) and service (10.43.0.0/16) CIDRs are trusted for all ports.
default['ufw']['forward_policy'] = 'ACCEPT'
default['ufw']['allow_from'] = ['10.42.0.0/16', '10.43.0.0/16']

# The ufw cookbook's default allow list (which Chef unions with this one) leaves
# NFSv4 closed, and zelle serves no NFS. SSH is LAN-only (no router forward).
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
# (192.168.1.122 on the USB adapter enx9c69d3bdb872, MAC 9c:69:d3:bd:b8:72; must
# stay stable, i.e. a router DHCP reservation), as every cerberus node does, so
# k3s doesn't also pick up a rotating DHCPv6 address as a secondary node IP.
# flannel follows node-ip's interface. The onboard enp4s0f2 (192.168.1.89) was
# the node IP until 2026-12-05 and is retired (see node-specific::zelle). `node-tier=light`, like
# crackbook: an older 4C/8T, 16 GiB worker that heavier workloads should avoid
# in favour of the primary-tier nodes. No required_mounts: zelle carries no
# cluster storage.
#
# zelle is reserved for a dev jig setup that runs jig's cluster tests, so it is
# a dedicated jig-worker node like iffy (`plan`) and shadow-worker-1 (`phave`):
# the taint keeps everything but what tolerates `jig-worker=dev` off the node.
# The self-set `jig-worker=dev` label keeps the cluster's `k3s-agent` Plan off
# it from registration. Until the operator sets
# `node-restriction.kubernetes.io/jig-worker=dev` by `kubectl label` and
# tdg5/infrastructure's `k3s-jig-worker` Plan tolerates this taint, no Plan
# upgrades zelle. k3s applies labels and taints only at registration, so a
# change here needs `kubectl` on the live node too.
default['k3s']['config'] = {
  'node-ip' => '192.168.1.122',
  'node-label' => ['jig-worker=dev', 'node-tier=light'],
  'node-taint' => ['jig-worker=dev:NoSchedule'],
}

# consoleblank timeout (seconds) appended to the kernel cmdline; blanks the
# internal panel since the node runs headless with the lid shut.
default['zelle']['consoleblank'] = 60

# Files sourced from the generated ~/.bashrc. The template guards each with
# `[ -e <path> ]`, so entries whose file is absent are simply skipped.
default['bash']['bashrc']['extra_sources']['standard bash aliases'] = '~/.bash_aliases'
default['bash']['bashrc']['extra_sources']['extra, env dependent aliases'] = '~/.bash/extra_aliases'
default['bash']['bashrc']['extra_sources']['liquidprompt'] = '/opt/liquidprompt/liquidprompt'
default['bash']['bashrc']['extra_sources']['ssh agent'] = '~/.sshagentrc'
