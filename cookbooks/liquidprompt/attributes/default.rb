default['liquidprompt']['installation'] = {
  'group' => node['root_user']['group'],
  'owner' => node['root_user']['username'],
  'path' => '/opt/liquidprompt',
  'repository' => 'https://github.com/nojhan/liquidprompt.git',
  # Tag v2.1.2, as the full commit it points to: Chef resolves a tag or a branch
  # with `git ls-remote` on every converge, but uses a commit as it is.
  'revision' => '6f0dc9f7dda99fe98c6dce26be5e461692782c6d',
}
