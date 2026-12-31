name 'beastie'

default_source :supermarket

include_policy 'ubuntu-base', path: '.'
include_policy 'multipass-vm', path: '.'
include_policy 'golang', path: '.'

cookbook 'claude-code', path: '../cookbooks/claude-code'
cookbook 'github-cli', path: '../cookbooks/github-cli'
cookbook 'helm', path: '../cookbooks/helm'
cookbook 'kubectl', path: '../cookbooks/kubectl'
cookbook 'kustomize', path: '../cookbooks/kustomize'
cookbook 'swap', path: '../cookbooks/swap'

run_list(
  'claude-code',
  'github-cli',
  'kubectl',
  'kustomize',
  'helm',
  'swap::zram'
)

username = 'tdg5'
group = username

default['user'] = {
  email: 'dannyguinther@gmail.com',
  group: group,
  home_directory: "/home/#{username}",
  username: username,
}

default['root_user'] = {
  group: 'root',
  username: 'root',
}
