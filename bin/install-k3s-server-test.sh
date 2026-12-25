#!/usr/bin/env bash
#
# Smoke-test install-k3s-server.sh: a stub `curl` stands in for get.k3s.io and
# prints a tiny installer that records the arguments and environment it got,
# and a stub `k3s` records whether the /readyz wait ran. No network or root is
# needed. Every case runs under `env -i`, so the caller's environment can't
# change the result.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/install-k3s-server.sh"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
BIN="$WORK_DIR/bin"
mkdir -p "$BIN"

# Stub `curl`: notes that it ran, then prints the stub installer.
cat > "$BIN/curl" <<'STUB'
#!/usr/bin/env bash
touch "$WORK_DIR/curl-called"
cat <<'INSTALLER'
#!/usr/bin/env sh
set -eu
env | grep -E '^(K3S_|INSTALL_K3S_)' | sort > "$WORK_DIR/env.out"
printf '%s\n' "$@" > "$WORK_DIR/args.out"
INSTALLER
STUB
# Stub `systemctl`: `is-enabled` succeeds only when K3S_UNIT_ENABLED=1.
cat > "$BIN/systemctl" <<'STUB'
#!/usr/bin/env bash
[ "$1" = is-enabled ] && [ "${K3S_UNIT_ENABLED:-}" = 1 ]
STUB
# Stub `k3s`: the /readyz wait is its only caller.
cat > "$BIN/k3s" <<'STUB'
#!/usr/bin/env bash
touch "$WORK_DIR/k3s-called"
STUB
chmod +x "$BIN/curl" "$BIN/k3s" "$BIN/systemctl"

fail() { echo "FAIL: $*" >&2; exit 1; }

# run VAR=value ...: runs the script in a clean environment; returns its status.
run() {
  rm -f "$WORK_DIR"/{curl-called,k3s-called,env.out,args.out}
  env -i PATH="$BIN:/usr/bin:/bin" WORK_DIR="$WORK_DIR" "$@" bash "$SCRIPT" \
    >"$WORK_DIR/stdout" 2>"$WORK_DIR/stderr"
}
has_env() { grep -qx "$1" "$WORK_DIR/env.out"; }
lacks_env() { ! grep -q "^$1=" "$WORK_DIR/env.out"; }

TOKEN=K10fake::server:not-a-real-secret
JOIN=(K3S_TOKEN="$TOKEN" K3S_URL=https://192.168.1.210:6443
      INSTALL_K3S_VERSION=v1.37.0+k3s1 INSTALL_K3S_SKIP_START=true K3S_BARE_ARGS=1)

# --- K3S_BARE_ARGS=1: joining an HA control plane -------------------------

run "${JOIN[@]}" INSTALL_K3S_CHANNEL=latest || fail "bare join exited non-zero: $(cat "$WORK_DIR/stderr")"
[ "$(cat "$WORK_DIR/args.out")" = server ] || fail "bare join should pass exactly 'server' (got '$(tr '\n' ' ' < "$WORK_DIR/args.out")')"
echo "ok: K3S_BARE_ARGS=1 passes only 'server'"
for kv in K3S_URL=https://192.168.1.210:6443 K3S_TOKEN="$TOKEN" \
          INSTALL_K3S_VERSION=v1.37.0+k3s1 INSTALL_K3S_SKIP_START=true; do
  has_env "$kv" || fail "${kv%%=*} did not reach the installer"
done
echo "ok: K3S_URL, K3S_TOKEN, INSTALL_K3S_VERSION and INSTALL_K3S_SKIP_START are not dropped"
has_env INSTALL_K3S_SKIP_ENABLE=true || fail "bare join must set INSTALL_K3S_SKIP_ENABLE=true"
echo "ok: bare join leaves the unit disabled (INSTALL_K3S_SKIP_ENABLE=true)"
lacks_env INSTALL_K3S_CHANNEL || fail "INSTALL_K3S_CHANNEL reached the installer although INSTALL_K3S_VERSION is set"
echo "ok: INSTALL_K3S_VERSION wins over INSTALL_K3S_CHANNEL"
lacks_env K3S_BARE_ARGS || fail "K3S_BARE_ARGS reached the installer (it would land in k3s.service.env)"
echo "ok: K3S_BARE_ARGS stays out of the installer's environment"
[ ! -e "$WORK_DIR/k3s-called" ] || fail "INSTALL_K3S_SKIP_START=true still waited on /readyz"
echo "ok: no /readyz wait with INSTALL_K3S_SKIP_START=true"

# --- K3S_BARE_ARGS=1 refusals: nothing is downloaded ----------------------

refused() { # refused <reason> VAR=value ...
  local why=$1; shift
  if run "$@"; then fail "bare join should refuse $why"; fi
  [ ! -e "$WORK_DIR/curl-called" ] || fail "bare join ran the installer despite $why"
  echo "ok: bare join refuses $why"
}
refused "a missing INSTALL_K3S_SKIP_START" K3S_TOKEN="$TOKEN" K3S_BARE_ARGS=1
refused "NODE_IP" "${JOIN[@]}" NODE_IP=192.168.1.122
refused "K3S_EXTRA_ARGS" "${JOIN[@]}" K3S_EXTRA_ARGS=--node-ip=192.168.1.122
refused "K3S_BARE_ARGS=true" K3S_TOKEN="$TOKEN" K3S_BARE_ARGS=true INSTALL_K3S_SKIP_START=true
refused "an already-enabled k3s.service" "${JOIN[@]}" K3S_UNIT_ENABLED=1

# --- default (VM) path ----------------------------------------------------

run K3S_TOKEN="$TOKEN" INSTALL_K3S_SKIP_START=true || fail "default path exited non-zero: $(cat "$WORK_DIR/stderr")"
args="$(tr '\n' ' ' < "$WORK_DIR/args.out")"
for flag in --disable=traefik --disable=servicelb --disable=gateway-api-crd \
            --secrets-encryption --secrets-encryption-provider=secretbox; do
  case " $args" in *" $flag "*) ;; *) fail "default path dropped '$flag' (got '$args')" ;; esac
done
echo "ok: the default path still passes the --disable and --secrets-encryption flags"
has_env INSTALL_K3S_CHANNEL=stable || fail "default path should install from the stable channel"
lacks_env INSTALL_K3S_SKIP_ENABLE || fail "default path must not skip enabling the unit"
echo "ok: the default path uses the stable channel and enables the unit"

run K3S_TOKEN="$TOKEN" || fail "default path without INSTALL_K3S_SKIP_START exited non-zero"
[ -e "$WORK_DIR/k3s-called" ] || fail "default path without INSTALL_K3S_SKIP_START skipped the /readyz wait"
echo "ok: without INSTALL_K3S_SKIP_START the script waits on /readyz"

# --- the header never shows the token set to a literal value --------------

if grep -E '^#' "$SCRIPT" | grep -qE 'K3S_TOKEN=[^$]'; then
  fail "the header sets K3S_TOKEN to a literal value on an example command line"
fi
echo "ok: header never shows K3S_TOKEN=<value> on an example command line"
