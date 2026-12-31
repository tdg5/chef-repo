#!/bin/bash

set -e -o pipefail

# From https://stackoverflow.com/a/4774063
REPO_DIR="$( cd -- "$(dirname "$0")/.." >/dev/null 2>&1 ; pwd -P )"

NODE_NAME="$1"
if [ -z "$NODE_NAME" ]; then
  echo "Missing positional argument 1, NODE_NAME. Aborting." 1>&2
  exit 2
fi

# Options, after the node name:
#   --why-run          (or --dry-run, -W) cinc-client's dry run: report what would
#                      converge without making changes.
#   --skip-etcd-check  converge a k3s server without asking whether etcd is
#                      healthy, before or after. For repairing a broken cluster.
CINC_CLIENT_ARGS=()
MODE=converge
CHECK_ETCD=1
for option in "${@:2}"; do
  case "$option" in
    --why-run|--dry-run|-W)
      CINC_CLIENT_ARGS+=(--why-run)
      MODE=why-run
      ;;
    --skip-etcd-check)
      CHECK_ETCD=""
      ;;
    '') ;;
    *)
      echo "Unknown option: $option. Supported: --why-run|--dry-run|-W, --skip-etcd-check" 1>&2
      exit 2
      ;;
  esac
done

POLICY_FILE="$REPO_DIR/policyfiles/$NODE_NAME.rb"
if [ ! -f "$POLICY_FILE" ]; then
  echo "No policyfile at $POLICY_FILE. Aborting." 1>&2
  exit 2
fi

# What this machine last ran, readable by anyone:
#   last-converge  the latest real run, whatever came of it
#   last-success   the latest real run that worked
#   last-why-run   the latest dry run, kept apart so it never passes for a converge
# `result` is `running` until the run ends, so a run that was killed still says so.
# `ok` means cinc-client finished without an error and, on a k3s server, that etcd
# was healthy afterwards.
RECORD_DIR="${CONVERGE_RECORD_DIR:-/var/lib/chef-repo}"
STARTED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
COMMIT="$(git -C "$REPO_DIR" rev-parse HEAD 2>/dev/null)" || COMMIT=unknown
# Only what a converge uses counts as uncommitted, untracked files included.
if CHANGES="$(git -C "$REPO_DIR" status --porcelain -- bin cookbooks policyfiles 2>/dev/null)"; then
  UNCOMMITTED=no
  [ -z "$CHANGES" ] || UNCOMMITTED=yes
else
  UNCOMMITTED=unknown
fi

# write_record <file name> <result> [exit status]
write_record() {
  local file="$RECORD_DIR/$1" finished=""
  [ "$2" = running ] || finished="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  # Moved into place, so a reader never sees half a record.
  sudo mkdir -p "$RECORD_DIR" &&
    printf '%s\n' "policy=$NODE_NAME" "mode=$MODE" "result=$2" "exit_status=${3:-}" \
      "commit=$COMMIT" "uncommitted_changes=$UNCOMMITTED" \
      "started=$STARTED" "finished=$finished" | sudo tee "$file.new" >/dev/null &&
    sudo chmod 0644 "$file.new" &&
    sudo mv "$file.new" "$file"
}

# Record the result on the way out, however the run ends. A record that can't be
# written gets a warning and leaves the run's own exit status alone.
SUCCEEDED=""
record_result() {
  local status=$? result=failed
  [ -z "$SUCCEEDED" ] || result=ok
  write_record "last-$MODE" "$result" "$status" ||
    echo "Warning: could not record this run in $RECORD_DIR." 1>&2
  if [ "$MODE" = converge ] && [ "$result" = ok ]; then
    write_record last-success ok "$status" ||
      echo "Warning: could not record this run in $RECORD_DIR." 1>&2
  fi
  exit "$status"
}
trap record_result EXIT
write_record "last-$MODE" running ||
  echo "Warning: could not record this run in $RECORD_DIR." 1>&2

# Lockfiles are gitignored and generated per-host, and the export below applies
# what the lock says, not what the policyfile says. So rebuild the host's lock,
# and those of the policies it includes, when any is missing or stale. That needs
# the network (cinc asks the Supermarket even for local cookbooks); up-to-date
# locks don't, so a converge still works offline. If the rebuild fails, stop:
# converging would apply the old policy.
if ! "$REPO_DIR/bin/update-policies.sh" --if-stale "$NODE_NAME"; then
  echo "Could not rebuild the stale lockfiles for $NODE_NAME. Not converging." 1>&2
  exit 1
fi

# The export holds only the policy's cookbooks. cinc export refuses a dir that
# isn't empty, and a fresh export is what keeps a run from using stale
# cookbooks, so it's removed before and after each run.
EXPORT_DIR="$REPO_DIR/.cache/$NODE_NAME"
if [ -d "$EXPORT_DIR" ]; then
  sudo rm -rf "$EXPORT_DIR"
fi

# cinc-client's file cache (downloaded files such as remote_file sources and apt
# repository keys) lives outside the export, so it survives between runs and an
# unchanged download stays unchanged instead of being fetched and acted on again
# every run. Left to its default it would sit inside the export dir and be
# removed with it. Local mode also syncs the cookbooks into its cookbooks/
# subdir; that copy is removed before each run so cookbooks still only ever come
# from the fresh export.
FILE_CACHE_DIR="$REPO_DIR/.cache/$NODE_NAME.file-cache"
sudo rm -rf "$FILE_CACHE_DIR/cookbooks"

cinc export "$POLICY_FILE" "$EXPORT_DIR"

# A converge can restart k3s, and with it this machine's etcd member. etcd needs
# two of the three servers, so on one of them converge only while every member is
# healthy, and don't call it done until they all are again. That keeps a rollout
# to one server at a time, except when two runs start at the same moment: nothing
# is locked. A server that hasn't joined yet has no member, and isn't checked.
K3S_SERVER_DIR="${K3S_SERVER_DIR:-/var/lib/rancher/k3s/server}"
ETCD_WAIT_SECONDS="${ETCD_WAIT_SECONDS:-300}"
if [ "$MODE" = why-run ] || ! sudo test -d "$K3S_SERVER_DIR/db/etcd/member"; then
  CHECK_ETCD=""
fi

# Asks every member in etcd's own member list, and fails if any isn't healthy.
etcd_healthy() {
  sudo etcdctl --endpoints=https://127.0.0.1:2379 \
    --cacert="$K3S_SERVER_DIR/tls/etcd/server-ca.crt" \
    --cert="$K3S_SERVER_DIR/tls/etcd/client.crt" \
    --key="$K3S_SERVER_DIR/tls/etcd/client.key" \
    endpoint health --cluster 2>&1
}

if [ -n "$CHECK_ETCD" ] && ! ETCD_HEALTH="$(etcd_healthy)"; then
  echo "$ETCD_HEALTH" 1>&2
  echo "Not every etcd member is healthy, and this converge could restart one more." 1>&2
  echo "Not converging. To repair a broken cluster, add --skip-etcd-check." 1>&2
  exit 1
fi

cd "$EXPORT_DIR"
sudo cinc-client -z --config-option "file_cache_path=$FILE_CACHE_DIR" "${CINC_CLIENT_ARGS[@]}"
cd "$REPO_DIR"
sudo rm -rf "$EXPORT_DIR"

if [ -n "$CHECK_ETCD" ]; then
  DEADLINE=$((SECONDS + ETCD_WAIT_SECONDS))
  until ETCD_HEALTH="$(etcd_healthy)"; do
    if [ "$SECONDS" -ge "$DEADLINE" ]; then
      echo "$ETCD_HEALTH" 1>&2
      echo "Converged, but not every etcd member is healthy after ${ETCD_WAIT_SECONDS}s." 1>&2
      echo "Don't converge another server until they are." 1>&2
      exit 1
    fi
    sleep 2
  done
  echo "Every etcd member is healthy."
fi
SUCCEEDED=1
