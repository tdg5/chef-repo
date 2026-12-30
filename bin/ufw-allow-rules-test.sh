#!/usr/bin/env bash
#
# Test which allow rules the ufw cookbook's default recipe adds: it runs the
# recipe's own `not_if` guards against a stub `ufw` that prints a saved
# `ufw status`, so no firewall, root or network is needed. Needs a ruby: the one
# on PATH, or the one Cinc brings.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RECIPE="$SCRIPT_DIR/../cookbooks/ufw/recipes/default.rb"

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

# Columns and padding as ufw prints them.
cat > "$WORK_DIR/status" <<'STATUS'
Status: active

To                         Action      From
--                         ------      ----
22/tcp                     ALLOW       192.168.1.0/24             # SSH from LAN
22/tcp                     ALLOW       Anywhere                   # SSH (router-forwarded 61922)
10250/tcp                  ALLOW       192.168.1.0/24             # k3s kubelet
7946/tcp                   ALLOW       192.168.1.0/24             # MetalLB memberlist
2379:2380/tcp              ALLOW       192.168.1.122              # etcd client/peer (zelle)
2379:2380/tcp              ALLOW       192.168.1.200             
6443/tcp                   ALLOW       192.168.1.16/28            # k3s kube-apiserver
8080/tcp                   ALLOW       192.168.1.77
22/tcp (v6)                ALLOW       Anywhere (v6)              # SSH (router-forwarded 61922)

STATUS

cat > "$WORK_DIR/ufw" <<'STUB'
#!/bin/sh
[ "$*" = status ] || { echo "unexpected: ufw $*" >&2; exit 1; }
cat "$STATUS_FILE"
STUB
chmod +x "$WORK_DIR/ufw"

# Just enough of Chef's recipe DSL to collect each execute's name and guard.
cat > "$WORK_DIR/added.rb" <<'RUBY'
class Resource
  attr_reader :guard

  def not_if(command)
    @guard = command
  end

  def method_missing(*); end

  def respond_to_missing?(*)
    true
  end
end

def package(*); end

def node
  port, proto, from = ARGV[1..3]
  rule = { 'port' => port, 'proto' => proto, 'comment' => 'test' }
  rule['from'] = from if from
  { 'ufw' => { 'lan_cidr' => '192.168.1.0/24', 'allow' => [rule], 'allow_from' => [],
               'enabled' => true, 'forward_policy' => 'DROP' } }
end

$guards = []

def execute(name, &block)
  resource = Resource.new
  resource.instance_eval(&block)
  $guards << resource.guard if name.match?(%r{\Aufw allow \S+/\S+ from })
end

load ARGV[0]
abort "expected 1 allow rule, got #{$guards.length}" unless $guards.length == 1
abort 'the allow rule has no not_if' unless $guards.first
puts $guards.first
RUBY

FAILED=0

# check <present|added> <port> <proto> [<from>]
check() {
  local want="$1" guard got
  shift
  guard="$("$RUBY" "$WORK_DIR/added.rb" "$RECIPE" "$@")"
  if STATUS_FILE="$WORK_DIR/status" PATH="$WORK_DIR:$PATH" sh -c "$guard"; then
    got=present
  else
    got=added
  fi
  if [ "$got" = "$want" ]; then
    echo "ok: $* is $want"
  else
    echo "FAIL: $* is $got, want $want" >&2
    FAILED=1
  fi
}

# Rules that exist: with a comment, without one, and with nothing after the source.
check present 22 tcp
check present 22 tcp any
check present 2379:2380 tcp 192.168.1.122
check present 2379:2380 tcp 192.168.1.200
check present 6443 tcp 192.168.1.16/28
check present 8080 tcp 192.168.1.77

# A source that is only the start of an existing rule's source.
check added 2379:2380 tcp 192.168.1.12
check added 2379:2380 tcp 192.168.1.20
check added 6443 tcp 192.168.1.16
check added 8080 tcp 192.168.1.7

# Another port, protocol or source than the existing rule's.
check added 1025 tcp
check added 250 tcp
check added 7946 udp
check added 10250 tcp any
check added 2379:2380 tcp 192.168.1.184

exit "$FAILED"
