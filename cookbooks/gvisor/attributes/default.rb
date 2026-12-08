# gVisor's apt repository publishes one suite per dated release
# (https://storage.googleapis.com/gvisor/releases/dists/<release>/), each with
# a single `runsc` package holding runsc and containerd-shim-runsc-v1. Pinning
# the suite and the package version keeps a converge from moving the runtime;
# bump both together, deliberately.
default['gvisor']['release'] = '20261207'

architecture = node['kernel']['machine']
default['gvisor']['architecture'] = (
  if architecture == 'x86_64'
    'amd64'
  elsif architecture == 'aarch64' || architecture == 'arm64'
    'arm64'
  end
)

# The k3s service whose containerd gets the runsc runtime: 'k3s-agent' on an
# agent, 'k3s' on a server.
default['gvisor']['k3s_service'] = 'k3s-agent'

# runsc's options, written to its own config file (not the package's
# /etc/containerd/runsc.toml, a dpkg conffile) and read by the shim for every
# sandbox it starts, so a change applies to new pods without a k3s restart.
# Keys are runsc flag names; values are strings.
#   platform        kvm: needs /dev/kvm. systrap, the default, ran jig's
#                   fork-heavy scripts/linear-test.sh about 35 times slower in
#                   Substrate's sandboxes.
#   overlay2        root:self: the root overlay's upper layer is file-backed,
#                   so the kubelet's ephemeral-storage accounting sees writes.
#   systemd-cgroup  the kubelet's cgroupDriver is systemd (as is runc's
#                   SystemdCgroup in k3s's containerd), so the cgroup paths it
#                   hands the runtime are systemd slices.
default['gvisor']['runsc_config'] = {
  'overlay2' => 'root:self',
  'platform' => 'kvm',
  'systemd-cgroup' => 'true',
}
