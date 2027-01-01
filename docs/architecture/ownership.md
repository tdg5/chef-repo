# Ownership of state

Drawn 2026-12-31 from commit `e54846f`.

| Store of truth | Owner | Who else writes it | Copies, and what refreshes them |
|---|---|---|---|
| Policies and cookbooks on `main` | This repository, by pull request | Nobody | A checkout on each machine, refreshed by `git pull` by hand |
| `policyfiles/*.lock.json`, gitignored, one set per machine | `bin/update-policies.sh` | `cinc export` rewrites it | None |
| `.cache/<node>`, the export | `bin/run.sh` | Nobody | Removed after each successful run |
| `.cache/<node>.file-cache`, downloads | cinc-client | `bin/run.sh` clears its cookbooks | None |
| Which commit a machine last applied | **Nobody** (F2) | | |
| `/etc/rancher/k3s/config.yaml` | `k3s` cookbook | Nobody | k3s's running flags, refreshed by a restart |
| k3s unit file | The k3s installer | The `k3s` cookbook adds drop-ins | None |
| k3s URL and join token (`*.service.env`) | Operator, through the install scripts | Nobody. Chef leaves it alone | None |
| k3s version | tdg5/infrastructure, by its upgrade controller | The install scripts, once | The settings here listed in [Before a k3s upgrade](../k3s-cluster.md#before-a-k3s-upgrade) |
| Live node labels and taints | The kubelet, from `config.yaml`, at registration | Operator, by `kubectl` | Selectors and tolerations in tdg5/infrastructure |
| Node addresses | Router reservations, by the operator | `node-ip` in each policy repeats them | The etcd rules in the shared policy and the NFS clients in zendesk's (both checked by CI), the UPS client settings, `docs/k3s-cluster.md`, manifests in tdg5/infrastructure (F15) |
| ufw rules | `ufw` cookbook, which only adds | Operator, who deletes by hand | None |
| Data disks: partition, format, mount, fstab | `cluster-storage`, from the policy's volume list | Operator, who wipes and removes | The k3s mount guard (F3) |
| NFS export | `nfs-server` and `cluster-storage` on zendesk | The provisioner in tdg5/infrastructure creates directories in it | None |
| Container AppArmor profile | `kube-prep` | containerd, only if none is loaded | It is itself a copy of containerd's default (F4) |
| UPS status | java (`ups::server`) | Nobody | Each `ups::client` follows it |
| SMART self-test schedule | `smartd` cookbook, hour set per policy | Nobody | Metrics are exported by tdg5/infrastructure |
| Cinc version | `bin/install-cinc.sh`, which installs or upgrades to the versions it pins | Operator, who reruns it on each machine (F9) | CI pins the same Workstation |
| Reboots | kured, in tdg5/infrastructure | Operator | None |

"F" numbers refer to the [2026-12-31 review](reviews/2026-12-31.md).
