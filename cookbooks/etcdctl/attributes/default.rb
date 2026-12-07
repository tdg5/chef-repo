# Match the etcd that k3s embeds (k3s's go.mod replaces go.etcd.io/etcd/server/v3
# with v3.7.1-k3s1 as of k3s v1.37.0+k3s1). Bump this with a k3s upgrade that
# moves etcd's minor version. The checksums are the release's SHA256SUMS entries
# for etcd-v<version>-linux-<arch>.tar.gz.
default['etcdctl']['checksums'] = {
  'amd64' => 'e8cd3fa8064c98137c5dbd78b76f969417ace84efb83c481041d7a52ffdd8fb9',
  'arm64' => 'd7e25e08f694b6ed7792fc7b7a891fe2c3f3d3dccfe2f3bfdb1547b0eb75b6da',
}
default['etcdctl']['version'] = 'v3.7.1'
