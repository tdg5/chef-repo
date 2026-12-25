name 'boba'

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
cookbook 'smartd', path: '../cookbooks/smartd'
cookbook 'swap', path: '../cookbooks/swap'
cookbook 'ufw', path: '../cookbooks/ufw'
cookbook 'ups', path: '../cookbooks/ups'
cookbook 'vim_plugins', path: '../cookbooks/vim_plugins'
cookbook 'vim_wrapper', path: '../cookbooks/vim_wrapper'

# A bare-metal cerberus general worker: a Dell XPS 8910 desktop (board 0WPMFG,
# BIOS 1.1.12, Dell's last) with an i5-6400 (4C/4T, Skylake) on a Z170 and
# 32 GiB of DDR4 (two 16 GiB DIMMs). Formerly `robert`; renamed when Ubuntu
# 26.04 went onto its Samsung 990 PRO 1 TB NVMe (2026-12) on the board's M.2
# slot, which runs it at PCIe 3.0 x4. Its old 1 TB HDD was zeroed and is
# being pulled, so it carries no cluster storage. A desktop on AC with no
# lid, panel or radios in use, so it needs no node-specific host prep beyond
# powering back on after an outage.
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

# k3s networking: routed pod/service traffic needs FORWARD ACCEPT, and the pod
# (10.42.0.0/16) and service (10.43.0.0/16) CIDRs are trusted for all ports.
default['ufw']['forward_policy'] = 'ACCEPT'
default['ufw']['allow_from'] = ['10.42.0.0/16', '10.43.0.0/16']

# No host ufw.allow: the ufw cookbook's default allow list (SSH, flannel VXLAN,
# kubelet, node-exporter, MetalLB memberlist) is exactly what an agent needs.

# Declarative k3s node config. The server URL + secret token stay in the
# manually-created k3s-agent.service.env; until k3s is installed, the k3s cookbook
# only writes this config.yaml. `node-ip` pins the node to its LAN IPv4
# (192.168.1.18 on the onboard QCA8171, MAC f4:8e:38:d5:b9:0e; the router's DHCP
# reservation for that MAC), as every cerberus node does, so k3s doesn't also
# pick up a rotating DHCPv6 address as a secondary node IP.
#
# boba is a general worker beside zendesk, blackrock and zelle: no taint, so it
# takes ordinary workloads, and no `jig-worker` label, so the cluster's
# `k3s-agent` Plan upgrades it. `node-tier=light`, like zelle and blackrock: a
# 4C/4T box that heavier workloads should avoid. k3s applies labels only at
# registration, so a change here needs `kubectl` on the live node too.
default['k3s']['config'] = {
  'node-ip' => '192.168.1.18',
  'node-label' => ['node-tier=light'],
}

# PCI address of the PCH device whose AFTERG3_EN bit
# node-specific::power-on-after-outage clears at boot to power back on after an
# outage. Confirmed on the node: `lspci -s 00:1f.2` reads "Memory controller:
# Intel Corporation 100 Series/C230 Series Chipset Family Power Management
# Controller".
default['power_on_after_outage']['pch_pm_device'] = '00:1f.2'

# Files sourced from the generated ~/.bashrc. The template guards each with
# `[ -e <path> ]`, so entries whose file is absent are simply skipped.
default['bash']['bashrc']['extra_sources']['standard bash aliases'] = '~/.bash_aliases'
default['bash']['bashrc']['extra_sources']['extra, env dependent aliases'] = '~/.bash/extra_aliases'
default['bash']['bashrc']['extra_sources']['liquidprompt'] = '/opt/liquidprompt/liquidprompt'
default['bash']['bashrc']['extra_sources']['ssh agent'] = '~/.sshagentrc'

# Hour (UTC) the weekly SMART self-tests start; staggered across the nodes.
default['smartd']['start_hour'] = 8
