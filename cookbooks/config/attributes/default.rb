nvm_path_by_platform = {
  'mac_os_x' => '/opt/homebrew/opt/nvm',
  'ubuntu' => ::File.join(node['user']['home_directory'], '.nvm'),
}
default['nvm']['path'] = nvm_path_by_platform[node['platform']]

# Extra files for .zshrc to source when they exist, as description => path. The
# zsh counterpart of node['bash']['bashrc']['extra_sources'].
default['zsh']['zshrc']['extra_sources'] = {}
