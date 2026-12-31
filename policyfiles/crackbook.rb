name 'crackbook'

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
  # Laptop-specific host prep: clamshell lid-ignore, radios off, fan control,
  # powertop/governor/backlight tuning, USB-NIC autosuspend exemption. See
  # plan-2016-macbook-to-k8s.md Phase 2 (in the infrastructure repo).
  'node-specific::crackbook',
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
# keys come from k3s-bare-metal-server). Labels set here make a rebuilt node
# come up labelled. k3s.service.env, written by install-k3s-server.sh at the conversion, holds
# K3S_URL and the server token.
# `node-tier=light` marks this 2C/4T control-plane server, which takes light
# work, so heavier workloads prefer beefier nodes (zendesk = node-tier=primary).
# No required_mounts: crackbook carries no cluster storage.
# `node-taint` makes crackbook control-plane only (cerberus spec R4, D6): its
# 2 cores and 8 GB are kept for etcd and the API server. k3s applies taints
# only at registration, so this taints a rebuilt node; the live node was
# tainted by hand (cerberus feature 02, T3). The k3s add-ons that tolerate the
# taint (coredns, local-path-provisioner, metrics-server) and the
# system-upgrade-controller may still run here (feature 02, D1).
# `node-ip` pins the node to its LAN IPv4 (192.168.1.124 on the USB
# adapter), as every cerberus node does; node-specific::usb-lan gives the adapter
# this address, and the router's DHCP reservation keeps it out of the pool.
# Unset, k3s also auto-detects the host's DHCPv6 address as a secondary node IP;
# the cluster is IPv4-only, and once that v6 lease rotates the kubelet errors on
# every status sync ("failed to validate secondaryNodeIP"). Changing this restarts
# k3s on converge (running pods survive: KillMode=process).
# `kubelet-arg` reserves CPU/memory for the system and for k3s (the server,
# etcd included). Reservations are per host, so the shared policy sets none.
# kube-reserved memory starts at 2560Mi; the conversion runbook raises it to
# max(2560Mi, M + 512Mi), from the measured k3s-server RSS M, before this host
# converges as a server (cerberus feature 01, D6).
default['k3s']['config'] = {
  'kubelet-arg' => [
    'system-reserved=cpu=250m,memory=1Gi',
    'kube-reserved=cpu=500m,memory=2560Mi',
  ],
  'node-ip' => '192.168.1.124',
  'node-label' => ['node-tier=light'],
  'node-taint' => ['node-role.kubernetes.io/control-plane:NoSchedule'],
}

# The Realtek RTL8153 USB gigabit adapter is the node's ONLY NIC (confirmed via
# lsusb: 0bda:8153, in-kernel r8152 driver); node-specific::crackbook pins it out
# of USB autosuspend by id so powertop never drops the node to NotReady.
default['crackbook']['usb_nic']['id_vendor'] = '0bda'
default['crackbook']['usb_nic']['id_product'] = '8153'

# Its MAC; see node-specific::usb-lan. The installer's file names an adapter that
# has since been replaced, so this one has no netplan id there to merge with.
default['usb_lan']['mac'] = 'a0:ce:c8:d6:5b:f5'

# PCI address of the PCH device whose AFTERG3_EN bit
# node-specific::power-on-after-outage clears at boot to power back on after an
# outage. Confirmed on the node: `lspci -s 00:1f.2` reads
# "Memory controller: Intel Corporation Sunrise Point-LP PMC".
default['power_on_after_outage']['pch_pm_device'] = '00:1f.2'

# A laptop on battery: let it run flat in a long outage rather than power off at
# 2%, so the outage ends in a G3 the chipset recovers from (see
# node-specific::power-on-after-outage).
default['power_on_after_outage']['run_battery_flat'] = true

# The firmware's AutoBoot flag read %00 (off) on 2026-12-09. On, the MacBook
# boots when power is connected.
default['power_on_after_outage']['apple_autoboot'] = true

# Files sourced from the generated ~/.bashrc. The template guards each with
# `[ -e <path> ]`, so entries whose file is absent are simply skipped.
default['bash']['bashrc']['extra_sources']['standard bash aliases'] = '~/.bash_aliases'
default['bash']['bashrc']['extra_sources']['extra, env dependent aliases'] = '~/.bash/extra_aliases'
default['bash']['bashrc']['extra_sources']['liquidprompt'] = '/opt/liquidprompt/liquidprompt'
default['bash']['bashrc']['extra_sources']['ssh agent'] = '~/.sshagentrc'

# Hour (UTC) the weekly SMART self-tests start; staggered across the nodes.
default['smartd']['start_hour'] = 7
