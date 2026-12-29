#!/usr/bin/env bash
#
# Test which policy lock files run.sh rebuilds before it converges. It runs
# copies of run.sh and update-policies.sh in a scratch repo with stub `cinc`,
# `cinc-client` and `sudo`, so nothing is converged and no network, root or cinc
# is needed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

export CALLS="$WORK_DIR/calls"
STUBS="$WORK_DIR/stubs"
REPO="$WORK_DIR/repo"
POLICIES="$REPO/policyfiles"
mkdir "$STUBS"

# Stub `cinc`: a lock's revision is a checksum of the policyfile and of the
# included locks' revisions. Like the real one, `update` fails when an included
# policy has no lock, and `export` rewrites the lock it exports.
cat > "$STUBS/cinc" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
name="$(basename "$2" .rb)"
dir="$(dirname "$2")"
lock="$dir/$name.lock.json"
echo "$1 $name" >> "$CALLS"
case "$1" in
  update)
    [ "${OFFLINE_FOR:-}" != "$name" ] || { echo "Error: no network" >&2; exit 1; }
    included=""
    for i in $(sed -nE "s/^include_policy '([^']+)'.*/\1/p" "$2"); do
      included="$included    { \"name\": \"$i\", $(grep -m1 '"revision_id"' "$dir/$i.lock.json") }
"
    done
    revision="$( (cat "$2"; echo "$included") | cksum | tr -d ' ')"
    printf '{\n  "revision_id": "%s",\n  "name": "%s",\n  "included_policy_locks": [\n%s  ]\n}\n' \
      "$revision" "$name" "$included" > "$lock"
    ;;
  export)
    mkdir -p "$3"
    touch "$lock"
    ;;
  *) echo "unexpected: cinc $*" >&2; exit 1 ;;
esac
STUB
cat > "$STUBS/cinc-client" <<'STUB'
#!/bin/sh
echo converge >> "$CALLS"
STUB
cat > "$STUBS/sudo" <<'STUB'
#!/bin/sh
exec "$@"
STUB
chmod +x "$STUBS"/*

# A fresh repo with host -> middle -> base and host -> other, and every lock
# built. Times are set explicitly so no case depends on the clock.
setup() {
  local name
  rm -rf "$REPO"
  mkdir -p "$REPO/bin" "$POLICIES"
  cp "$SCRIPT_DIR/run.sh" "$SCRIPT_DIR/update-policies.sh" "$REPO/bin/"
  echo "name 'base'" > "$POLICIES/base.rb"
  echo "name 'other'" > "$POLICIES/other.rb"
  echo "name 'unrelated'" > "$POLICIES/unrelated.rb"
  printf "name 'middle'\ninclude_policy 'base', path: '.'\n" > "$POLICIES/middle.rb"
  printf "name 'host'\ninclude_policy 'middle', path: '.'\ninclude_policy 'other', path: '.'\n" \
    > "$POLICIES/host.rb"
  for name in base other middle host; do
    PATH="$STUBS:$PATH" cinc update "$POLICIES/$name.rb"
  done
  touch -t 202601010000 "$POLICIES"/*.rb
  touch -t 202601020000 "$POLICIES"/*.lock.json
  : > "$CALLS"
}

# Change a policyfile after the locks were built, as a git pull would.
edit() {
  echo "# changed" >> "$POLICIES/$1.rb"
  touch -t 202601030000 "$POLICIES/$1.rb"
}

run() {
  STATUS=0
  PATH="$STUBS:$PATH" "$REPO/bin/run.sh" host "$@" > "$WORK_DIR/out" 2>&1 || STATUS=$?
}

FAILED=0

# expect <case> <exit status> <calls, joined with commas>
expect() {
  local got
  got="$(paste -sd, "$CALLS")"
  if [ "$STATUS" = "$2" ] && [ "$got" = "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1: exit $STATUS, calls '$got'; want exit $2, calls '$3'" >&2
    cat "$WORK_DIR/out" >&2
    FAILED=1
  fi
}

CONVERGE="export host,converge"
REBUILD="update other,update base,update middle,update host"

setup
run
expect "up-to-date locks are reused, without the network" 0 "$CONVERGE"

setup
run --why-run
expect "a why-run reuses up-to-date locks too" 0 "$CONVERGE"

setup
rm "$POLICIES/host.lock.json"
run
expect "a missing host lock is built" 0 "$REBUILD,$CONVERGE"

setup
rm "$POLICIES"/*.lock.json
run
expect "a first converge builds every lock, included ones first" 0 "$REBUILD,$CONVERGE"

for name in host middle base; do
  setup
  edit "$name"
  run
  expect "a change to $name rebuilds the locks" 0 "$REBUILD,$CONVERGE"

  : > "$CALLS"
  run
  expect "the next run after a change to $name rebuilds nothing" 0 "$CONVERGE"
done

setup
edit unrelated
run
expect "a change to a policy the host doesn't include rebuilds nothing" 0 "$CONVERGE"

# The included lock is rebuilt on its own, and the host's older copy of it then
# gets a newer time from an export.
setup
edit base
PATH="$STUBS:$PATH" cinc update "$POLICIES/base.rb"
touch "$POLICIES/middle.lock.json" "$POLICIES/host.lock.json"
: > "$CALLS"
run
expect "a lock built from an included policy's old lock is rebuilt" 0 "$REBUILD,$CONVERGE"

setup
edit base
OFFLINE_FOR=base run
expect "a stale lock that can't be rebuilt stops the converge" 1 "update other,update base"
grep -q 'Not converging' "$WORK_DIR/out" || { echo "FAIL: no reason given" >&2; FAILED=1; }

setup
edit base
OFFLINE_FOR=host run
expect "a rebuild that fails halfway stops the converge" 1 "$REBUILD"
: > "$CALLS"
run
expect "the run after it rebuilds again" 0 "$REBUILD,$CONVERGE"

exit "$FAILED"
