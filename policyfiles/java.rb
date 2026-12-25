name 'java'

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

# A 13" Mid 2012 MacBook Pro (MacBookPro9,2) with an i5-3210M (2C/4T, Ivy
# Bridge) and 16 GiB of DDR3L (two 8 GiB SO-DIMMs, fitted 2026-12). It once
# belonged to Joseph, the brother of the Robert that boba (formerly robert) is
# named for. A cerberus general worker since 2026-12-19: Ubuntu 26.04 runs on a
# Crucial MX500 500 GB SATA SSD in the main drive bay (6 Gb/s), and the original
# Apple 500 GB HDD, wiped, is a node-local data disk (see cluster-storage
# below). Run headless on the onboard BCM57765 with the lid shut.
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
  # Laptop host prep: lid switch ignored, radios off, fan driven by mbpfan,
  # panel blanked.
  'node-specific::java',
  # Reads the UPS over its USB cable and shares its status with the nodes that
  # have no battery.
  'ups::server',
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

# The original Apple HDD (a Hitachi Travelstar 5K750, 500 GB, 5400 rpm), which
# held the interim OS until the SSD went in, wiped 2026-12-19. A node-local data
# disk that nothing in the cluster uses yet: no StorageClass points at it, so
# k3s is not gated on its mount (k3s.required_mounts) either. Add that when a
# local or local-path volume lands on it. It ships at APM 128 and parks its
# heads aggressively (11,491 load cycles in 211 power-on hours by 2026-12-19),
# a self-spinning-down laptop drive like zendesk's WD10JPVT, so it is kept
# spinning.
default['cluster_storage']['volumes'] = [
  {
    'by_id' => 'ata-APPLE_HDD_HTS547550A9E384_J2260056G77E6D',
    'uuid' => 'ff008c9e-09c2-44b8-86b4-68deb2f48a16',
    'label' => 'cluster-bulk',
    'mount_point' => '/srv/cluster-storage',
    'keep_awake' => true,
  },
]

# k3s networking: routed pod/service traffic needs FORWARD ACCEPT, and the pod
# (10.42.0.0/16) and service (10.43.0.0/16) CIDRs are trusted for all ports.
default['ufw']['forward_policy'] = 'ACCEPT'
default['ufw']['allow_from'] = ['10.42.0.0/16', '10.43.0.0/16']

# On top of the ufw cookbook's default allow list (Chef unions the two), which is
# what an agent needs: NUT, for the nodes that follow the UPS (ups::server).
default['ufw']['allow'] = [
  { 'port' => 3493, 'proto' => 'tcp', 'comment' => 'NUT (UPS status) from LAN' },
]

# Declarative k3s node config. The server URL + secret token stay in the
# manually-created k3s-agent.service.env; until k3s is installed, the k3s cookbook
# only writes this config.yaml. `node-ip` pins the node to its LAN IPv4
# (192.168.1.23 on the onboard BCM57765, MAC a8:20:66:0b:49:31; the router's
# DHCP reservation for that MAC), as every cerberus node does, so k3s doesn't
# also pick up a rotating DHCPv6 address as a secondary node IP.
#
# java is a general worker beside zendesk, blackrock, zelle and boba: no taint,
# so it takes ordinary workloads, and no `jig-worker` label, so the cluster's
# `k3s-agent` Plan upgrades it. `node-tier=light`: a 2C/4T laptop that heavier
# workloads should avoid. k3s applies labels only at registration, so a change
# here needs `kubectl` on the live node too.
default['k3s']['config'] = {
  'node-ip' => '192.168.1.23',
  'node-label' => ['node-tier=light'],
}

# Broadcom radios node-specific::java keeps off: the BCM4331 Wi-Fi's b43 driver
# and its bcma bus, Broadcom's wl in case it is ever installed, and the
# Bluetooth's btusb.
default['java']['blacklist_modules'] = %w( b43 bcma wl btusb )

# consoleblank timeout (seconds) appended to the kernel cmdline: the panel
# turns off after a minute without console input. The node runs headless.
default['java']['consoleblank'] = 60

# PCI address of the PCH device whose AFTERG3_EN bit
# node-specific::power-on-after-outage clears at boot to power back on after an
# outage. Confirmed on the node: `lspci -s 00:1f.0` reads
# "ISA bridge: Intel Corporation HM77 Express Chipset LPC Controller".
default['power_on_after_outage']['pch_pm_device'] = '00:1f.0'

# A laptop on battery: let it run flat in a long outage rather than power off at
# 2%, so the outage ends in a G3 the chipset recovers from (see
# node-specific::power-on-after-outage).
default['power_on_after_outage']['run_battery_flat'] = true

# No AutoBoot: the 2012 firmware (MBP91.88Z.00D3.B06.1205101904) has no AutoBoot
# EFI variable; that flag is a 2016-and-later MacBook Pro feature.
default['power_on_after_outage']['apple_autoboot'] = false

# Files sourced from the generated ~/.bashrc. The template guards each with
# `[ -e <path> ]`, so entries whose file is absent are simply skipped.
default['bash']['bashrc']['extra_sources']['standard bash aliases'] = '~/.bash_aliases'
default['bash']['bashrc']['extra_sources']['extra, env dependent aliases'] = '~/.bash/extra_aliases'
default['bash']['bashrc']['extra_sources']['liquidprompt'] = '/opt/liquidprompt/liquidprompt'
default['bash']['bashrc']['extra_sources']['ssh agent'] = '~/.sshagentrc'

# Hour (UTC) the weekly SMART self-tests start; staggered across the nodes.
default['smartd']['start_hour'] = 9
