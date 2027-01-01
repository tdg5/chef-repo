#!/usr/bin/env bash
#
# Test what install-cinc.sh installs: it runs a copy of the script with a stub
# `curl` in place of Cinc's installer and fake Cinc packages, so nothing is
# installed or converged and no network or root is needed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
export CALLS="$WORK_DIR/calls"
BIN="$WORK_DIR/bin"
OPT="$WORK_DIR/opt"

# The copy skips the root check, looks for packages under $WORK_DIR, and wants
# versions that don't change when the real ones do.
sed -e 's/\[ \$EUID -ne 0 \]/false/' -e "s#/opt/#$OPT/#g" \
  -e 's/^WORKSTATION_VERSION=.*/WORKSTATION_VERSION=26.1.0/' \
  -e 's/^CLIENT_VERSION=.*/CLIENT_VERSION=18.12.1/' \
  "$SCRIPT_DIR/install-cinc.sh" > "$WORK_DIR/install-cinc.sh"

# package <project> <version>: install a fake package. Like the real ones, it
# points cinc-client on PATH at its own.
package() {
  mkdir -p "$OPT/$1/bin"
  printf '%s %s\n\nComponent  Installed Version\n' "$1" "$2" > "$OPT/$1/version-manifest.txt"
  printf '#!/bin/sh\necho "ran cinc-client" >> "$CALLS"\n' > "$OPT/$1/bin/cinc-client"
  chmod +x "$OPT/$1/bin/cinc-client"
  ln -sf "$OPT/$1/bin/cinc-client" "$BIN/cinc-client"
}

# setup: a host with no Cinc. Only the system tools the script needs are on PATH,
# so the test host's own Cinc isn't found.
setup() {
  rm -rf "$BIN" "$OPT"
  mkdir -p "$BIN"
  ln -s "$(command -v bash)" "$(command -v sort)" "$BIN/"
  # Prints an "installer" that records what it was asked to install.
  cat > "$BIN/curl" <<'STUB'
#!/bin/sh
echo 'echo "$*" >> "$CALLS"'
STUB
  chmod +x "$BIN/curl"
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

WORKSTATION='-P cinc-workstation -v 26.1.0'
CLIENT='-P cinc -v 18.12.1'

setup
expect 'a new host gets Workstation, then the client' "$WORKSTATION,$CLIENT"

setup
package cinc-workstation 26.1.0
package cinc 18.12.1
expect 'a rerun installs and runs nothing' ''

setup
package cinc-workstation 24.4.1064
package cinc 18.4.12
expect 'older versions are upgraded' "$WORKSTATION,$CLIENT"

setup
package cinc-workstation 26.1.0
package cinc 18.4.12
expect 'an older client is upgraded alone' "$CLIENT"

setup
package cinc-workstation 26.4.2
package cinc 18.13.0
expect 'newer versions are left alone' ''

setup
package cinc-workstation 26.1.0
expect "Workstation's own cinc-client doesn't stand in for the client" "$CLIENT"

setup
package cinc 18.12.1
package cinc-workstation 26.1.0
expect "the client is installed again if PATH has Workstation's cinc-client" "$CLIENT"

exit "$FAILED"
