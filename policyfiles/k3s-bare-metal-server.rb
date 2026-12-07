name 'k3s-bare-metal-server'

default_source :supermarket

cookbook 'k3s', path: '../cookbooks/k3s'
cookbook 'ufw', path: '../cookbooks/ufw'

# The shared cerberus bare-metal k3s server config and firewall rules, included
# by every bare-metal control-plane host's own policy (the host policy pins the
# node-specific node-ip / node-label / kubelet-arg). Unlike
# k3s-server.rb's Vagrant VM, bare-metal hosts are multi-user and run ufw.
run_list('ufw')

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
#   tls-san: the shared control-plane VIP every bare-metal server answers on.
#   etcd-expose-metrics: serve etcd's metrics for Prometheus scraping.
# No kubelet-arg: the CPU/memory reservations are per host, set in each
# host's own policy. No write-kubeconfig-mode, so k3s's 0600 default applies on
# these multi-user hosts. No node-taint, which is feature 02's concern
# (crackbook only). No flannel-iface, because flannel follows node-ip, which is
# also per host.
default['k3s']['config'] = {
  'disable' => %w(gateway-api-crd servicelb traefik),
  'etcd-expose-metrics' => true,
  'kube-apiserver-arg' => ['runtime-config=certificates.k8s.io/v1beta1=true'],
  'tls-san' => ['192.168.1.210'],
}

# Firewall rules shared by every bare-metal control-plane node, additive to the
# ufw cookbook's default allow list (cookbooks/ufw/attributes/default.rb). An
# extra ufw port on a host that includes this policy goes HERE, not in the host
# policy: an array set in both is a conflict.
#   6443/tcp  kube-apiserver, reachable from the whole LAN (clients, kubectl).
#   2379:2380/tcp  etcd client/peer traffic, scoped to the etcd members only
#     (zelle .122, blackrock .184, crackbook .124, and the retiring `server` VM
#     .200, whose rule goes once its member is removed), not the whole LAN.
#   2381/tcp  etcd metrics, scraped by Prometheus from the LAN.
default['ufw']['allow'] = [
  { 'port' => 6443, 'proto' => 'tcp', 'comment' => 'k3s kube-apiserver' },
  { 'port' => '2379:2380', 'proto' => 'tcp', 'from' => '192.168.1.122', 'comment' => 'etcd client/peer' },
  { 'port' => '2379:2380', 'proto' => 'tcp', 'from' => '192.168.1.184', 'comment' => 'etcd client/peer' },
  { 'port' => '2379:2380', 'proto' => 'tcp', 'from' => '192.168.1.124', 'comment' => 'etcd client/peer' },
  { 'port' => '2379:2380', 'proto' => 'tcp', 'from' => '192.168.1.200', 'comment' => 'etcd client/peer' },
  { 'port' => 2381, 'proto' => 'tcp', 'comment' => 'etcd metrics scrape' },
]
