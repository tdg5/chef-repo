name 'java'

default_source :supermarket

cookbook 'brew-cask', path: '../cookbooks/brew-cask'
cookbook 'bash_config', path: '../cookbooks/bash_config'
cookbook 'config', path: '../cookbooks/config'
cookbook 'exuberant-ctags', path: '../cookbooks/exuberant-ctags'
cookbook 'liquidprompt', path: '../cookbooks/liquidprompt'
cookbook 'node-specific', path: '../cookbooks/node-specific'
cookbook 'simple-packages', path: '../cookbooks/simple-packages'
cookbook 'vim_plugins', path: '../cookbooks/vim_plugins'
cookbook 'vim_wrapper', path: '../cookbooks/vim_wrapper'

# A 13" Mid 2012 MacBook Pro (MacBookPro9,2) with an i5-3210M (2C/4T, Ivy
# Bridge) and 16 GiB of DDR3L (two 8 GiB SO-DIMMs, fitted 2026-12). It once
# belonged to Joseph, the brother of the Robert that boba (formerly robert) is
# named for. It runs an interim Ubuntu 26.04 on the original Apple 500 GB HDD
# until a SATA SSD arrives. It is not yet a cerberus node, so this policy
# carries host prep only: no ufw, kube-prep, swap::disable or k3s until it
# joins.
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
  'config::sshd',
  # Laptop host prep: lid switch ignored, radios off, fan driven by mbpfan,
  # panel blanked.
  'node-specific::java',
  'node-specific::power-on-after-outage'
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
