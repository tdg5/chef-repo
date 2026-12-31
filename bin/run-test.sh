#!/usr/bin/env bash
#
# Test which policy lock files run.sh rebuilds before it converges, and what it
# records about each run, and when it refuses to converge a k3s server. It runs copies of run.sh and update-policies.sh in a scratch repo with stub `cinc`,
# `cinc-client` and `sudo`, so nothing is converged and no network, root or cinc
# is needed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

export CALLS="$WORK_DIR/calls"
# The records as they were while cinc-client ran.
export DURING="$WORK_DIR/during"
STUBS="$WORK_DIR/stubs"
REPO="$WORK_DIR/repo"
POLICIES="$REPO/policyfiles"
export CONVERGE_RECORD_DIR="$WORK_DIR/records"
export K3S_SERVER_DIR="$WORK_DIR/k3s-server"
export ETCD_WAIT_SECONDS=0
mkdir "$STUBS" "$DURING"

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
cp "$CONVERGE_RECORD_DIR"/last-* "$DURING" 2>/dev/null
[ -z "${KILL_RUN:-}" ] || kill -KILL "$PPID"
exit "${CLIENT_STATUS:-0}"
STUB
# Stub `etcdctl`: healthy, unless the call's number is in UNHEALTHY_CALLS.
cat > "$STUBS/etcdctl" <<'STUB'
#!/bin/sh
echo etcd-health >> "$CALLS"
call="$(grep -c etcd-health "$CALLS")"
case " ${UNHEALTHY_CALLS:-} " in
  *" $call "*) echo "member is unhealthy"; exit 1 ;;
esac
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
  rm -rf "$REPO" "$CONVERGE_RECORD_DIR" "$K3S_SERVER_DIR"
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

# recorded <case> <file> <key=value>...
recorded() {
  local case="$1" file="$2" want
  shift 2
  for want in "$@"; do
    if ! grep -qxF "$want" "$file" 2>/dev/null; then
      echo "FAIL: $case: no '$want' in $(basename "$file"):" >&2
      cat "$file" >&2 || true
      FAILED=1
      return
    fi
  done
  echo "ok: $case"
}

# absent <case> <file>
absent() {
  if [ -e "$2" ]; then
    echo "FAIL: $1: $(basename "$2") exists" >&2
    FAILED=1
  else
    echo "ok: $1"
  fi
}

LAST="$CONVERGE_RECORD_DIR/last-converge"
SUCCESS="$CONVERGE_RECORD_DIR/last-success"
WHY_RUN="$CONVERGE_RECORD_DIR/last-why-run"

# The scratch repo as a git checkout, with its locks ignored as in this one.
commit_repo() {
  echo '*.lock.json' > "$REPO/.gitignore"
  git -C "$REPO" init -q
  git -C "$REPO" add .
  git -C "$REPO" -c user.name=test -c user.email=test@example.com \
    -c commit.gpgsign=false commit -qm test --no-verify
  COMMIT="$(git -C "$REPO" rev-parse HEAD)"
}

setup
commit_repo
run
recorded "a converge is recorded with its commit" "$LAST" policy=host mode=converge \
  result=ok exit_status=0 "commit=$COMMIT" uncommitted_changes=no
recorded "a converge that worked is the last success" "$SUCCESS" result=ok "commit=$COMMIT"
recorded "a run says it is running until it ends" "$DURING/last-converge" result=running finished=

cp "$LAST" "$WORK_DIR/before"
run --why-run
recorded "a why-run is recorded on its own" "$WHY_RUN" mode=why-run result=ok
if cmp -s "$LAST" "$WORK_DIR/before"; then
  echo "ok: a why-run leaves the last converge's record alone"
else
  echo "FAIL: a why-run changed the last converge's record" >&2
  FAILED=1
fi

touch "$REPO/cookbook-notes.txt"
run
recorded "a file a converge doesn't use isn't an uncommitted change" "$LAST" uncommitted_changes=no
FIRST="$COMMIT"
edit host
git -C "$REPO" -c user.name=test -c user.email=test@example.com \
  -c commit.gpgsign=false commit -qam second --no-verify
edit host
CLIENT_STATUS=3 run
expect "a failed converge keeps cinc-client's exit status" 3 "$(paste -sd, "$CALLS")"
recorded "a failed converge is recorded" "$LAST" result=failed exit_status=3 uncommitted_changes=yes
recorded "a failed converge leaves the last success alone" "$SUCCESS" result=ok "commit=$FIRST"

setup
edit base
OFFLINE_FOR=base run
recorded "a converge stopped by a stale lock is recorded" "$LAST" result=failed exit_status=1 \
  commit=unknown uncommitted_changes=unknown
absent "a run that never worked leaves no last success" "$SUCCESS"

setup
KILL_RUN=1 run
recorded "a killed converge is still marked as running" "$LAST" result=running
absent "a killed converge is no success" "$SUCCESS"

# A plain file where the directory should be makes every write fail.
setup
touch "$CONVERGE_RECORD_DIR"
run
expect "a record that can't be written doesn't fail the converge" 0 "$CONVERGE"
grep -q 'Warning: could not record' "$WORK_DIR/out" || { echo "FAIL: no warning" >&2; FAILED=1; }
rm -f "$CONVERGE_RECORD_DIR"

# A machine whose k3s has an etcd member of its own.
setup_server() {
  setup
  mkdir -p "$K3S_SERVER_DIR/db/etcd/member"
}

setup_server
run
expect "a server converges between two etcd checks" 0 "export host,etcd-health,converge,etcd-health"

setup_server
UNHEALTHY_CALLS=1 run
expect "a server doesn't converge while an etcd member is down" 1 "export host,etcd-health"
grep -q 'skip-etcd-check' "$WORK_DIR/out" || { echo "FAIL: the override isn't named" >&2; FAILED=1; }
recorded "the refusal is recorded" "$LAST" result=failed exit_status=1

setup_server
UNHEALTHY_CALLS=2 ETCD_WAIT_SECONDS=30 run
expect "a server's converge waits for etcd to recover" 0 \
  "export host,etcd-health,converge,etcd-health,etcd-health"
recorded "a converge etcd recovered from is a success" "$SUCCESS" result=ok

setup_server
UNHEALTHY_CALLS=2 run
expect "a converge fails when etcd doesn't recover" 1 "export host,etcd-health,converge,etcd-health"
absent "a converge etcd didn't recover from is no success" "$SUCCESS"

setup_server
CLIENT_STATUS=3 run
expect "a server's failed converge keeps cinc-client's exit status" 3 "export host,etcd-health,converge"

setup_server
UNHEALTHY_CALLS="1 2" run --skip-etcd-check
expect "--skip-etcd-check converges a server whatever etcd says" 0 "$CONVERGE"

setup_server
UNHEALTHY_CALLS=1 run --why-run
expect "a server's why-run doesn't ask etcd" 0 "$CONVERGE"

setup_server
run --why-run --skip-etcd-check
expect "options can be combined" 0 "$CONVERGE"

setup
run --nonsense
expect "an unknown option is refused" 2 ""

exit "$FAILED"
