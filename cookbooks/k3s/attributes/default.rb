# Declarative k3s node config, serialized verbatim to /etc/rancher/k3s/config.yaml.
# Keys mirror k3s CLI flags without the leading '--'; repeatable flags (like
# node-label or disable) are lists. Node-specific, so set the concrete config in
# the policyfile. This is the node's ONLY source of k3s flags: the k3s_node
# resource strips any flags an installer left on the unit's ExecStart, because
# k3s does not de-duplicate a flag set in both places (a doubled node-ip reads
# as two IPs and the kubelet refuses to start). Do NOT put the join token or
# server URL here -- they are secrets / per-install, and stay in the
# manually-created k3s[-agent].service.env.
default['k3s']['config'] = {}

# Mount points the k3s service must NOT start without. Rendered into a systemd
# drop-in as `RequiresMountsFor=`, which pulls each .mount unit in as a hard
# dependency and orders the service after it. This is the host-side guard for
# `local` PVs / local-path volumes on `nofail` data disks: without it, a disk
# that failed to mount lets the kubelet serve the empty root-fs fallback dir, so
# a workload silently runs on empty data. With it, k3s waits for (or fails on)
# the mount instead -- while `nofail` still keeps the box booting and reachable.
# Empty by default (no drop-in; one from an earlier list is removed); set the
# list in the policyfile, typically to the cluster-storage mount points.
# Effective on the next k3s start/boot -- applying it does not bounce the
# running service.
default['k3s']['required_mounts'] = []

# Upstream nameservers for pods that inherit the node's DNS (dnsPolicy
# Default), CoreDNS above all: its `forward . /etc/resolv.conf` sends every
# non-cluster name to them. Rendered to /etc/rancher/k3s/resolv.conf and passed
# as k3s's `resolv-conf` flag, so they are cluster-wide rather than per-node.
#
# Without this, k3s hands the kubelet systemd-resolved's upstream list
# (/run/systemd/resolve/resolv.conf): the router, 192.168.1.1, then Comcast's
# IPv6 resolvers from the router advertisement. Pods are IPv4-only, so when the
# router's DNS timed out CoreDNS's only fallbacks failed with "network is
# unreachable" and the lookup returned SERVFAIL (2026-12-09 15:06 UTC: jig runs'
# api.linear.app lookups, so atenet-egress fell back to IPv6 and failed). Two
# public IPv4 resolvers from different operators leave no unreachable upstream
# and no single point of failure. The router is left out: nothing in the
# cluster resolves a name only it knows (node names come from CoreDNS's
# NodeHosts), and CoreDNS picks upstreams at random, so keeping it would keep
# sending a share of lookups to the resolver that times out.
#
# Empty disables it: no file is written and k3s falls back to its default.
# Applying a change restarts k3s, which re-reads the flag.
default['k3s']['nameservers'] = %w(1.1.1.1 9.9.9.9)
