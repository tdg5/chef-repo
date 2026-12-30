default['ufw']['enabled'] = true

# LAN/cluster CIDR that the allow rules below are scoped to. Because this is an
# IPv4 CIDR and there are no IPv6 allow rules, the host's routable IPv6 stays
# fully covered by the default-deny inbound policy.
default['ufw']['lan_cidr'] = '192.168.1.0/24'

# Default policy for the FORWARD chain. Kubernetes/k3s pod and service traffic
# is routed, so CNI nodes need 'ACCEPT'; plain hosts keep 'DROP'.
default['ufw']['forward_policy'] = 'DROP'

# CIDRs trusted for ALL ports (blanket `ufw allow from <cidr>`). Used for the
# k3s pod and service CIDRs so intra-cluster traffic is not filtered.
default['ufw']['allow_from'] = []

# Inbound allow rules, applied in order. SSH MUST be first so that enabling the
# firewall never severs the management connection.
#
# A policyfile's `default['ufw']['allow']` does NOT replace this list: Chef
# unions arrays set at default precedence, so every node gets these rules plus
# its policy's. Keep this to the rules every node needs; a node-specific port
# (e.g. NFSv4's 2049, zendesk only) goes in that node's policy. The exception is
# a node whose policy includes k3s-bare-metal-server: its extra ports go in that
# shared policy, because an array set in both an included and an including policy
# fails the policy build with an attribute merge conflict.
#
# The recipe only adds rules, so taking one out of here leaves it on converged
# nodes until it is deleted by hand
# (`ufw delete allow from <cidr> to any port <port> proto <proto>`).
default['ufw']['allow'] = [
  { 'port' => 22,    'proto' => 'tcp', 'comment' => 'SSH from LAN' },
  { 'port' => 8472,  'proto' => 'udp', 'comment' => 'k3s flannel VXLAN' },
  { 'port' => 10250, 'proto' => 'tcp', 'comment' => 'k3s kubelet' },
  { 'port' => 9100,  'proto' => 'tcp', 'comment' => 'k3s node-exporter scrape' },
  { 'port' => 7946,  'proto' => 'tcp', 'comment' => 'MetalLB memberlist' },
  { 'port' => 7946,  'proto' => 'udp', 'comment' => 'MetalLB memberlist' },
]
