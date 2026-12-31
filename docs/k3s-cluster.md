# The cerberus k3s cluster

The k3s install scripts (in `bin/`) and join runbooks for **cerberus**, the home
[k3s](https://k3s.io) cluster. The control plane is three bare-metal servers
with embedded etcd behind the kube-vip VIP `https://192.168.1.210:6443`; the
workers are bare-metal hosts plus multipass VMs on a Phave Mac.

| Node              | Role                               | LAN IP        |
| ----------------- | ---------------------------------- | ------------- |
| `zelle`           | control-plane (etcd), light work   | 192.168.1.122 |
| `blackrock`       | control-plane (etcd), light work   | 192.168.1.184 |
| `crackbook`       | control-plane (etcd) only, tainted | 192.168.1.124 |
| `zendesk`         | worker: storage + primary general  | 192.168.1.119 |
| `iffy`            | worker: jig plan runs              | 192.168.1.111 |
| `gal`             | worker: jig dev suites             | 192.168.1.34  |
| `titan-worker-1`  | worker: Phave (multipass VM)       | 192.168.1.236 |
| `titan-worker-2`  | worker: Phave (multipass VM)       | 192.168.1.93  |

Every address is a router DHCP reservation, and chef pins each node's k3s
`node-ip` to it. `kubectl get nodes -o wide` is the source of truth; this
table is a snapshot (2026-12-08). The roles and the moves that led to them are
in the infrastructure repo's `plans/cerberus-node-roles/`.

**What lives where.** This repo owns each node's host prep, its k3s
config, and the k3s *install* (the scripts in `bin/` and the runbooks below);
the [infrastructure](https://github.com/tdg5/infrastructure) repo owns
everything deployed into the cluster (by Argo CD) and k3s upgrades (by the
system-upgrade-controller).

> **History:** the install scripts and these runbooks lived in the
> `tdg5/k8s-at-home` repo (archived 2026-12-08), where the cluster began as
> Vagrant/libvirt VMs on `gal` (a `server` at `.200` and `agent-1` at `.201`).
> The control plane moved to bare metal in cerberus feature 01 (2026-12-07),
> and the VMs went with gal's re-image (2026-12-08). The `Vagrantfile` and its
> VM-only scripts are in that repo's history.

## Scripts

- `bin/install-k3s-agent.sh`: installs k3s as an agent and joins it to
  the cluster ([Joining a bare-metal agent](#joining-a-bare-metal-agent),
  [Joining a multipass node](#joining-a-multipass-node-phave-macs)).
- `bin/install-k3s-server.sh`: installs a server. With `K3S_BARE_ARGS=1`
  it joins an existing control plane
  ([Joining an HA control plane](#joining-an-ha-control-plane)); without it,
  it bootstraps a new cluster's first server.
- `bin/customize-coredns.sh`: **server-only**; raises CoreDNS to 2
  replicas ([CoreDNS high availability](#coredns-high-availability)).
- `bin/install-k3s-*-test.sh`: offline tests of the two installers
  (they stub `get.k3s.io`); run them after changing either script.

None of them puts a token on a command line, which would land it in shell
history and the world-readable process list. Ubuntu 26.04's `sudo` is
sudo-rs, which ignores `-E` (seen on `beastie`, sudo-rs 0.2.13, 2026-10-28),
so a token read into the environment is passed with `--preserve-env=K3S_TOKEN`,
or read from a root-only file inside `sudo bash -c '…'`.

## Kubeconfig

Fetch the kubeconfig from a server and point it at the VIP:

```sh
mkdir -p .kube
ssh zelle sudo cat /etc/rancher/k3s/k3s.yaml \
  | sed 's/127.0.0.1/192.168.1.210/' > .kube/config
chmod 600 .kube/config
export KUBECONFIG=$PWD/.kube/config
```

`.kube/config` holds cluster credentials and is gitignored.

## Node configuration after bootstrap (chef-repo)

The install scripts' flags only carry a node until it is handed to chef. After
that, this repo's `k3s` cookbook owns each node's k3s config (the node's own
policy; the three servers share `k3s-bare-metal-server`): it writes every
flag to `/etc/rancher/k3s/config.yaml` and adds a systemd drop-in resetting the
unit's `ExecStart` to a bare `k3s server` / `k3s agent`, because k3s doesn't
de-duplicate a flag set in both places (a doubled `--node-ip` reads as two IPs
and the kubelet refuses to start). Change k3s flags there, not here, and keep
the flags baked into `bin/install-k3s-server.sh` in step with
`k3s-bare-metal-server` so a bootstrapped server starts the same way. The join
token and server URL stay in the installer-written, root-only
`k3s[-agent].service.env`. The k3s **version** is owned by neither: the
infrastructure repo's system-upgrade-controller upgrades the binary in place.

### Disabled bundled components (Traefik, ServiceLB, Gateway API CRDs)

The servers run with `--disable=traefik --disable=servicelb`, so k3s does
**not** deploy its bundled Traefik ingress or the embedded Klipper (ServiceLB)
load balancer. Envoy Gateway and MetalLB replace them, deployed by the
infrastructure repo ([Load balancing & ingress](#load-balancing--ingress-metallb-envoy-gateway));
leaving the bundled controllers on would have them fight the replacements over
ingress and `LoadBalancer` Services.

They also run with `--disable=gateway-api-crd`. From k3s 1.37 (and the 1.36.5
backport) k3s ships a HelmChart that force-takes-over the Gateway API CRDs as
the *standard* channel, plus a same-named `safe-upgrades` admission policy;
Envoy Gateway installs (and needs) the *experimental* channel. It has to be off
from a server's **first** start: disabling it afterwards makes k3s uninstall
the chart, which deletes the CRDs, and every Gateway and Route with them.

On a running server these come from chef's `config.yaml`. A first server
bootstrapped without chef gets them from the `args` array in
`bin/install-k3s-server.sh`, never from `K3S_EXTRA_ARGS`: `--disable` is a
`k3s server`-only flag, so `K3S_EXTRA_ARGS` stays for extras safe on any node.

### Upstream DNS for pods (`resolv-conf`)

The cookbook writes `/etc/rancher/k3s/resolv.conf` from the `k3s.nameservers`
attribute (default `1.1.1.1`, `9.9.9.9`, on every node) and passes it as
`--resolv-conf`. That file is the `/etc/resolv.conf` the kubelet gives
`dnsPolicy: Default` pods, CoreDNS among them, so it is where every
non-cluster lookup in the cluster ends up.

Left to itself, k3s would use systemd-resolved's upstream list: the router,
`192.168.1.1`, plus Comcast's IPv6 resolvers from the router advertisement.
Pods have no IPv6, so when the router's DNS times out, CoreDNS's only
fallbacks fail with `network is unreachable` and the lookup returns SERVFAIL.
On 2026-12-09 that broke jig runs' `api.linear.app` lookups. Both upstreams
are public IPv4 resolvers from different operators. The router is left out
because no in-cluster name depends on it: node names come from CoreDNS's
`NodeHosts`.

A pod's resolv.conf is fixed when the pod starts, so after the converge
restarts k3s, restart CoreDNS to pick up the new upstreams:
`kubectl -n kube-system rollout restart deploy coredns`. A server bootstrapped
by `bin/install-k3s-server.sh` runs without the flag until its first converge.

## Before a k3s upgrade

The infrastructure repo upgrades k3s ([system-upgrade-controller][suc]'s
runbook), but these settings here depend on the k3s release. Check each one
against the target before its version is merged there. The commands need only
the target's tag, and print what that release bundles:

```sh
T=v1.37.0+k3s1   # the target
K3S=https://raw.githubusercontent.com/k3s-io/k3s/$T
curl -fsSL "$K3S/go.mod" | grep -E '=> github.com/k3s-io/(containerd|etcd/server)/'
```

- **The `certificates.k8s.io/v1beta1` API**, turned on by `runtime-config` in
  `policyfiles/k3s-bare-metal-server.rb`. kube-apiserver refuses to start on an
  entry for a version it no longer knows.
  - *Affected if* the target no longer serves it: Kubernetes 1.40 or later, as
    of 1.37. `kubectl get clustertrustbundles.v1beta1.certificates.k8s.io` warns
    with the release.
  - *Then*, before the upgrade, move its client, Substrate, to `v1` in the
    infrastructure repo, drop the `kube-apiserver-arg` entry, and converge the
    servers one at a time.
- **The containers' AppArmor profile**,
  `cookbooks/kube-prep/files/default/cri-containerd.apparmor.d`: a copy of one
  containerd version's default plus a fix, which containerd uses instead of its
  own.
  - *Affected if* the target's containerd differs from the version in the file's
    header. Read that containerd's template, with `C` its version from above:

    ```sh
    C=v2.3.4-k3s1
    curl -fsSL "https://raw.githubusercontent.com/k3s-io/containerd/$C/contrib/apparmor/template.go" \
      | grep -F '//&unconfined'
    ```

  - *If that prints lines*, the fix is in. Once every node runs the target,
    replace the recipe's `cookbook_file` and its `execute` with a `file` that
    deletes `/etc/apparmor.d/cri-containerd.apparmor.d`. The loaded profile
    stays until the node reboots.
  - *If it prints nothing*, keep the file, and copy into it whatever else
    changed in the template since the header's version.
- **etcdctl's version**, `cookbooks/etcdctl/attributes/default.rb`.
  - *Affected if* the etcd version printed above has another minor version.
  - *Then* set the version and both checksums, from that etcd release's
    `SHA256SUMS`, and converge the servers after the upgrade.
- **gVisor's containerd drop-in**, `cookbooks/gvisor/recipes/default.rb`, on
  gal: written to `config-v3.toml.d`, for the plugin
  `io.containerd.cri.v1.runtime`.
  - *Affected if* k3s's containerd template names another directory or plugin,
    so that this no longer prints both:

    ```sh
    curl -fsSL "$K3S/pkg/agent/templates/templates.go" \
      | grep -E "config-v[0-9]+\.toml\.d|containerd\.runtimes\.runc\]"
    ```

  - *Then* change the recipe's path and table names, and converge gal once it
    runs the target. Until then, pods with the `gvisor` RuntimeClass don't start.
- **The disabled components**, the `disable` list in
  `policyfiles/k3s-bare-metal-server.rb`
  ([why](#disabled-bundled-components-traefik-servicelb-gateway-api-crds)). k3s
  deploys every component it bundles that isn't named there.
  - *Affected if* the target's
    [`manifests/`](https://github.com/k3s-io/k3s/tree/main/manifests) (pick its
    tag) has a component the running release's doesn't, and the cluster must not
    run it.
  - *Then* add it to that list, to `bin/install-k3s-server.sh`, and to the list
    `bin/check-policies.sh` expects, and converge the servers **before** the
    upgrade.
- **CoreDNS's two replicas**, set by `bin/customize-coredns.sh`.
  - *Affected if* `manifests/coredns.yaml` in the target sets `replicas`, which
    then wins.
  - *Then* run the script again after the upgrade
    ([CoreDNS high availability](#coredns-high-availability)).

[suc]: https://github.com/tdg5/infrastructure/tree/main/kubernetes/services/system-upgrade-controller

## Joining a bare-metal agent

As done for `gal` (cerberus feature 03, 2026-12-08). The node has a router
reservation, Ubuntu server, and a chef policy ending in `k3s::agent` with its
`node-ip` (and any labels and taint) in `k3s.config`.

0. **Let it mount NFS volumes.** Add the node's `node-ip` to `nfs_clients` in
   `policyfiles/zendesk.rb` and converge zendesk before the join. Pods using the
   `nfs` StorageClass can land on any node, and each mounts zendesk's export from
   the node it runs on. `bin/nfs-clients-test.sh` (run by CI) fails while a policy's
   `node-ip` is missing from the list.
1. **Bootstrap and converge.** On the node: `sudo bin/init-ubuntu.sh` (it
   sets up passwordless sudo and cinc and clones this repo over HTTPS to
   `~/src/tdg5/chef-repo`), then, in that clone, `bin/run.sh <node>`. That
   writes `config.yaml` and ufw; no k3s unit exists yet.
2. **The token**, from an admin machine (never from a Phave node):

   ```sh
   ssh zelle sudo k3s token create --ttl 1h
   ```

3. **The join.** On the node, in the chef-repo clone:

   ```sh
   read -rs K3S_TOKEN; export K3S_TOKEN
   sudo --preserve-env=K3S_TOKEN K3S_URL=https://192.168.1.210:6443 \
     INSTALL_K3S_VERSION=<k3s-server's spec.version> bin/install-k3s-agent.sh
   unset K3S_TOKEN
   ```

   No `NODE_IP`: `config.yaml` already sets `node-ip`, and the script would
   bake it into the unit's `ExecStart` a second time, where a doubled
   `node-ip` stops the kubelet from starting
   (`cookbooks/k3s/attributes/default.rb`). `<k3s-server's spec.version>` is
   the `k3s-server` Plan's `spec.version` in the infrastructure repo's
   system-upgrade-controller `plans.yaml`, so the node joins at the cluster's
   current version.
4. **Converge again**, which writes the `ExecStart` drop-in.
5. **Check** the node is Ready with its labels and taint, and run
   [the token check](#the-token-check). A jig-worker node also needs its
   `node-restriction.kubernetes.io/jig-worker=<role>` label set from the admin
   machine (a kubelet can't set it on itself).

### The token check

None of these print anything on success:

```sh
sudo stat -c '%a %U' /etc/systemd/system/k3s-agent.service.env    # -> 600 root
sudo grep -Eq '^K3S_TOKEN=.?K10[0-9a-f]+::[a-z0-9]{6}\.[a-z0-9]{16}' \
  /etc/systemd/system/k3s-agent.service.env                        # succeeds
sudo grep -q '::server:' /etc/systemd/system/k3s-agent.service.env  # fails
```

The token's ID shows up in `ssh zelle sudo k3s token list`.

## Joining a multipass node (Phave Macs)

One Phave Mac, titan, joins the cluster as two multipass VMs: `titan-worker-1`
at `192.168.1.236` and `titan-worker-2` at `192.168.1.93`. (A second Mac,
shadow, ran `shadow-worker-1` until it was retired on 2026-12-23.) Each address is a DHCP reservation on the
router for the VM's bridged MAC (`ip -o link show enp0s2` in the VM): chef
pins k3s's `node-ip` to it. titan's two kept the addresses DHCP gave them at
launch, reserved afterwards. Below, `<node>` stands for any of them. The
design is in the infrastructure repo's `plans/phave-jig-worker/` (spec,
feature 01, and feature 03 for `titan-worker-2`).

**No GitHub credential in the VM.** This repo is cloned over plain HTTPS,
which brings `bin/install-k3s-agent.sh` with it. The only secret the VM ever
holds is its own agent join token.

**VM memory.** multipass 1.16.4's QEMU driver could not launch a guest
over 62G on titan: 84G failed with `qemu-system-aarch64: Error:
HV_BAD_ARGUMENT`, since Hypervisor.framework's default guest address space
is 64 GiB. Size a VM at 62G or less, or find the ceiling with a throwaway
`multipass launch --memory <n>G --disk 20G` first.

**Policy routing.** The policies also apply the `policy-routing`
cookbook. multipass gives its NAT NIC (`enp0s1`) the main default route at a
lower metric than the bridged NIC's, so without it, replies to LAN clients
leave through multipass's NAT; the cookbook answers connections that arrive
on the bridged NIC back through it and the router.

**NFS access.** Add the VM's address to zendesk's `nfs_clients` first, as in
step 0 of [a bare-metal agent](#joining-a-bare-metal-agent).

**First converge.** In the VM:

```sh
git clone https://github.com/tdg5/chef-repo.git ~/src/tdg5/chef-repo
sudo ~/src/tdg5/chef-repo/bin/init-ubuntu.sh
cd ~/src/tdg5/chef-repo && bin/run.sh <node>
```

`init-ubuntu.sh` reuses that clone: it clones into the sudo user's
`~/src/tdg5/chef-repo` only when it's missing (`bin/init-ubuntu.sh`). The VMs
built before 2026-12-08 converge from `~/src/chef-repo` instead, where the
older runbook cloned it.

**The token**, the **join** (from the VM's chef-repo clone) and the
**token check** are as for [a bare-metal agent](#joining-a-bare-metal-agent),
with the token minted from a non-Phave admin machine. Every cluster-admin
command for the node (creating the token, labeling the node, deleting its
stale registration) runs from that admin machine, not from `<node>` itself.
The policy's `config.yaml` sets `node-ip` and `flannel-iface`, so again no
`NODE_IP`. Converge again after the join.

**The label, right after the join**, from the admin machine:

```sh
kubectl label node <node> node-restriction.kubernetes.io/jig-worker=phave
```

Then confirm the `k3s-jig-worker` Job for the node completes.

**Upgrades** are automatic, through `k3s-jig-worker`.

**A new Phave node** also needs its name added to the two expressions in the
infrastructure repo's
`kubernetes/services/kube-prometheus-stack/dev-onprem-home-cerberus/prometheusrule-jig-workers.yaml`,
or a sleep on it pages more than KubeNodeNotReady.

**A rebuild:**

- wait until no actor on the node has a snapshot still uploading;
- delete the stale registration, or the rebuilt node's fresh node password is
  rejected and `k3s-agent` loops:
  `kubectl delete node <node>` and
  `kubectl -n kube-system delete secret <node>.node-password.k3s`;
- rejoin, and relabel;
- if the token was made with `--ttl 0`, record its ID and run
  `k3s token delete <id>` at a rebuild or removal.

**Sleep, reboot and undock** (shadow, 2026-11-04):

- **Sleep:** the VM comes back with its LAN address on its own after the Mac
  wakes.
- **Reboot:** not tested.
- **Undock:** does **not** recover. After the Ethernet adapter was unplugged
  for 2 minutes and plugged back in, the VM's bridged NIC never came back;
  recovery was killing the VM and restarting multipass. Keep the adapter
  plugged in, and in the same port: macOS can give a USB adapter a new name
  (`en7` on shadow) in another port, and multipass bridges by that name.

titan (2026-11-06): none of the three was tested, by the operator's call.
Its adapter is the same kind of USB adapter, also `en7`, so expect the
undock finding to hold there too.

## Joining an HA control plane

First add the server to `nfs_clients`, as in step 0 of
[a bare-metal agent](#joining-a-bare-metal-agent).

Adding a server to an existing control plane (instead of bootstrapping the
first one) is a different call on `bin/install-k3s-server.sh`: set `K3S_URL` to the
kube-vip VIP `https://192.168.1.210:6443`, pin `INSTALL_K3S_VERSION` to the
cluster's current version, and pass `K3S_BARE_ARGS=1` so the installer bakes
in nothing beyond `server`: no `--disable`, `--write-kubeconfig-mode`, or
`--node-ip`. Those flags come from chef's `config.yaml` once the node is
handed to chef (see
[Node configuration after bootstrap](#node-configuration-after-bootstrap-chef-repo));
baking them in twice is what doubles a flag like `--node-ip` and stops the
kubelet from starting. Bare mode requires `INSTALL_K3S_SKIP_START=true` and
also sets `INSTALL_K3S_SKIP_ENABLE=true`, so the installer leaves `k3s.service`
neither started nor enabled: a bare server must never run before chef has
written `config.yaml` (started without `gateway-api-crd` disabled, it replaces
the experimental Gateway API CRDs, and disabling it later deletes every
Gateway and Route). Converge chef first, run the installer, converge again
(the k3s cookbook then writes the unit's drop-ins and enables it), and start
`k3s` by hand. The script refuses `NODE_IP` and `K3S_EXTRA_ARGS` in bare
mode. The token is the cluster's **server** token, from
`/var/lib/rancher/k3s/server/token` on an existing server, read into a
root-only file on the joining host:

```sh
sudo bash -c 'K3S_TOKEN=$(cat <root-only file>) K3S_URL=https://192.168.1.210:6443 \
  INSTALL_K3S_VERSION=v1.37.0+k3s1 INSTALL_K3S_SKIP_START=true K3S_BARE_ARGS=1 \
  bin/install-k3s-server.sh'
```

Converting an existing agent: stop and disable `k3s-agent` first, and move
`/usr/local/bin/k3s-agent-uninstall.sh` and, after the install,
`/usr/local/bin/k3s-uninstall.sh` somewhere root-only. Both uninstallers
`rm -rf /var/lib/rancher/k3s`, which holds the node's local-path volumes and,
on a server, its etcd data.

## Encrypting Secrets in etcd

The servers run with `secrets-encryption` and the `secretbox` provider, so k3s
encrypts every Secret before it reaches etcd. Other objects, ConfigMaps
included, stay plaintext. The key is in
`/var/lib/rancher/k3s/server/cred/encryption-config.json` on each server and,
locked with the **server token**, in etcd and every snapshot. A snapshot can't
be restored without that token, so keep a copy of
`/var/lib/rancher/k3s/server/token` off the servers.

A new server that joins gets the key from the cluster; nothing extra to do.

### Turning it on for a running cluster

Rehearsed on 2026-12-22 on a throwaway three-server cluster at v1.37.0+k3s1.
Order matters:

- **`enable` comes before any converge.** A server that restarts with the flag
  on a cluster where `enable` never ran makes up its own key, and the servers
  can't read each other's Secrets.
- **After `rotate-keys`, restart the other two servers at once.** Until they
  restart they can't read Secrets (`StorageError: corrupt object`), and a
  Secret written through them is stored in plaintext and stays that way.
- **`Encryption Status: Enabled` doesn't mean every Secret is encrypted.** Only
  `check_encrypted` below shows that.

Steps marked **zelle** run there; it is the server that drives the change.
crackbook is restarted first because it held the kube-vip VIP when this was
written (`kubectl -n kube-system get lease plndr-cp-lock`); put the current
holder first.

0. **Prepare.** Save the server token off the servers. Work outside kured's
   window (weekdays 05:00-06:45 New York) and check that no node holds its lock:
   the `kured/kured` DaemonSet has no `weave.works/kured-node-lock` annotation.
   Merge no k3s upgrade until the end. Open a root shell on all three servers. In the one
   on **zelle**:

   ```sh
   D=/var/lib/rancher/k3s/server
   ec() { etcdctl --endpoints=https://127.0.0.1:2379 --cacert=$D/tls/etcd/server-ca.crt \
     --cert=$D/tls/etcd/client.crt --key=$D/tls/etcd/client.key "$@"; }
   # Lists each Secret not stored encrypted. Prints names, never values.
   check_encrypted() {
     ec get /registry/secrets/ --prefix --keys-only | grep . | {
       ok=0; bad=0
       while read -r key; do
         if ec get "$key" --print-value-only | head -c 21 | grep -aq '^k8s:enc:secretbox:v1:'
         then ok=$((ok+1)); else bad=$((bad+1)); echo "PLAINTEXT $key"; fi
       done
       echo "encrypted: $ok, plaintext: $bad"
     }
   }
   ec endpoint health --cluster      # three healthy members
   check_encrypted                   # every Secret listed as PLAINTEXT
   k3s etcd-snapshot save --name pre-encryption
   ```

1. **zelle:** `k3s secrets-encrypt enable`. `k3s secrets-encrypt status` fails
   until the first restart; that is expected.
2. **Converge zelle, then blackrock, then crackbook** (see the header of
   `policyfiles/k3s-bare-metal-server.rb`). Each converge restarts
   k3s. After each one, wait for three healthy members and for
   `k3s secrets-encrypt status` to say `Disabled`, stage `start`, `All hashes
   match`. This is a safe place to stop: nothing is encrypted yet.
3. **zelle:** `k3s secrets-encrypt rotate-keys`. It took 37s in the rehearsal
   and must print `keys rotated, reencryption finished`. If it fails, go to
   [If rotate-keys is interrupted](#if-rotate-keys-is-interrupted).
4. **At once:** `systemctl restart k3s` on crackbook, then blackrock, then
   zelle, each as soon as the one before returns. Then wait for
   `k3s secrets-encrypt status` on zelle to say `Enabled`, stage
   `reencrypt_finished`, `All hashes match`.
5. **zelle:** rewrite every Secret, which encrypts any written in plaintext
   during step 4, and check:

   ```sh
   k3s kubectl get secrets -A -o json | k3s kubectl replace -f - | grep -vc ' replaced$'   # 0
   check_encrypted                                                                         # plaintext: 0
   ```

   A `Conflict` error means something else updated that Secret meanwhile; run
   the first command again.
6. **Remove the old plaintext from etcd's file.** Until this is done every
   snapshot still contains it. On **zelle**:

   ```sh
   ec compact --physical "$(ec endpoint status -w json | grep -o '"revision":[0-9]*' | head -1 | cut -d: -f2)"
   ```

   Then `ec defrag` on each server in turn (define `D` and `ec` there too),
   checking `ec endpoint health --cluster` in between.
7. **Take a new snapshot** (`k3s etcd-snapshot save --name post-encryption`).
8. **Delete the plaintext snapshots** once the new one is safe: everything older
   in `/var/lib/rancher/k3s/server/db/snapshots` on all three servers, and the
   copies in `/root/k3s-recovery/` on zelle. Named ones (`pre-*`, `post-*`)
   never expire by themselves.

### Backing out

Both ways were rehearsed on 2026-12-24 on the same kind of cluster, from the
state after step 5. Leave the `secrets-encryption` flags in place for both.

**Turn encryption off again (try this first).** Nothing is lost, and it doesn't
need a snapshot. On **zelle** run `k3s secrets-encrypt disable`, then
`systemctl restart k3s` on each server in turn. Then rewrite every Secret with
the first command of step 5, which stores them in plaintext. Status says
`Disabled`. To try again later: `enable`, restart all three, and go on from
step 3.

**Restore the `pre-encryption` snapshot,** only if Secrets can't be read. Every
change to the cluster since the snapshot is lost.

1. `systemctl stop k3s` on all three servers.
2. **zelle:** `k3s server --cluster-reset --etcd-s3=false
   --cluster-reset-restore-path=$D/db/snapshots/<pre-encryption snapshot>`, then
   `systemctl start k3s`. Without `--etcd-s3=false` it exits with an error, since
   `config.yaml` turns S3 on (tested 2026-12-31 in throwaway containers).
3. On each other server, one at a time: move `/var/lib/rancher/k3s/server/db`
   aside and start k3s. `k3s secrets-encrypt status` can fail on zelle until both
   are back.

The old Secrets are plaintext again, but encryption is still on, so new ones are
encrypted. Go on from step 5, or turn it off as above.

### If rotate-keys is interrupted

If the server running it dies partway, start k3s there again and restart the
other two. No Secret was lost in the rehearsal: every server had the new key,
and already-encrypted and still-plaintext Secrets were both readable. Status
says `Enabled` although most Secrets are still plaintext. Continue from step 5.

Later rotations are then refused with `invalid hash`, because k3s kept the hash
of the old config. Deleting `encryption-state.json` doesn't help; k3s restores it
from etcd. On **zelle**, once status says `Enabled`:

```sh
printf 'start-%s' "$(sha256sum $D/cred/encryption-config.json | cut -d' ' -f1)" > $D/cred/encryption-state.json
k3s secrets-encrypt disable && k3s secrets-encrypt enable
```

Restart the other two servers, then zelle. `rotate-keys` works again; `disable`
briefly stores Secrets in plaintext, so finish with steps 3 to 7.

## etcd snapshots in S3

Each server takes a snapshot at 00:00 and 12:00 UTC, keeps its newest five
locally, and uploads each one to `dev-onprem-home-cerberus-etcd-snapshots`. The
bucket and its IAM user come from the infrastructure repo's
`k3s-etcd-snapshots` Terraform root; its module README has the setup and the
restore commands. k3s reads the bucket name and key from the
`k3s-etcd-snapshot-s3-config` Secret in `kube-system`.

- **S3 retention counts all three servers together**, unlike local retention.
  `etcd-s3-retention` in the Secret is 84: three servers, twice a day, 14 days.
- **If S3 is unreachable or the Secret is missing,** k3s still starts and
  scheduled snapshots are still saved locally. A manual `k3s etcd-snapshot save`
  fails without saving anything; add `--etcd-s3=false` to save locally.
- Snapshots saved under another `--name` are uploaded too, and never expire by
  themselves in either place.

## CoreDNS high availability

k3s ships CoreDNS as a **single-replica** Deployment, so whenever that one pod is
rescheduled (a node reboot/drain, a k3s restart) the **entire cluster loses DNS**
for the gap: any pod resolving a name in that window fails.
`bin/customize-coredns.sh`, run once on a server after bootstrapping a
cluster, raises CoreDNS to **2 replicas** (`COREDNS_REPLICAS`, default `2`; set
`1` to keep k3s's default). CoreDNS already carries a per-hostname
`topologySpreadConstraint`, so the second replica lands on a **different node**
automatically, with no anti-affinity to add.

The script is a plain `kubectl scale`; k3s stays in charge of everything else.
CoreDNS is a k3s *manifest* addon (not a HelmChart), and k3s re-applies its
bundled `coredns.yaml` on every start and whenever the file changes (e.g. after
an upgrade). That re-apply is a 3-way merge against the last-applied copy, so it
only touches fields the manifest sets, and the bundled manifest has never set
`replicas` (checked k3s v1.33–v1.37; verified live by forcing a re-apply). So the
scaled count survives restarts and upgrades, while k3s keeps the image,
Corefile, RBAC and Service current and its supervisor keeps maintaining the
`NodeHosts` key in the `coredns` ConfigMap.

Caveats: the count lives on the live Deployment, so a recreated Deployment comes
back at 1 until the script runs again; and if a future k3s bundle ever sets
`replicas` itself, that value wins on the next apply. Glance at
`kubectl -n kube-system get deploy coredns` after k3s upgrades.

> **History:** until 2026-09-21 the script instead generated a `coredns-ha.yaml`
> copy of the bundle (replicas bumped) and dropped `coredns.yaml.skip` so k3s
> stopped applying its own copy. That froze CoreDNS at the image it was generated
> from (k3s upgrades don't re-run the script), and the copy's takeover of the
> `kube-dns` Service failed on every apply cycle: creating a Service whose pinned
> clusterIP is already allocated fails as `Invalid`, not `AlreadyExists`, and only
> `AlreadyExists` makes k3s's apply adopt an existing object. The live cluster was
> migrated off it by rolling the copy to the current image at 2 replicas,
> deleting `coredns-ha.yaml` and then `coredns.yaml.skip` (k3s's `coredns` addon
> re-adopted the objects, dropping to 1 replica), scaling back to 2, and deleting
> the orphaned `coredns-ha` Addon.

## Load balancing & ingress (MetalLB, Envoy Gateway)

The nodes sit on the LAN at layer 2, so MetalLB in L2 mode gives
`Service type=LoadBalancer` a real LAN IP that any computer can reach, answering
ARP for it directly with no router static route.

**MetalLB, Envoy Gateway, and cert-manager are not installed from this repo.**
They are deployed and owned by the **infrastructure** repo via GitOps (Argo CD),
which also reserves the L2 pool (`192.168.1.240-192.168.1.250`, outside the
DHCP pool and clear of the node reservations). This repo owns only the k3s
side that stack assumes: k3s's bundled Traefik and ServiceLB are disabled (see
[Disabled bundled components](#disabled-bundled-components-traefik-servicelb-gateway-api-crds))
so Envoy Gateway and MetalLB can take their place without fighting them.
