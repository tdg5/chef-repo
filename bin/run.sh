#!/bin/bash

set -e -o pipefail

# From https://stackoverflow.com/a/4774063
REPO_DIR="$( cd -- "$(dirname "$0")/.." >/dev/null 2>&1 ; pwd -P )"

NODE_NAME="$1"
if [ -z "$NODE_NAME" ]; then
  echo "Missing positional argument 1, NODE_NAME. Aborting." 1>&2
  exit 2
fi

# Optional second argument enables cinc-client why-run (dry-run) mode, which
# reports what would converge without making changes.
CINC_CLIENT_ARGS=()
if [ -n "$2" ]; then
  case "$2" in
    --why-run|--dry-run|-W)
      CINC_CLIENT_ARGS+=(--why-run)
      ;;
    *)
      echo "Unknown option: $2. Supported: --why-run|--dry-run|-W" 1>&2
      exit 2
      ;;
  esac
fi

POLICY_FILE="$REPO_DIR/policyfiles/$NODE_NAME.rb"
if [ ! -f "$POLICY_FILE" ]; then
  echo "No policyfile at $POLICY_FILE. Aborting." 1>&2
  exit 2
fi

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

cd "$EXPORT_DIR"
sudo cinc-client -z --config-option "file_cache_path=$FILE_CACHE_DIR" "${CINC_CLIENT_ARGS[@]}"
cd "$REPO_DIR"
sudo rm -rf "$EXPORT_DIR"
