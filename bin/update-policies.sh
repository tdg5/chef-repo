#!/bin/bash

# Usage: update-policies.sh [--if-stale] [POLICY_NAME...]
#
# With no arguments, updates the lock file of every policy in policyfiles/.
# With one or more policy names (e.g. "titan"), updates only those policies and
# the policies they include, directly or transitively, dependencies first.
#
# With --if-stale, updates them only when at least one of their lock files is
# missing or stale, and otherwise does nothing, which needs no network.

set -e -o pipefail

# From https://stackoverflow.com/a/4774063
REPO_DIR="$( cd -- "$(dirname "$0")/.." >/dev/null 2>&1 ; pwd -P )"

POLICY_FILES_DIR="$REPO_DIR/policyfiles"

# Prints the names of the policies a policy file includes, one per line
included_policy_names() {
  sed -nE "s/^[[:space:]]*include_policy[[:space:]]+['\"]([^'\"]+)['\"].*/\1/p" "$1"
}

# Prints a policy lock file's revision id. The lock's own comes first in the
# file, before those of the policies it includes.
lock_revision_id() {
  sed -nE '/"revision_id"/{s/.*"revision_id": *"([^"]+)".*/\1/p;q;}' "$1"
}

# Prints why a policy file's lock file needs an update, or nothing if it doesn't
stale_reason() {
  local policy_file="$1"
  local lock_file="${policy_file%.rb}.lock.json"
  local included_name included_lock_file

  if [ ! -f "$lock_file" ]; then
    echo "$lock_file is missing"
    return
  fi
  if [ "$policy_file" -nt "$lock_file" ]; then
    echo "$policy_file is newer than its lock file"
    return
  fi
  # A lock file holds a copy of what each included policy's lock file said when
  # it was generated. Compare revisions, not times: `cinc export` rewrites the
  # lock file it exports, so a stale one can be the newer file.
  for included_name in $(included_policy_names "$policy_file"); do
    included_lock_file="$POLICY_FILES_DIR/$included_name.lock.json"
    if [ ! -f "$included_lock_file" ]; then
      echo "$included_lock_file is missing"
      return
    fi
    if ! grep -qF "\"$(lock_revision_id "$included_lock_file")\"" "$lock_file"; then
      echo "$lock_file was generated from another revision of $included_name"
      return
    fi
  done
}

IF_STALE=""
if [ "$1" = "--if-stale" ]; then
  IF_STALE=1
  shift
fi

if [ $# -eq 0 ]; then
  REMAINING_POLICY_FILES=$(find "$POLICY_FILES_DIR" -name '*.rb')
else
  # Collect the requested policies plus everything they include
  PENDING_POLICY_NAMES="$*"
  SELECTED_POLICY_FILES=""
  while [ -n "$PENDING_POLICY_NAMES" ]; do
    set -- $PENDING_POLICY_NAMES
    POLICY_NAME=$(basename -s .rb "$1")
    shift
    PENDING_POLICY_NAMES="$*"

    POLICY_FILE="$POLICY_FILES_DIR/$POLICY_NAME.rb"
    if echo "$SELECTED_POLICY_FILES" | grep -qxF "$POLICY_FILE"; then
      continue
    fi
    if [ ! -f "$POLICY_FILE" ]; then
      echo "Unknown policy: $POLICY_NAME (no $POLICY_FILE)" 1>&2
      exit 1
    fi

    SELECTED_POLICY_FILES="$SELECTED_POLICY_FILES$POLICY_FILE
"
    PENDING_POLICY_NAMES="$PENDING_POLICY_NAMES $(included_policy_names "$POLICY_FILE" | tr '\n' ' ')"
    PENDING_POLICY_NAMES=$(echo "$PENDING_POLICY_NAMES" | xargs)
  done
  REMAINING_POLICY_FILES=$(printf '%s' "$SELECTED_POLICY_FILES")
fi

if [ -n "$IF_STALE" ]; then
  STALE_REASONS=$(
    for POLICY_FILE in $REMAINING_POLICY_FILES; do
      stale_reason "$POLICY_FILE"
    done
  )
  if [ -z "$STALE_REASONS" ]; then
    exit 0
  fi
  echo "$STALE_REASONS"
fi

POLICY_FILES_COUNT=$(echo "$REMAINING_POLICY_FILES" | wc -l | tr -d ' ')

echo "Updating $POLICY_FILES_COUNT policies..."

POLICY_FILES_UPDATED_COUNT=0

# Rudimentary dependency resolution algorithm that just checks every candidate
# every round to see which candidates have no more dependencies remaining. Does
# not handle missing dependencies, expects cinc to notice missing policies.
while [ -n "$REMAINING_POLICY_FILES" ]; do
  REMAINING_POLICY_NAMES_PATTERN=$(
    echo -n "$REMAINING_POLICY_FILES" |
    xargs basename -s .rb |
    tr '\n' '|' |
    sed -e 's/|$//'
  )
  QUOTES='"'"'"
  EXCLUSION_PATTERN="include_policy [^,]*[$QUOTES]($REMAINING_POLICY_NAMES_PATTERN)[$QUOTES]"

  # This is elaborate because grep -L exits with status code 1 if no files with
  # matches are found which is expected when all dependencies have been resolved
  ELIGIBLE_POLICY_FILES=$(
    {
      echo "$REMAINING_POLICY_FILES" | xargs grep -EL "$EXCLUSION_PATTERN"
    } || true
  )

  if [ -z "$ELIGIBLE_POLICY_FILES" ]; then
    echo 'Encountered cyclical dependency before all policies were updated' 1>&2
    echo "Policies that couldn't be updated:" 1>&2
    echo "$REMAINING_POLICY_FILES" 1>&2
    exit 1
  fi

  for POLICY_FILE in $ELIGIBLE_POLICY_FILES; do
    POLICY_FILES_UPDATED_COUNT=$(($POLICY_FILES_UPDATED_COUNT + 1))
    echo "[$POLICY_FILES_UPDATED_COUNT/$POLICY_FILES_COUNT] Updating $POLICY_FILE"
    cinc update "$POLICY_FILE"
    # This is elaborate because grep -v exits with status code 1 if no files with
    # matches are found which is expected when all dependencies have been resolved
    REMAINING_POLICY_FILES=$(
      {
        echo "$REMAINING_POLICY_FILES" | grep -v "$POLICY_FILE"
      } || true
    )
  done
done
