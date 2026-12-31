#!/usr/bin/env bash
#
# Test who zendesk serves NFS to: it reads the attributes the policyfiles set,
# renders /etc/exports from the nfs-server cookbook's template, and runs the ufw
# cookbook's recipe for its commands. Both must name exactly the cluster's nodes,
# which are the policies that set a k3s node-ip. Needs no NFS server, firewall,
# root or network, only a ruby: the one on PATH, or the one Cinc brings.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

RUBY=""
for candidate in ruby /opt/cinc-workstation/embedded/bin/ruby /opt/cinc/embedded/bin/ruby; do
  if command -v "$candidate" >/dev/null 2>&1; then
    RUBY="$candidate"
    break
  fi
done
[ -n "$RUBY" ] || { echo "FAIL: no ruby on PATH or in /opt/cinc*" >&2; exit 1; }

"$RUBY" - "$REPO_DIR" <<'RUBY'
require 'erb'

REPO_DIR = ARGV[0]
EXPORT = '/srv/cluster-storage/nfs'.freeze
OPTIONS = 'rw,sync,no_subtree_check'.freeze

# Just enough of the Policyfile DSL to collect the default attributes.
class Policy
  attr_reader :default, :override

  def initialize(path)
    @default = new_hash
    @override = new_hash
    instance_eval(File.read(path), path)
  end

  def new_hash
    Hash.new { |hash, key| hash[key] = new_hash }
  end

  %i(name default_source cookbook run_list named_run_list include_policy).each do |word|
    define_method(word) { |*| }
  end
end

# Just enough of Chef's recipe DSL to collect the command of each execute that a
# converge would run on its own.
class UfwRecipe
  attr_reader :node, :commands

  def initialize(ufw)
    @node = { 'ufw' => ufw }
    @commands = []
    path = "#{REPO_DIR}/cookbooks/ufw/recipes/default.rb"
    instance_eval(File.read(path), path)
  end

  def package(*); end

  def execute(name, &block)
    @command = name
    instance_eval(&block)
    @commands << @command if @command
  end

  def command(line)
    @command = line
  end

  def action(name)
    @command = nil if name == :nothing
  end

  def not_if(*); end

  def notifies(*); end
end

def check(what, got, want)
  if got.sort == want.sort
    puts "ok: #{what}"
  else
    warn "FAIL: #{what}"
    (want - got).each { |line| warn "  missing: #{line}" }
    (got - want).each { |line| warn "  unexpected: #{line}" }
    warn '  listed more than once' if got.uniq.length != got.length
    @failed = true
  end
end

policies = Dir["#{REPO_DIR}/policyfiles/*.rb"].to_h do |path|
  [File.basename(path, '.rb'), Policy.new(path).default]
end
nodes = policies.transform_values { |default| default.dig('k3s', 'config', 'node-ip') }
                .select { |_, ip| ip.is_a?(String) }
abort 'FAIL: found no policy with a k3s node-ip' if nodes.empty?
zendesk = policies.fetch('zendesk')

template = File.read("#{REPO_DIR}/cookbooks/nfs-server/templates/default/exports.erb")
@exports = zendesk['nfs_server']['exports']
rendered = ERB.new(template, trim_mode: '-').result(binding)
check '/etc/exports serves each node, and nothing else',
      rendered.lines(chomp: true).reject { |line| line.start_with?('#') },
      nodes.values.map { |ip| "#{EXPORT} #{ip}(#{OPTIONS})" }

ufw = { 'lan_cidr' => '192.168.1.0/24', 'enabled' => true }.merge(zendesk['ufw'])
check 'ufw opens port 2049 to each node, and nothing else',
      UfwRecipe.new(ufw).commands.grep(/\b2049\b/),
      nodes.map { |name, ip| "ufw allow from #{ip} to any port 2049 proto tcp comment 'NFSv4 (#{name})'" }

exit 1 if @failed
RUBY
