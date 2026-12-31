#!/usr/bin/env bash
#
# Test when the k3s cookbook makes k3s wait for the storage mounts. It runs the
# cookbook's own recipes and k3s_node resource with every /etc path moved into a
# scratch directory, and only prints the commands and service restarts they ask
# for. No k3s, root or network is needed. Needs a ruby: the one on PATH, or the
# one Cinc brings.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COOKBOOK="$SCRIPT_DIR/../cookbooks/k3s"

RUBY=""
for candidate in ruby /opt/cinc-workstation/embedded/bin/ruby /opt/cinc/embedded/bin/ruby; do
  if command -v "$candidate" >/dev/null 2>&1; then
    RUBY="$candidate"
    break
  fi
done
[ -n "$RUBY" ] || { echo "FAIL: no ruby on PATH or in /opt/cinc*" >&2; exit 1; }

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

# Just enough of Chef to load the custom resource and run its action. As in
# Chef's unified mode, each resource runs where it is declared. Prints each change
# made. A method or property this doesn't know is an error, not ignored.
cat > "$WORK_DIR/converge.rb" <<'RUBY'
require 'fileutils'
require 'yaml'

COOKBOOK, WORK_DIR, ROLE, *MOUNTS = ARGV
RESOURCES = {}
DELAYED = []
PROPERTIES = {}
ACTIONS = {}

class Resource
  %i(command content mode owner group recursive supports).each do |property|
    define_method(property) { |value| instance_variable_set("@#{property}", value) }
  end

  def initialize(type, name)
    @type = type
    @name = name
    @action = { directory: :create, execute: :run, file: :create, service: :nothing }.fetch(type)
    @guards = []
    @notifications = []
  end

  def action(action)
    @action = action
  end

  def only_if(&block)
    @guards << [true, block]
  end

  def not_if(&block)
    @guards << [false, block]
  end

  def notifies(action, target, timing)
    @notifications << [action, target, timing]
  end

  def run(action = @action)
    return unless @guards.all? { |want, guard| want == !!guard.call }
    return unless change(action)
    @notifications.each do |notified_action, target, timing|
      case timing
      when :immediately then RESOURCES.fetch(target).run(notified_action)
      when :delayed then DELAYED << [target, notified_action]
      else abort "unknown timing #{timing}"
      end
    end
  end

  private

  # Returns whether anything changed.
  def change(action)
    case [@type, action]
    when %i(directory create)
      FileUtils.mkdir_p(@name)
      false
    when %i(file create)
      return false if File.exist?(@name) && File.read(@name) == @content
      File.write(@name, @content)
      report 'wrote', File.basename(@name)
    when %i(file delete)
      return false unless File.exist?(@name)
      File.delete(@name)
      report 'deleted', File.basename(@name)
    when %i(execute run)
      report 'ran', @command
    when %i(service restart)
      report 'restarted', @name
    when %i(service enable), %i(execute nothing)
      false
    else
      abort "unknown action #{action} of a #{@type}"
    end
  end

  def report(verb, what)
    puts "#{verb} #{what}"
    true
  end
end

%i(directory execute file service).each do |type|
  define_method(type) do |name, &block|
    resource = RESOURCES["#{type}[#{name}]"] = Resource.new(type, name)
    resource.instance_eval(&block)
    resource.run
  end
end

# What a custom resource's file is made of.
def unified_mode(*); end

def provides(*); end

def property(name, _type, name_property: false, default: nil, equal_to: nil)
  PROPERTIES[name] = { name_property: name_property, default: default }
end

def action(name, &block)
  ACTIONS[name] = block
end

def new_resource
  $new_resource
end

def k3s_node(name, &block)
  $new_resource = Object.new
  PROPERTIES.each do |property, options|
    value = options[:name_property] ? name : options[:default]
    $new_resource.define_singleton_method(property) { |*new| new.empty? ? value : value = new.first }
  end
  $new_resource.instance_eval(&block)
  ACTIONS.fetch(:configure).call
end

def node
  { 'k3s' => { 'config' => { 'node-ip' => '192.0.2.1' }, 'required_mounts' => MOUNTS, 'nameservers' => %w(192.0.2.53) } }
end

%W(resources/node.rb recipes/#{ROLE}.rb).each do |path|
  file = "#{COOKBOOK}/#{path}"
  eval(File.read(file).gsub(%r{(?<=['"])/etc/}, "#{WORK_DIR}/etc/"), TOPLEVEL_BINDING, file)
end
DELAYED.uniq.each { |target, action| RESOURCES.fetch(target).run(action) }
RUBY

FAILED=0

# setup <role> [no-unit]: a node with nothing on it but k3s's unit.
setup() {
  ROLE="$1"
  UNIT="$WORK_DIR/etc/systemd/system/k3s.service"
  [ "$ROLE" = server ] || UNIT="$WORK_DIR/etc/systemd/system/k3s-agent.service"
  DROP_IN="$UNIT.d/10-require-storage-mounts.conf"
  rm -rf "$WORK_DIR/etc"
  mkdir -p "$(dirname "$UNIT")"
  [ "${2:-}" = no-unit ] || touch "$UNIT"
}

# converge [required mount]...
converge() {
  STATUS=0
  "$RUBY" "$WORK_DIR/converge.rb" "$COOKBOOK" "$WORK_DIR" "$ROLE" "$@" > "$WORK_DIR/out" 2>&1 || STATUS=$?
}

# check <case> <RequiresMountsFor the drop-in has, or none> [change]...: the last
# converge made these changes and no others.
check() {
  local case="$1" want="$2" got=none
  shift 2
  [ ! -e "$DROP_IN" ] || got="$(sed -n 's/^RequiresMountsFor=//p' "$DROP_IN")"
  if [ "$STATUS" = 0 ] && [ "$got" = "$want" ] && [ "$(cat "$WORK_DIR/out")" = "$(printf '%s\n' "$@")" ]; then
    echo "ok: $ROLE: $case"
  else
    echo "FAIL: $ROLE: $case: waits for $got, want $want; the converge (status $STATUS):" >&2
    sed 's/^/  /' "$WORK_DIR/out" >&2
    FAILED=1
  fi
}

RELOAD='ran systemctl daemon-reload'
WROTE='wrote 10-require-storage-mounts.conf'
DELETED='deleted 10-require-storage-mounts.conf'

for role in agent server; do
  setup "$role"
  converge
  converge
  check 'a node that never had a required mount is left alone' none
  converge /srv/a /srv/b
  check 'required mounts are waited for, from the next start' '/srv/a /srv/b' "$WROTE" "$RELOAD"
  converge /srv/a /srv/b
  check 'the next converge changes nothing' '/srv/a /srv/b'
  converge /srv/a
  check 'one of two mounts is dropped' /srv/a "$WROTE" "$RELOAD"
  converge
  check 'the last mount is dropped, without a restart' none "$DELETED" "$RELOAD"
  converge
  check 'the converge after that changes nothing' none

  setup "$role" no-unit
  converge /srv/a
  check 'before k3s is installed, only its config is written' none 'wrote resolv.conf' 'wrote config.yaml'
  converge
  check 'no required mount before k3s is installed' none
  touch "$UNIT"
  converge /srv/a
  check 'the first converge after the install adds the wait' /srv/a 'wrote 20-exec-start.conf' "$RELOAD" "$WROTE" "$RELOAD"
done

exit "$FAILED"
