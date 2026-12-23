#!/usr/bin/env bash
#
# Install k3s as a control-plane server and wait until its API is ready.
#
# Driven entirely by environment variables so the SAME script works in
# several contexts with no changes:
#   - Bootstrapping a new cluster's first server, e.g.
#       sudo bash -c 'K3S_TOKEN=$(cat <root-only file>) ./install-k3s-server.sh'
#   - Joining an HA control plane: K3S_BARE_ARGS=1 passes only `server` since
#     chef's config.yaml is the only source of flags once the node is handed
#     to chef (chef-repo cookbooks/k3s/attributes/default.rb:1-9). It requires
#     INSTALL_K3S_SKIP_START=true and leaves the unit neither started nor
#     enabled: chef's next converge enables it, and the operator starts it once
#     config.yaml and the drop-ins are in place. The token is the cluster's
#     server token (/var/lib/rancher/k3s/server/token on an existing server):
#       sudo bash -c 'K3S_TOKEN=$(cat <root-only file>) K3S_URL=https://192.168.1.210:6443 \
#         INSTALL_K3S_VERSION=v1.37.0+k3s1 INSTALL_K3S_SKIP_START=true K3S_BARE_ARGS=1 \
#         ./install-k3s-server.sh'
#
# Environment:
#   K3S_TOKEN              (required) pre-shared cluster join token
#   NODE_IP                (optional) IP to advertise. When set, k3s/flannel are
#                          pinned to the interface holding it and it's added as a
#                          TLS SAN. Needed on multi-NIC hosts;
#                          on a single-NIC desktop you can omit it and let k3s
#                          autodetect. Refused when K3S_BARE_ARGS=1.
#   INSTALL_K3S_CHANNEL    (optional) k3s channel or pinned version (default: stable).
#                          Ignored when INSTALL_K3S_VERSION is set.
#   INSTALL_K3S_VERSION    (optional) pin an exact k3s version, e.g. v1.37.0+k3s1,
#                          instead of a channel. Takes precedence over
#                          INSTALL_K3S_CHANNEL when both are set.
#   K3S_URL                (optional) an existing server's API URL. Set this when
#                          the node is joining an HA control plane instead of
#                          bootstrapping the first server.
#   INSTALL_K3S_SKIP_START (optional) "true" skips starting the k3s service,
#                          and so the /readyz wait below. The installer still
#                          enables the unit unless K3S_BARE_ARGS=1.
#   K3S_BARE_ARGS          (optional) "1" passes only `server` to the installer:
#                          no --disable, --write-kubeconfig-mode or --node-ip.
#                          Use this once the node will be handed to chef, whose
#                          config.yaml is then the only source of flags. Needs
#                          INSTALL_K3S_SKIP_START=true; also sets
#                          INSTALL_K3S_SKIP_ENABLE=true, so a reboot before chef
#                          has written config.yaml can't start a bare server.
#   K3S_EXTRA_ARGS         (optional) extra args appended verbatim to the install,
#                          for genuinely per-run/per-host tweaks. Refused when
#                          K3S_BARE_ARGS=1. NOTE: the
#                          traefik/servicelb disables are NOT set here -- they're
#                          baked into the args array below (see comment there).
#
set -euo pipefail

: "${K3S_TOKEN:?K3S_TOKEN is required}"

die() { echo "install-k3s-server.sh: $*" >&2; exit 1; }
case "${K3S_BARE_ARGS:-}" in ''|1) ;; *) die "K3S_BARE_ARGS must be 1 or unset" ;; esac
case "${INSTALL_K3S_SKIP_START:-}" in ''|true|false) ;; *) die "INSTALL_K3S_SKIP_START must be true, false or unset" ;; esac

IFACE=""
if [ "${K3S_BARE_ARGS:-}" = "1" ]; then
  # A bare server must not start before chef's config.yaml exists: started
  # bare, it would run with Traefik, servicelb and the Gateway API CRD chart on,
  # and turning gateway-api-crd off later deletes every Gateway and Route.
  [ "${INSTALL_K3S_SKIP_START:-}" = "true" ] || die "K3S_BARE_ARGS=1 needs INSTALL_K3S_SKIP_START=true"
  [ -z "${NODE_IP:-}" ] || die "K3S_BARE_ARGS=1 takes node-ip from chef's config.yaml; unset NODE_IP"
  [ -z "${K3S_EXTRA_ARGS:-}" ] || die "K3S_BARE_ARGS=1 passes only \`server\`; unset K3S_EXTRA_ARGS"
  # INSTALL_K3S_SKIP_ENABLE only stops the installer enabling the unit; one that
  # is already enabled would start bare on the next boot.
  if systemctl is-enabled --quiet k3s 2>/dev/null; then
    die "K3S_BARE_ARGS=1: k3s.service is already enabled; disable it first (systemctl disable k3s)"
  fi
  export INSTALL_K3S_SKIP_ENABLE=true

  # chef's config.yaml is the only source of flags once the node is handed to
  # chef (see "Node configuration after bootstrap" in docs/k3s-cluster.md) -- pass
  # nothing else so the installer never bakes a flag chef will also set (a
  # doubled flag, e.g. --node-ip, stops the kubelet from starting).
  args=(server)
else
  # Disable the bundled components this cluster replaces with a GitOps stack:
  #   --disable=traefik          k3s's bundled Traefik ingress; Envoy Gateway
  #                              replaces it.
  #   --disable=servicelb        the embedded Klipper LB; MetalLB replaces it (both
  #                              would fight over LoadBalancer Services if left on).
  #   --disable=gateway-api-crd  k3s >= 1.37 (and the 1.36.5 backport) otherwise
  #                              force-takes-over the Gateway API CRDs as standard
  #                              channel, clobbering the experimental set Envoy
  #                              Gateway installs. It must be off from FIRST boot:
  #                              disabling it later uninstalls the chart and
  #                              deletes the CRDs, and every Gateway/Route with
  #                              them. (Older k3s ignores the unknown name.)
  # Encrypt Secrets in etcd from the first boot, so no plaintext one is ever
  # stored (turning it on later is a careful, multi-restart procedure):
  #   --secrets-encryption --secrets-encryption-provider=secretbox
  # These are `k3s server`-only flags and are baked in here (not passed via
  # K3S_EXTRA_ARGS) so they (a) never reach the agent install, which would reject
  # them, and (b) carry to bare metal unchanged. See docs/k3s-cluster.md,
  # "Disabled bundled components".
  #
  # These flags only carry the node until its first chef converge: after that,
  # this repo's k3s-bare-metal-server policy writes the full config to
  # /etc/rancher/k3s/config.yaml and resets the unit's ExecStart to a bare
  # `k3s server` (k3s doesn't de-duplicate a flag set in both places). Keep the two
  # in step. See docs/k3s-cluster.md, "Node configuration after bootstrap".
  args=(server --write-kubeconfig-mode 644
        --disable=traefik --disable=servicelb --disable=gateway-api-crd
        --secrets-encryption --secrets-encryption-provider=secretbox)

  if [ -n "${NODE_IP:-}" ]; then
    # Pick the interface that actually holds NODE_IP so flannel/k3s don't bind to
    # an unrelated NIC (e.g. a VM's NAT management interface).
    IFACE=$(ip -o -4 addr show | awk -v ip="$NODE_IP" '$4 ~ "^"ip"/" {print $2; exit}')
    if [ -z "$IFACE" ]; then echo "no interface holds $NODE_IP" >&2; exit 1; fi
    args+=(--node-ip "$NODE_IP" --flannel-iface "$IFACE" --tls-san "$NODE_IP")
  fi
fi

# The token is deliberately NOT an argument: args land in the world-readable unit
# file. The installer copies K3S_TOKEN from its environment into the root-only
# k3s.service.env instead. The settings reach it as exported variables (an
# `env` command carrying the token would put it in a process's argv).
# K3S_BARE_ARGS is unset first: the installer copies every K3S_* variable into
# that env file, and this one is meant for this script only.
unset K3S_BARE_ARGS
export K3S_TOKEN
if [ -n "${INSTALL_K3S_VERSION:-}" ]; then
  unset INSTALL_K3S_CHANNEL
  export INSTALL_K3S_VERSION
else
  export INSTALL_K3S_CHANNEL="${INSTALL_K3S_CHANNEL:-stable}"
fi
if [ -n "${K3S_URL:-}" ]; then export K3S_URL; fi
if [ -n "${INSTALL_K3S_SKIP_START:-}" ]; then export INSTALL_K3S_SKIP_START; fi

# shellcheck disable=SC2086  # K3S_EXTRA_ARGS is intentionally word-split
curl -sfL https://get.k3s.io | sh -s - "${args[@]}" ${K3S_EXTRA_ARGS:-}

if [ "${INSTALL_K3S_SKIP_START:-}" = "true" ]; then
  echo "k3s server installed, start skipped${NODE_IP:+ on $NODE_IP via ${IFACE}}"
else
  # Don't return until the API is actually serving, so agents join a live server.
  until k3s kubectl get --raw='/readyz' >/dev/null 2>&1; do sleep 2; done
  echo "k3s server ready${NODE_IP:+ on $NODE_IP via ${IFACE}}"
fi
