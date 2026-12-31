#!/usr/bin/env bash
#
# Usage: check-policies.sh
#
# Check the policies of cerberus's bare-metal k3s nodes. The servers are the
# policyfiles that run k3s::server or include k3s-bare-metal-server. The agents
# are the others that run k3s::agent or name the k3s cookbook, except those
# labelled jig-worker=phave: VMs on a Phave Mac, which run no ufw. It builds their
# locks in a scratch directory, so the locks in policyfiles/ are neither read nor
# changed, works out the attributes each host would get, and fails unless every
# lock builds, on every node:
#
#   - the ufw cookbook's default rules are kept and applied before k3s starts.
#
# and on every server:
#
#   - no host policy sets a key the shared policy sets. Cinc refuses to build a
#     lock from two different values, but lets the same value, or an override, by.
#   - k3s's `disable` list is the expected one.
#   - ufw opens etcd's ports to each server's node-ip, and to nothing else but
#     the pod and service CIDRs.
#
# Needs jq, Cinc Workstation and the network (cinc asks the Supermarket for the
# apt cookbook, and to resolve even the local ones). Converges nothing, and needs
# no root.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHARED=k3s-bare-metal-server

for tool in cinc jq; do
  command -v "$tool" >/dev/null || { echo "FAIL: no $tool on PATH" >&2; exit 1; }
done

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
POLICIES="$WORK_DIR/policyfiles"
mkdir "$WORK_DIR/bin" "$POLICIES"
cp "$REPO_DIR/bin/update-policies.sh" "$WORK_DIR/bin/"
cp "$REPO_DIR"/policyfiles/*.rb "$POLICIES/"
cp -R "$REPO_DIR/cookbooks" "$WORK_DIR/"

INCLUDES_SHARED="include_policy[[:space:]]+['\"]${SHARED}['\"]"
PHAVE_LABEL="['\"]jig-worker=phave['\"]"
SERVERS=()
AGENTS=()
OWN_POLICIES=()
for file in "$POLICIES"/*.rb; do
  name="$(basename "$file" .rb)"
  [ "$name" != "$SHARED" ] || continue
  if ! grep -qE "^[^#]*(k3s::server|$INCLUDES_SHARED)" "$file"; then
    # The cookbook line too, so that an agent whose run list loses k3s::agent
    # fails below rather than going unchecked.
    if grep -qE "^[^#]*(k3s::agent|cookbook[[:space:]]+['\"]k3s['\"])" "$file" &&
       ! grep -qE "^[^#]*$PHAVE_LABEL" "$file"; then
      AGENTS+=("$name")
    fi
    continue
  fi
  SERVERS+=("$name")
  # The host's policy without the shared one, whose lock holds only what the
  # host itself sets: a host's real lock doesn't say where a value came from.
  sed -E "/^[[:space:]]*$INCLUDES_SHARED/d" "$file" > "$POLICIES/$name-own.rb"
  OWN_POLICIES+=("$name-own")
done
[ "${#SERVERS[@]}" -gt 0 ] || { echo "FAIL: found no k3s server policies" >&2; exit 1; }
[ "${#AGENTS[@]}" -gt 0 ] || { echo "FAIL: found no k3s agent policies" >&2; exit 1; }
echo "Building the policies of the k3s servers: ${SERVERS[*]}"
echo "and of the bare-metal k3s agents: ${AGENTS[*]}"

BUILT=1
"$WORK_DIR/bin/update-policies.sh" "$SHARED" "${OWN_POLICIES[@]}" "${SERVERS[@]}" "${AGENTS[@]}" \
  > "$WORK_DIR/build.log" 2>&1 || BUILT=""

FAILED=0

# report <host> <what holds> <problems, one per line>
report() {
  local problem
  if [ -z "$3" ]; then
    echo "ok: $1: $2"
  else
    while read -r problem; do
      echo "FAIL: $1: $problem" >&2
    done <<< "$3"
    FAILED=1
  fi
}

# This comes before the build's result, because a key set twice can be what
# stopped the build, and needs only the locks built first.
for host in "${SERVERS[@]}"; do
  if [ -f "$POLICIES/$SHARED.lock.json" ] && [ -f "$POLICIES/$host-own.lock.json" ]; then
    problems="$(jq -r --slurpfile shared "$POLICIES/$SHARED.lock.json" '
      # The path of each value that is not itself a hash.
      def settings:
        if type == "object" then to_entries[] | [.key] + (.value | settings) else [] end;
      def set_by_policy: [(.default_attributes, .override_attributes) | settings] | unique;
      ($shared[0] | set_by_policy) as $owned
      | set_by_policy[] | select(. as $path | $owned | index([$path]))
      | "sets \(join(".")), which k3s-bare-metal-server owns"
    ' "$POLICIES/$host-own.lock.json")"
    report "$host" "sets no key the shared policy sets" "$problems"
  fi
done

if [ -z "$BUILT" ]; then
  cat "$WORK_DIR/build.log" >&2
  echo "FAIL: could not build the policies (output above); the other checks did not run" >&2
  exit 1
fi

# The attributes a converge would give each node, merged by Chef itself, since
# the locks don't hold the cookbooks' defaults. Writes attributes.json:
# {"cookbook": <the defaults alone>, "nodes": {<host>: <merged>}}. Not to stdout,
# where cinc puts its own warnings.
# shellcheck disable=SC2016 # Ruby, not shell
MERGE_ATTRIBUTES='
  require "chef/node"
  require "json"
  dir, *hosts = ARGV
  attributes = lambda do |lock|
    node = Chef::Node.new
    %w(k3s ufw).each { |name| node.from_file("#{dir}/cookbooks/#{name}/attributes/default.rb") }
    node.attributes.role_default = lock["default_attributes"]
    node.attributes.role_override = lock["override_attributes"]
    { "k3s" => node["k3s"], "ufw" => node["ufw"] }
  end
  nodes = hosts.to_h do |host|
    [host, attributes.call(JSON.parse(File.read("#{dir}/policyfiles/#{host}.lock.json")))]
  end
  File.write("#{dir}/attributes.json",
             JSON.generate("cookbook" => attributes.call({}), "nodes" => nodes))
'
cinc exec ruby -e "$MERGE_ATTRIBUTES" "$WORK_DIR" "${SERVERS[@]}" "${AGENTS[@]}"

# check <host> <what holds> <jq filter>: the filter prints a line per problem. It
# reads the host's lock, with $node its merged attributes, $cookbook the
# cookbooks' defaults and $members every server's node-ip.
check() {
  local problems
  problems="$(jq -r --arg host "$1" --arg servers "${SERVERS[*]}" --slurpfile attributes "$WORK_DIR/attributes.json" '
    def rule: "\(.port)/\(.proto) from \(.from // "the whole LAN")";
    # Whether a ufw rule covers a port. A rule names one, a:b or a,b.
    def covers($port):
      .port | tostring | split(",")
      | any(.[]; split(":") | map(tonumber) | .[0] <= $port and .[-1] >= $port);
    $attributes[0].nodes[$host] as $node
    | $attributes[0].cookbook as $cookbook
    | [$attributes[0].nodes[$servers | split(" ")[]].k3s.config["node-ip"] | values] as $members
    | '"$3" "$POLICIES/$1.lock.json")"
  report "$1" "$2" "$problems"
}

# check_ufw <host> <k3s recipe>
# shellcheck disable=SC2016 # jq, not shell
check_ufw() {
  check "$1" "the ufw cookbook's default rules apply before k3s starts" '
    (select($cookbook.ufw.allow == []) | "the ufw cookbook has no default rules"),
    ($cookbook.ufw.allow - $node.ufw.allow | .[] | "loses the ufw cookbook rule \(rule)"),
    (select($node.ufw.enabled | not) | "ufw is not enabled"),
    (.run_list | index("recipe[ufw::default]") as $ufw | index("recipe['"$2"']") as $k3s
      | if $ufw == null then "does not run ufw"
        elif $k3s != null and $ufw > $k3s then "runs ufw only after '"$2"'"
        else empty end)'
}

# shellcheck disable=SC2016 # jq, not shell
for host in "${SERVERS[@]}"; do
  check "$host" "is a server built on the shared policy" '
    (select(any(.included_policy_locks[]; .name == "k3s-bare-metal-server") | not)
      | "does not include k3s-bare-metal-server"),
    (select(.run_list | index("recipe[k3s::server]") | not) | "does not run k3s::server"),
    (select(.run_list | index("recipe[k3s::agent]")) | "runs k3s::agent"),
    (select($node.k3s.config["node-ip"] | not) | "sets no k3s node-ip")'

  check "$host" "k3s disables exactly the expected components" '
    ["gateway-api-crd", "servicelb", "traefik"] as $want
    | ($node.k3s.config.disable // [] | sort) as $got
    | select($got != $want) | "k3s disables \($got), want \($want)"'

  check "$host" "only the servers can reach etcd through ufw" '
    ($node.ufw.allow[] | select(covers(2379) or covers(2380))
      | select(.from as $from | $members | index([$from]) | not)
      | "ufw opens etcd to more than the servers\u0027 node-ips: \(rule)"),
    ($members[] as $ip
      | [$node.ufw.allow[] | select(.from == $ip and .proto == "tcp")] as $rules
      | select(any($rules[]; covers(2379)) and any($rules[]; covers(2380)) | not)
      | "no ufw rule lets the server at \($ip) reach etcd on 2379:2380/tcp"),
    ($node.ufw.allow_from - ["10.42.0.0/16", "10.43.0.0/16"] | .[]
      | "ufw.allow_from opens every port, with etcd, to \(.)")'

  check_ufw "$host" k3s::server
done

for host in "${AGENTS[@]}"; do
  check "$host" "is an agent" '
    select(.run_list | index("recipe[k3s::agent]") | not) | "does not run k3s::agent"'

  check_ufw "$host" k3s::agent
done

exit "$FAILED"
