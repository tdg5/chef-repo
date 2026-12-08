#!/usr/bin/env bash
#
# Make k3s's bundled CoreDNS highly available by running 2 replicas instead of
# the packaged default of 1.
#
# WHY: k3s ships CoreDNS as a single-replica Deployment. When that one pod is
# rescheduled (a node reboot/drain, a k3s restart) the WHOLE cluster loses DNS
# for the gap — every pod doing a lookup in that window fails. CoreDNS already
# carries a per-hostname topologySpreadConstraint, so a second replica is forced
# onto a different node automatically; we only need to bump the replica count.
#
# HOW: a plain `kubectl scale`, leaving k3s in charge of everything else. k3s
# re-applies its bundled coredns.yaml on every start (and whenever the file
# changes, e.g. after an upgrade), but it patches with a 3-way merge against the
# last-applied copy, so it only ever touches fields the manifest sets — and the
# bundled manifest has never set `replicas` (checked k3s v1.33 through v1.37).
# The scaled count therefore survives restarts and upgrades, while k3s keeps
# updating the image, Corefile, RBAC and Service itself, and its supervisor keeps
# maintaining the NodeHosts key in the coredns ConfigMap.
#
# This replaced (2026-09-21) an approach that generated coredns-ha.yaml from the
# bundle and dropped coredns.yaml.skip so k3s stopped applying its own copy. That
# froze CoreDNS at whatever image it was generated from (upgrades don't re-run
# this script), and its takeover of the kube-dns Service failed on every apply
# cycle: creating a Service whose pinned clusterIP is already allocated fails as
# Invalid rather than AlreadyExists, and only AlreadyExists makes k3s's apply
# adopt an existing object. The cerberus cluster was migrated off it by hand.
#
# CAVEATS: the count lives on the live Deployment, not in a file — a recreated
# Deployment comes back at 1 until this runs again, and if a future k3s bundle
# ever sets `replicas` itself, that value wins on the next apply. Check
# `kubectl -n kube-system get deploy coredns` after k3s upgrades.
#
# Server-only (it uses the server's bundled kubectl) and idempotent. Run it on
# a server as root / via sudo after bootstrapping a cluster.
#
# Environment:
#   COREDNS_REPLICAS   (optional) desired replica count (default: 2)
set -euo pipefail

REPLICAS="${COREDNS_REPLICAS:-2}"

case "$REPLICAS" in
  ''|*[!0-9]*|0) echo "COREDNS_REPLICAS must be a positive integer, got '$REPLICAS'" >&2; exit 1 ;;
esac

kubectl() { k3s kubectl -n kube-system "$@"; }

# A fresh server applies its bundled manifests shortly after the API comes up,
# so wait for the Deployment to exist rather than racing k3s to it.
for _ in $(seq 1 60); do
  kubectl get deploy coredns >/dev/null 2>&1 && break
  sleep 2
done

kubectl scale deploy coredns --replicas="$REPLICAS"
kubectl rollout status deploy coredns --timeout=180s
echo "CoreDNS HA: coredns Deployment at replicas=$REPLICAS"
