#!/usr/bin/env bash
#
# Test what install-cinc.sh installs: it runs a copy of the script with a stub
# `curl` in place of Cinc's installer and stub Cinc programs, so nothing is
# installed or converged and no network or root is needed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
export CALLS="$WORK_DIR/calls"
BIN="$WORK_DIR/bin"
CLIENT="$WORK_DIR/opt/cinc/bin/cinc-client"

# The copy skips the root check and looks for the client under $WORK_DIR.
sed -e 's/\[ \$EUID -ne 0 \]/false/' -e "s#/opt/cinc/#$WORK_DIR/opt/cinc/#g" \
  "$SCRIPT_DIR/install-cinc.sh" > "$WORK_DIR/install-cinc.sh"

# stub <path>: a program that records that it ran.
stub() {
  printf '#!/bin/sh\necho "ran %s" >> "$CALLS"\n' "$(basename "$1")" > "$1"
  chmod +x "$1"
}

# setup: a host with no Cinc. Only the system tools the script needs are on PATH,
# so the test host's own Cinc isn't found.
setup() {
  rm -rf "$BIN" "$WORK_DIR/opt"
  mkdir -p "$BIN" "$(dirname "$CLIENT")"
  ln -s "$(command -v bash)" "$(command -v uname)" "$(command -v which)" "$BIN/"
  # Prints an "installer" that records what it was asked to install.
  cat > "$BIN/curl" <<'STUB'
#!/bin/sh
echo 'case "$*" in *cinc-workstation*) echo "install workstation" ;; *) echo "install client" ;; esac >> "$CALLS"'
STUB
  printf '#!/bin/sh\nexec "$@"\n' > "$BIN/sudo"
  chmod +x "$BIN/curl" "$BIN/sudo"
  : > "$CALLS"
}

FAILED=0

# expect <case> <calls, joined with commas>
expect() {
  local got status=0
  PATH="$BIN" "$BIN/bash" "$WORK_DIR/install-cinc.sh" > "$WORK_DIR/out" 2>&1 || status=$?
  got="$(paste -sd, "$CALLS")"
  if [ "$status" = 0 ] && [ "$got" = "$2" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1: exit $status, calls '$got'; want '$2'" >&2
    cat "$WORK_DIR/out" >&2
    FAILED=1
  fi
}

setup
expect 'a new host gets Workstation, then the client' 'install workstation,install client'

# As the two packages leave it: the client's removes Workstation's knife link.
setup
stub "$BIN/cinc"
stub "$CLIENT"
stub "$BIN/cinc-client"
expect 'a rerun installs and runs nothing' ''

setup
stub "$BIN/cinc"
stub "$BIN/knife"
stub "$BIN/cinc-client"
expect "Workstation's own cinc-client doesn't stand in for the client" 'install client'

setup
stub "$CLIENT"
stub "$BIN/cinc-client"
expect 'a host with only the client gets Workstation' 'install workstation'

exit "$FAILED"
