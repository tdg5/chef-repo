#!/usr/bin/env bash
#
# Test the netplan file node-specific::usb-lan writes for each node that runs it.
# It renders the file from the node's own policyfile with the recipe itself, puts
# it beside a copy of the installer's file, and has the real netplan merge the
# two in a scratch root. No root, network or real host is needed. Needs netplan,
# and a ruby: the one on PATH, or the one Cinc brings.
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
command -v netplan >/dev/null || { echo "FAIL: no netplan" >&2; exit 1; }

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

# Just enough of Chef to read a policyfile's attributes and run the recipe.
# Writes the netplan file into <root>, and prints the run list, or the adapter's
# MAC and k3s's node-ip.
cat > "$WORK_DIR/render.rb" <<'RUBY'
require 'fileutils'
require 'yaml'

REPO, HOST, ROOT = ARGV

def tree
  Hash.new { |hash, key| hash[key] = tree }
end

def merge(low, high)
  low.merge(high) { |_, a, b| a.is_a?(Hash) && b.is_a?(Hash) ? merge(a, b) : b }
end

class Source
  attr_reader :attributes, :recipes, :included

  def initialize(file)
    @attributes = tree
    @recipes = []
    @included = []
    instance_eval(File.read(file), file)
  end

  def default
    @attributes
  end

  # The attributes files read a few of the policy's values.
  def node
    tree
  end

  def run_list(*recipes)
    @recipes = recipes
  end

  def include_policy(name, **)
    @included << name
  end

  def method_missing(*); end

  def respond_to_missing?(*)
    true
  end
end

policy = Source.new("#{REPO}/policyfiles/#{HOST}.rb")
if ROOT.nil?
  puts policy.recipes
  exit
end

sources = %w(k3s node-specific ufw).map { |name| Source.new("#{REPO}/cookbooks/#{name}/attributes/default.rb") }
sources += policy.included.map { |name| Source.new("#{REPO}/policyfiles/#{name}.rb") }
NODE = (sources + [policy]).map(&:attributes).reduce { |low, high| merge(low, high) }
NODE['hostname'] = HOST

def node
  NODE
end

class FileResource
  def content(content)
    @content = content
  end

  def write(path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, @content, perm: 0o600)
  end

  def method_missing(*); end

  def respond_to_missing?(*)
    true
  end
end

def file(path, &block)
  FileResource.new.tap { |resource| resource.instance_eval(&block) }.write("#{ROOT}#{path}")
end

def execute(*); end

recipe = "#{REPO}/cookbooks/node-specific/recipes/usb-lan.rb"
eval(File.read(recipe), TOPLEVEL_BINDING, recipe)
puts NODE['usb_lan']['mac'], NODE['k3s']['config']['node-ip']
RUBY

FAILED=0

# check <host> <what holds> <command...>
check() {
  local host="$1" what="$2"
  shift 2
  if "$@"; then
    echo "ok: $host: $what"
  else
    echo "FAIL: $host: $what" >&2
    FAILED=1
  fi
}

has() { grep -qxF -- "$1" "$NETWORK"; }
lacks() { ! grep -qE -- "$1" "$NETWORK"; }
before() { # <recipe> <recipe>: the policy runs both, in this order
  local first second
  first="$(grep -nxF -- "$1" <<< "$RECIPES" | cut -d: -f1)"
  second="$(grep -nxF -- "$2" <<< "$RECIPES" | cut -d: -f1)"
  [ -n "$first" ] && [ -n "$second" ] && [ "$first" -lt "$second" ]
}
one_unit() { [ "$(grep -lE "$MAC|$IFACE" "$ROOT"/run/systemd/network/*.network | wc -l)" = 1 ]; }
# The drop-in netplan writes for systemd-networkd-wait-online.
waits_for_final_name() {
  local waits
  waits="$(grep -rhE '^ExecStart=.*networkd-wait-online' "$ROOT/run/systemd")" || return 1
  grep -qF -- "-i $IFACE" <<< "$waits" && ! grep -qE -- '-i lo\b' <<< "$waits"
}

# The installer's files as they are on the nodes, with made-up MACs for all but
# the USB adapter.
onboard() { # <name> <dhcp4>
  printf '    %s:\n      dhcp4: %s\n      match:\n        macaddress: 00:00:5e:00:53:01\n      set-name: %s\n' "$1" "$2" "$1"
}
usb_eth() {
  printf '    usb-eth:\n      dhcp-identifier: mac\n      dhcp4: true\n      match:\n        macaddress: %s\n' "$MAC"
}
installer_file() {
  printf 'network:\n  version: 2\n  ethernets:\n'
  case "$1" in
    blackrock) onboard eno1 true ;;
    crackbook) onboard enx00005e005301 true ;;
    gal) onboard enp58s0f1 false; usb_eth ;;
    zelle) onboard enp4s0f2 true; usb_eth ;;
    *) echo "FAIL: $1 runs usb-lan; add its installer file to this test" >&2; exit 1 ;;
  esac
}

HOSTS=()
for policyfile in "$REPO_DIR"/policyfiles/*.rb; do
  host="$(basename "$policyfile" .rb)"
  RECIPES="$("$RUBY" -W0 "$WORK_DIR/render.rb" "$REPO_DIR" "$host")"
  grep -qxF 'node-specific::usb-lan' <<< "$RECIPES" && HOSTS+=("$host")
  # A server that doesn't run the recipe would depend on DHCP for its address.
  if grep -qxF 'k3s::server' <<< "$RECIPES" && grep -qF "include_policy 'k3s-bare-metal-server'" "$policyfile"; then
    check "$host" "a k3s server configures its own address" \
      before node-specific::usb-lan k3s::server
  fi
done
[ "${#HOSTS[@]}" -gt 0 ] || { echo "FAIL: no policy runs node-specific::usb-lan" >&2; exit 1; }

for host in "${HOSTS[@]}"; do
  ROOT="$WORK_DIR/$host"
  RECIPES="$("$RUBY" -W0 "$WORK_DIR/render.rb" "$REPO_DIR" "$host")"
  { read -r MAC; read -r NODE_IP; } < <("$RUBY" -W0 "$WORK_DIR/render.rb" "$REPO_DIR" "$host" "$ROOT")
  IFACE="enx${MAC//:/}"
  (umask 077; installer_file "$host" > "$ROOT/etc/netplan/00-installer-config.yaml")

  # At boot netplan sees the adapter before its rename. It lists the machine's
  # interfaces but reads their MACs under the root, so `lo`, which every machine
  # has, stands in for the adapter under its first name.
  mkdir -p "$ROOT/sys/class/net/lo"
  echo "$MAC" > "$ROOT/sys/class/net/lo/address"

  # It also asks udev to reload, which is refused without root and doesn't matter.
  netplan generate --root-dir "$ROOT" 2> "$WORK_DIR/errors" || { cat "$WORK_DIR/errors" >&2; exit 1; }

  check "$host" "one networkd unit configures the adapter" one_unit
  NETWORK="$(grep -lE "$MAC|$IFACE" "$ROOT"/run/systemd/network/*.network | head -1)"
  check "$host" "the adapter is named $IFACE" \
    grep -qxF "Name=$IFACE" "${NETWORK%.network}.link"
  check "$host" "the wait at boot is for that name, not the first one" waits_for_final_name
  check "$host" "chrony-online runs before the reconfigure" \
    before config::chrony-online node-specific::usb-lan

  if grep -qxF 'k3s::server' <<< "$RECIPES"; then
    check "$host" "DHCPv4 is off" lacks '^DHCP=(yes|ipv4)'
    check "$host" "holds k3s's node-ip" has "Address=$NODE_IP/24"
    check "$host" "holds a default route" has 'Gateway=192.168.1.1'
    check "$host" "holds nameservers" has 'DNS=1.1.1.1'
    check "$host" "keeps them without a link" has 'ConfigureWithoutCarrier=yes'
  else
    check "$host" "DHCPv4 is on" has 'DHCP=ipv4'
    check "$host" "holds no address of its own" lacks '^Address='
  fi
done

exit "$FAILED"
