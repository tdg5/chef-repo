#!/usr/bin/env bash
#
# Smoke-test install-k3s-agent.sh: a stub `curl` stands in for get.k3s.io and a
# plain `sh` stands in for the real installer, so no network access or root is
# needed. It checks that K3S_URL, K3S_TOKEN and INSTALL_K3S_VERSION reach the
# installer's environment unmolested, and that the header no longer claims the
# agent token is "the same as the server" or shows it set inline on the
# example command line.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/install-k3s-agent.sh"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

OUT_FILE="$WORK_DIR/env.out"

# Stub `curl`: ignores its arguments and prints a tiny installer script to
# stdout, exactly as install-k3s-agent.sh expects to pipe into `sh`. The
# printed script records what reached ITS environment.
cat > "$WORK_DIR/curl" <<'STUB'
#!/usr/bin/env bash
cat <<'INSTALLER'
#!/usr/bin/env sh
set -eu
{
  echo "INSTALL_K3S_VERSION=${INSTALL_K3S_VERSION:-}"
  echo "INSTALL_K3S_CHANNEL=${INSTALL_K3S_CHANNEL:-}"
  echo "K3S_URL=${K3S_URL:-}"
  echo "K3S_TOKEN_LEN=${#K3S_TOKEN}"
} > "$OUT_FILE"
INSTALLER
STUB
chmod +x "$WORK_DIR/curl"

PATH="$WORK_DIR:$PATH" \
OUT_FILE="$OUT_FILE" \
K3S_URL="https://192.168.1.60:6443" \
K3S_TOKEN="a-fake-agent-join-token" \
INSTALL_K3S_VERSION="v1.37.0+k3s1" \
  "$SCRIPT"

[ -f "$OUT_FILE" ] || { echo "FAIL: installer never ran (no $OUT_FILE)" >&2; exit 1; }

# shellcheck disable=SC1090
. "$OUT_FILE"

[ "$INSTALL_K3S_VERSION" = "v1.37.0+k3s1" ] ||
  { echo "FAIL: INSTALL_K3S_VERSION did not reach the installer (got '$INSTALL_K3S_VERSION')" >&2; exit 1; }

[ "$K3S_URL" = "https://192.168.1.60:6443" ] ||
  { echo "FAIL: K3S_URL did not reach the installer (got '$K3S_URL')" >&2; exit 1; }

[ -n "$K3S_TOKEN_LEN" ] && [ "$K3S_TOKEN_LEN" -gt 0 ] ||
  { echo "FAIL: K3S_TOKEN did not reach the installer non-empty" >&2; exit 1; }

echo "ok: INSTALL_K3S_VERSION, K3S_URL and K3S_TOKEN reach the installer"

# The header must no longer claim the agent token is the server's, nor show it
# set inline on the example's command line.
if grep -q "same as the server" "$SCRIPT"; then
  echo "FAIL: :12's 'same as the server' survives" >&2
  exit 1
fi

if grep -E '^#.*\./install-k3s-agent\.sh' "$SCRIPT" | grep -q 'K3S_TOKEN='; then
  echo "FAIL: the example's command line still sets K3S_TOKEN= inline" >&2
  exit 1
fi

echo "ok: header no longer claims the token is the server's, or sets it inline"
