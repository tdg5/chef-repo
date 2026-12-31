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
cookbook 'smartd', path: '../cookbooks/smartd'
cookbook 'swap', path: '../cookbooks/swap'
cookbook 'ufw', path: '../cookbooks/ufw'
cookbook 'vim_plugins', path: '../cookbooks/vim_plugins'
cookbook 'vim_wrapper', path: '../cookbooks/vim_wrapper'

# A bare-metal cerberus control-plane server (an etcd member) taking light work: a System76 Gazelle Professional (gazp9, a Clevo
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
  'smartd',
  # The USB LAN adapter's netplan reconfigure below can leave chrony's sources
  # offline; this brings them back.
  'config::chrony-online',
  'node-specific::usb-lan',
  # Laptop host prep: ignore the lid switch so closing it never suspends the
  # node, and blank the console so the panel turns off.
  'node-specific::zelle',
  'node-specific::power-on-after-outage',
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

# No host ufw.allow: the ufw cookbook's default allow list (SSH, flannel VXLAN,
# kubelet, node-exporter, MetalLB memberlist) is exactly what this host needs,
# and the server ports come from the included k3s-bare-metal-server policy.
# Don't re-add one here: an array set in both an included and an including
# policy fails the policy build with an attribute merge conflict.

# Declarative k3s node config, the host-specific keys only (the shared server
# keys come from k3s-bare-metal-server). k3s.service.env, written by install-k3s-server.sh at the conversion, holds
# K3S_URL and the server token; until k3s is installed, the k3s cookbook
# only writes this config.yaml. `node-ip` pins the node to its LAN IPv4
# (192.168.1.122 on the USB adapter enx9c69d3bdb872), as every cerberus node
# does, so k3s doesn't also pick up a rotating DHCPv6 address as a secondary node IP.
# flannel follows node-ip's interface. The onboard enp4s0f2 (192.168.1.89) was
# the node IP until 2026-12-05 and is retired. node-specific::usb-lan gives the
# adapter this address, and the router's DHCP reservation keeps it out of the
# pool. `node-tier=light`, like
# crackbook: an older 4C/8T, 16 GiB worker that heavier workloads should avoid
# in favour of the primary-tier nodes. No required_mounts: zelle carries no
# cluster storage.
#
# zelle is a control-plane server with light work (tdg5/infrastructure
# plans/cerberus-node-roles, R5 and D21): it is an etcd member through the
# shared `k3s-bare-metal-server` policy (included above). Its former dev jig-worker
# role (the `jig-worker=dev` label and taint that reserved it for jig's cluster
# tests) moves to gal in cerberus feature 03. k3s applies labels and taints only
# at registration, so the live node's are removed by hand during its
# conversion.
# `kubelet-arg` reserves CPU/memory for the system and for k3s (the server,
# etcd included). Reservations are per host, so the shared policy sets none.
# kube-reserved memory starts at 2560Mi. zelle converts first, at that value;
# the runbook raises it to max(2560Mi, M + 512Mi), from zelle's own measured
# k3s-server RSS M, only once blackrock has joined, so nothing restarts while
# etcd has two members (cerberus feature 01, D6).
default['k3s']['config'] = {
  'kubelet-arg' => [
    'system-reserved=cpu=250m,memory=1Gi',
    'kube-reserved=cpu=500m,memory=2560Mi',
  ],
  'node-ip' => '192.168.1.122',
  'node-label' => ['node-tier=light'],
}

# The USB gigabit adapter (ASIX) is the only cabled NIC; see node-specific::usb-lan.
# The onboard one is unused.
default['usb_lan']['mac'] = '9c:69:d3:bd:b8:72'
default['usb_lan']['netplan_id'] = 'usb-eth'
default['usb_lan']['unused_adapter'] = 'enp4s0f2'

# consoleblank timeout (seconds) appended to the kernel cmdline; blanks the
# internal panel since the node runs headless with the lid shut.
default['zelle']['consoleblank'] = 60

# PCI address of the PCH device whose AFTERG3_EN bit
# node-specific::power-on-after-outage clears at boot to power back on after an
# outage. Confirmed on the node: `lspci -s 00:1f.0` reads
# "ISA bridge: Intel Corporation HM86 Express LPC Controller".
default['power_on_after_outage']['pch_pm_device'] = '00:1f.0'

# A laptop on battery: let it run flat in a long outage rather than power off at
# 2%, so the outage ends in a G3 the chipset recovers from (see
# node-specific::power-on-after-outage).
default['power_on_after_outage']['run_battery_flat'] = true

# Files sourced from the generated ~/.bashrc. The template guards each with
# `[ -e <path> ]`, so entries whose file is absent are simply skipped.
default['bash']['bashrc']['extra_sources']['standard bash aliases'] = '~/.bash_aliases'
default['bash']['bashrc']['extra_sources']['extra, env dependent aliases'] = '~/.bash/extra_aliases'
default['bash']['bashrc']['extra_sources']['liquidprompt'] = '/opt/liquidprompt/liquidprompt'
default['bash']['bashrc']['extra_sources']['ssh agent'] = '~/.sshagentrc'

# Hour (UTC) the weekly SMART self-tests start; staggered across the nodes.
default['smartd']['start_hour'] = 8
