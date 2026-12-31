name 'gal'

default_source :supermarket

cookbook 'brew-cask', path: '../cookbooks/brew-cask'
cookbook 'bash_config', path: '../cookbooks/bash_config'
cookbook 'config', path: '../cookbooks/config'
cookbook 'exuberant-ctags', path: '../cookbooks/exuberant-ctags'
cookbook 'gvisor', path: '../cookbooks/gvisor'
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

# A bare-metal cerberus worker: a System76 Galago Pro laptop with an i7-8550U
# (4C/8T) and 32 GiB of DDR4 (two SODIMM slots, 16 GiB each, the board's
# ceiling). Re-imaged 2026-12-08 as Ubuntu 26.04 server with no disk
# encryption, so it boots unattended, and the root LV grown across its 500 GB
# 970 EVO NVMe. Formerly a desktop and the libvirt host for the retired
# control-plane VMs; now no desktop, VM-host or cluster-admin tools. Its 2 TB
# HDD is unused. Modelled on zelle: a laptop with no cluster-storage.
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
  # gVisor (runsc) in k3s's containerd, for tdg5/infrastructure's
  # jig-cluster-suite runner, which runs here beside the suites' pools under
  # the `gvisor` RuntimeClass. The operator labels the node
  # `node-restriction.kubernetes.io/gvisor=runsc` by hand once a gVisor pod
  # works here.
  'gvisor',
  # The USB LAN adapter's netplan reconfigure below can leave chrony's sources
  # offline; this brings them back.
  'config::chrony-online',
  'node-specific::usb-lan',
  # Laptop host prep: ignore the lid switch so closing it never suspends the
  # node, and blank the console so the panel turns off.
  'node-specific::gal',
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

# The USB gigabit adapter (ASIX), gal's only cabled NIC; see
# node-specific::usb-lan. The onboard one is unused: the installer's file gives it
# `dhcp4: false`, since a stale onboard lease once took gal's replies off the LAN.
default['usb_lan']['mac'] = '9c:69:d3:bf:84:09'
default['usb_lan']['netplan_id'] = 'usb-eth'
default['usb_lan']['unused_adapter'] = 'enp58s0f1'

# Declarative k3s node config. The server URL + secret token stay in the
# manually-created k3s-agent.service.env; until k3s is installed, the k3s cookbook
# only writes this config.yaml. `node-ip` pins the node to its LAN IPv4
# (192.168.1.34 on the USB adapter, the router's DHCP reservation for its MAC),
# as every cerberus node does, so k3s doesn't also pick up a rotating DHCPv6
# address as a secondary node IP. flannel follows node-ip's interface.
# `node-tier=light`, like zelle and crackbook: an older 4C/8T laptop. No
# required_mounts: gal carries no cluster storage.
#
# gal is reserved for the dev jig setup that runs jig's cluster tests (it took
# the role over from zelle in tdg5/infrastructure plans/cerberus-node-roles
# feature 03), so it is a dedicated jig-worker node like iffy (`plan`) and
# titan-worker-1 (`phave`): the taint keeps everything but what tolerates
# `jig-worker=dev` off the node. The self-set `jig-worker=dev` label keeps the
# cluster's `k3s-agent` Plan off it from registration. The operator then sets
# `node-restriction.kubernetes.io/jig-worker=dev` by `kubectl label` (a kubelet
# cannot set or remove that one itself), which places atelet here and lets the
# `k3s-jig-worker` Plan, which tolerates this taint, upgrade the node. k3s
# applies labels and taints only at registration, so a change here needs
# `kubectl` on the live node too.
default['k3s']['config'] = {
  'node-ip' => '192.168.1.34',
  'node-label' => ['jig-worker=dev', 'node-tier=light'],
  'node-taint' => ['jig-worker=dev:NoSchedule'],
}

# consoleblank timeout (seconds) appended to the kernel cmdline; blanks the
# internal panel since the node runs headless with the lid shut.
default['gal']['consoleblank'] = 60

# PCI address of the PCH device whose AFTERG3_EN bit
# node-specific::power-on-after-outage clears at boot to power back on after an
# outage. Confirmed on the node: `lspci -s 00:1f.2` reads
# "Memory controller: Intel Corporation Sunrise Point-LP PMC".
default['power_on_after_outage']['pch_pm_device'] = '00:1f.2'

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
default['smartd']['start_hour'] = 5
