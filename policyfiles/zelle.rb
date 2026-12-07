name 'zelle'

default_source :supermarket

include_policy 'k3s-bare-metal-server', path: '.'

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

# k3s networking: routed pod/service traffic needs FORWARD ACCEPT, and the pod
# (10.42.0.0/16) and service (10.43.0.0/16) CIDRs are trusted for all ports.
default['ufw']['forward_policy'] = 'ACCEPT'
default['ufw']['allow_from'] = ['10.42.0.0/16', '10.43.0.0/16']

# Declarative k3s node config. The server URL + secret token stay in the
# manually-created k3s.service.env; until k3s is installed, the k3s cookbook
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
# zelle is a control-plane server with light work (tdg5/infrastructure
# plans/cerberus-node-roles, R5 and D21): it is an etcd member through the
# shared `k3s-bare-metal-server` policy (included above) and keeps
# `node-tier=light` so heavier workloads avoid it. Its former dev jig-worker
# role (the `jig-worker=dev` label and taint that reserved it for jig's cluster
# tests) moves to gal in cerberus feature 03. k3s applies labels and taints only
# at registration, so the live node's are removed by hand during its
# conversion. kubelet-arg reserves headroom for the system and for k3s (the
# server, etcd included); reservations are per host, so the shared policy sets
# none.
default['k3s']['config'] = {
  'kubelet-arg' => [
    'system-reserved=cpu=250m,memory=1Gi',
    'kube-reserved=cpu=500m,memory=2560Mi',
  ],
  'node-ip' => '192.168.1.122',
  'node-label' => ['node-tier=light'],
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
