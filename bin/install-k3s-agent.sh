#!/usr/bin/env bash
#
# Install k3s as an agent (worker) and join it to an existing server.
#
# Like install-k3s-server.sh, this is env-driven and runs on the joining host
# (docs/k3s-cluster.md has the join runbooks), e.g.
#   read -rs K3S_TOKEN; export K3S_TOKEN
#   sudo --preserve-env=K3S_TOKEN K3S_URL=https://192.168.1.210:6443 \
#     INSTALL_K3S_VERSION=v1.37.0+k3s1 ./install-k3s-agent.sh
#
# Environment:
#   K3S_URL              (required) server API URL, e.g. https://192.168.1.60:6443
#   K3S_TOKEN            (required) an agent join token from `k3s token create`
#                        run on the server -- NOT the server's own token
#   NODE_IP              (optional) IP to advertise; pins flannel to its NIC.
#                        Needed on multi-NIC hosts; omit on a single-NIC desktop.
#   INSTALL_K3S_CHANNEL  (optional) k3s release channel (default: stable)
#   INSTALL_K3S_VERSION  (optional) pin an exact k3s version, e.g. v1.37.0+k3s1.
#                        Passes through the environment unchanged; get.k3s.io
#                        prefers it to INSTALL_K3S_CHANNEL when both are set.
#   K3S_EXTRA_ARGS       (optional) extra args appended verbatim to the install
#
set -euo pipefail

: "${K3S_URL:?K3S_URL is required (e.g. https://192.168.1.60:6443)}"
: "${K3S_TOKEN:?K3S_TOKEN is required}"
INSTALL_K3S_CHANNEL="${INSTALL_K3S_CHANNEL:-stable}"

args=(agent)

if [ -n "${NODE_IP:-}" ]; then
  IFACE=$(ip -o -4 addr show | awk -v ip="$NODE_IP" '$4 ~ "^"ip"/" {print $2; exit}')
  if [ -z "$IFACE" ]; then echo "no interface holds $NODE_IP" >&2; exit 1; fi
  args+=(--node-ip "$NODE_IP" --flannel-iface "$IFACE")
fi

# shellcheck disable=SC2086  # K3S_EXTRA_ARGS is intentionally word-split
curl -sfL https://get.k3s.io \
  | INSTALL_K3S_CHANNEL="$INSTALL_K3S_CHANNEL" K3S_URL="$K3S_URL" K3S_TOKEN="$K3S_TOKEN" \
    sh -s - "${args[@]}" ${K3S_EXTRA_ARGS:-}

echo "k3s agent joined $K3S_URL${NODE_IP:+ on $NODE_IP via ${IFACE}}"
