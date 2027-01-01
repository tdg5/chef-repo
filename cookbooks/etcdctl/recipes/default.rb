# etcdctl, for operating a k3s embedded-etcd cluster (member list/remove, endpoint
# health). k3s bundles no etcdctl, so install the upstream release binary. Point
# it at the local member with k3s's client certs:
#   sudo etcdctl --endpoints=https://127.0.0.1:2379 \
#     --cacert=/var/lib/rancher/k3s/server/tls/etcd/server-ca.crt \
#     --cert=/var/lib/rancher/k3s/server/tls/etcd/client.crt \
#     --key=/var/lib/rancher/k3s/server/tls/etcd/client.key member list
version = node['etcdctl']['version']
arch = node['kernel']['machine'] == 'aarch64' ? 'arm64' : 'amd64'
release = "etcd-#{version}-linux-#{arch}"
tarball = ::File.join(Chef::Config[:file_cache_path], "#{release}.tar.gz")
install_directory = "/opt/etcd/#{version}"
binary = ::File.join(install_directory, release, 'etcdctl')

# bin/run.sh starts every converge with an empty file cache, so the tarball is
# only fetched and extracted while this version's binary is missing.
remote_file tarball do
  checksum node['etcdctl']['checksums'][arch]
  not_if { ::File.exist?(binary) }
  source "https://github.com/etcd-io/etcd/releases/download/#{version}/#{release}.tar.gz"
end

archive_file tarball do
  destination install_directory
  not_if { ::File.exist?(binary) }
  # A dry run doesn't download the archive, and archive_file fails without it.
  not_if { Chef::Config[:why_run] && !::File.exist?(tarball) }
end

link '/usr/local/bin/etcdctl' do
  to binary
end
