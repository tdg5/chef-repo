name 'k3s-bare-metal-server'

default_source :supermarket

cookbook 'etcdctl', path: '../cookbooks/etcdctl'
cookbook 'k3s', path: '../cookbooks/k3s'
cookbook 'ufw', path: '../cookbooks/ufw'

# The shared cerberus bare-metal k3s server config and firewall rules, included
# by every bare-metal control-plane host's own policy (the host policy pins the
# node-specific node-ip / node-label / kubelet-arg, and must also set
# ufw.allow_from to the pod/service CIDRs and ufw.forward_policy ACCEPT, as every
# cerberus node does). Bare-metal hosts are multi-user and run ufw.
#
# Converging a change here: bin/run.sh rebuilds this policy's lockfile and the
# host's when this file is newer than its lock (`bin/update-policies.sh <host>`
# forces it). A k3s.config change restarts k3s on every server it reaches, so
# converge one server at a time and wait for the node to be Ready with three
# started etcd members before the next.
# etcdctl: k3s bundles none, and member removal and recovery need it.
run_list('etcdctl', 'ufw')

# Declarative k3s server config shared by every bare-metal control-plane node --
# the ONLY source of these flags. A flag missing here is a flag k3s no longer
# gets. These keys are owned here: a host policy that includes this one must
# not set them (an array set in both an included and an including policy fails
# the policy build with an attribute merge conflict).
#   disable: components this cluster replaces or must not run --
#     gateway-api-crd  k3s >= 1.37 (and the 1.36.5 backport) otherwise force-takes
#                      over the Gateway API CRDs as standard channel, clobbering
#                      the experimental set envoy-gateway-crds installs. It must be
#                      disabled BEFORE the first start on such a version: disabling
#                      it later uninstalls the chart, deleting the CRDs and every
#                      Gateway/Route with them.
#     servicelb        MetalLB owns LoadBalancer Services.
#     traefik          Envoy Gateway is the ingress.
#   kube-apiserver-arg runtime-config: also serve the beta
#     certificates.k8s.io/v1beta1 API (ClusterTrustBundle, PodCertificateRequest)
#     for clients that still speak it. Those resources are GA and served at
#     certificates.k8s.io/v1 by default since k8s 1.37; beta group versions are
#     off unless enabled here. Drop this BEFORE upgrading to a k8s release that
#     removes v1beta1 -- kube-apiserver refuses to start on a runtime-config entry
#     for an unknown group version.
#   etcd-expose-metrics: serve etcd's metrics (and /health) on node-ip:2381,
#     unauthenticated, for Prometheus.
#   etcd-s3, etcd-s3-config-secret: also upload every etcd snapshot to S3, with
#     the bucket and key from that Secret in kube-system (see "etcd snapshots in
#     S3" in docs/k3s-cluster.md). Only after secrets-encryption is on and the
#     old plaintext is gone from etcd: a snapshot holds every Secret.
#   secrets-encryption: encrypt Secrets in etcd, and so in etcd snapshots.
#     DANGER on a cluster that has never had it on: run `k3s secrets-encrypt
#     enable` on one server BEFORE converging any of them. Without that, each
#     server that restarts with this flag makes up its own key, and the servers
#     can't read each other's Secrets. Follow "Encrypting Secrets in etcd" in
#     docs/k3s-cluster.md.
#   secrets-encryption-provider: secretbox, because Kubernetes advises against
#     aescbc, k3s's default (padding-oracle attacks).
#   tls-san: the shared control-plane VIP every bare-metal server answers on.
# Every server must carry the same disable list and kube-apiserver-arg:
# servicelb is a cluster-wide setting k3s checks when a server joins, and a
# gateway-api-crd mismatch can delete every Gateway and Route.
# No kubelet-arg: the CPU/memory reservations are per host, set in each
# host's own policy. No write-kubeconfig-mode, so k3s's 0600 default applies on
# these multi-user hosts. No node-taint, which is feature 02's concern
# (crackbook only). No flannel-iface, because flannel follows node-ip, which is
# also per host.
default['k3s']['config'] = {
  'disable' => %w(gateway-api-crd servicelb traefik),
  'etcd-expose-metrics' => true,
  'etcd-s3' => true,
  'etcd-s3-config-secret' => 'k3s-etcd-snapshot-s3-config',
  'kube-apiserver-arg' => ['runtime-config=certificates.k8s.io/v1beta1=true'],
  'secrets-encryption' => true,
  'secrets-encryption-provider' => 'secretbox',
  'tls-san' => ['192.168.1.210'],
}

# Firewall rules shared by every bare-metal control-plane node, additive to the
# ufw cookbook's default allow list (cookbooks/ufw/attributes/default.rb). An
# extra ufw port on a host that includes this policy goes HERE, not in the host
# policy: an array set in both is a conflict.
#   6443/tcp       kube-apiserver, reachable from the whole LAN (clients, kubectl).
#   2379:2380/tcp  etcd client/peer traffic, one rule per etcd member. The
#                  members' addresses must match their hosts' node-ip; a host
#                  whose node-ip changes without this list loses its peers.
#                  This fences other LAN devices only: pod traffic masqueraded
#                  to a node IP, and the allow_from pod/service CIDRs, still
#                  reach it, and etcd's mutual TLS is the real control.
#   2381/tcp       etcd metrics, scraped by Prometheus from the LAN.
# The ufw recipe only adds rules: removing a member here also needs, on each
# server, `sudo ufw delete allow from <ip> to any port 2379:2380 proto tcp`.
etcd_members = {
  'zelle' => '192.168.1.122',
  'blackrock' => '192.168.1.184',
  'crackbook' => '192.168.1.124',
}

default['ufw']['allow'] = [
  { 'port' => 6443, 'proto' => 'tcp', 'comment' => 'k3s kube-apiserver' },
] + etcd_members.map do |member, ip|
  { 'port' => '2379:2380', 'proto' => 'tcp', 'from' => ip, 'comment' => "etcd client/peer (#{member})" }
end + [
  { 'port' => 2381, 'proto' => 'tcp', 'comment' => 'etcd metrics scrape' },
]

# The LAN's router. Setting it makes node-specific::usb-lan, which every server
# runs, configure the server's node-ip, default route and nameservers itself, so
# the control plane starts and keeps its addresses without a DHCP server.
default['usb_lan']['gateway'] = '192.168.1.1'
