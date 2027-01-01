if platform_family?('debian')
  node['dotnet-core']['packages']['debian'].each do |package_name|
    package package_name
  end
elsif platform?('mac_os_x')
  brew_cask 'dotnet-sdk'

  # Puts .NET global tools (dotnet-ef, ...) on PATH. Only shells told to source
  # it do, e.g. with node['zsh']['zshrc']['extra_sources'].
  shell_directory = ::File.join(node['user']['home_directory'], '.shell')

  directory shell_directory do
    group node['user']['group']
    mode '0755'
    owner node['user']['username']
  end

  cookbook_file ::File.join(shell_directory, 'dotnet-tools') do
    group node['user']['group']
    mode '0644'
    owner node['user']['username']
  end
end
