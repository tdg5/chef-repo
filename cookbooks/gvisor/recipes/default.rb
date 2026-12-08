# gVisor (runsc) as a containerd runtime for k3s, so pods with a RuntimeClass
# whose handler is `runsc` run sandboxed. Its consumer is tdg5/infrastructure's
# jig-cluster-suite runner (the `gvisor` RuntimeClass); the node is admitted to
# that RuntimeClass by a `node-restriction.kubernetes.io/gvisor=runsc` label the
# operator sets by hand once runsc works here, never by this recipe (a kubelet
# cannot set that label on itself).
#
# Substrate's own sandboxes don't use this: its ateworker-gvisor workers carry
# their own runsc.

release = node['gvisor']['release']
k3s_service = node['gvisor']['k3s_service']
k3s_unit_path = "/etc/systemd/system/#{k3s_service}.service"
runsc_config_path = '/etc/rancher/k3s/runsc.toml'
containerd_drop_in_dir = '/var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.d'

apt_repository 'gvisor' do
  arch node['gvisor']['architecture']
  components ['main']
  distribution release
  key 'https://gvisor.dev/archive.key'
  uri 'https://storage.googleapis.com/gvisor/releases'
end

package 'runsc' do
  version "#{release}.0"
end

directory '/etc/rancher/k3s' do
  group 'root'
  mode '0755'
  owner 'root'
  recursive true
end

file runsc_config_path do
  content "# Managed by Chef (gvisor cookbook). Do not edit by hand.\n" \
          "[runsc_config]\n" +
          node['gvisor']['runsc_config'].sort.map { |key, value| "  #{key} = \"#{value}\"\n" }.join
  group 'root'
  mode '0644'
  owner 'root'
end

# k3s (v1.37, containerd 2.x) generates config.toml with
# `imports = [".../config-v3.toml.d/*.toml"]`, and containerd deep-merges an
# imported file's tables into the generated config, so this drop-in adds the
# runsc runtime and leaves runc's settings alone (checked on gal with
# `containerd config dump` before and after: the only difference is the runsc
# tables). That keeps k3s's own config.toml generation in charge, where a
# config-v3.toml.tmpl would replace it. containerd reads it only at start, so a
# change restarts k3s; pods survive the restart (the unit's KillMode=process).
directory containerd_drop_in_dir do
  group 'root'
  mode '0755'
  owner 'root'
  recursive true
end

file "#{containerd_drop_in_dir}/runsc.toml" do
  content <<~TOML
    # Managed by Chef (gvisor cookbook). Do not edit by hand.
    [plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.runsc]
      runtime_type = 'io.containerd.runsc.v1'

    [plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.runsc.options]
      TypeUrl = 'io.containerd.runsc.v1.options'
      ConfigPath = '#{runsc_config_path}'
  TOML
  group 'root'
  mode '0644'
  owner 'root'
  notifies :restart, "service[gvisor #{k3s_service}]", :delayed
end

# Its own resource name: the k3s cookbook's service resource lives inside the
# k3s_node resource, where a notification from here can't reach it. Restart
# only; enabling stays the k3s cookbook's. Skipped until k3s is installed.
service "gvisor #{k3s_service}" do
  action :nothing
  only_if { ::File.exist?(k3s_unit_path) }
  service_name k3s_service
  supports restart: true
end
