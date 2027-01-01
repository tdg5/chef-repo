if platform_family?('debian')
  apt_repository 'azure-cli' do
    components ['main']
    distribution node['azure-cli']['distribution']
    key 'https://packages.microsoft.com/keys/microsoft.asc'
    uri 'https://packages.microsoft.com/repos/azure-cli/'
  end

  package 'azure-cli'
elsif platform?('mac_os_x')
  # Homebrew dropped the azure-cli formula in favor of a cask.
  brew_cask 'azure-cli'
end
