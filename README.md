# Chef Repo

Chef repo for setting up my various things.

`bin/run.sh <node>` converges the machine it runs on, and `bin/run.sh <node>
--why-run` only shows what would change. What a machine last ran, and from which
commit, is in `/var/lib/chef-repo/`: `last-converge`, `last-success` and
`last-why-run`. On a k3s server, `bin/run.sh` converges only while every etcd
member is healthy, unless given `--skip-etcd-check`.

The cerberus k3s cluster's install scripts and join runbooks:
[docs/k3s-cluster.md](docs/k3s-cluster.md).

The UPS the cluster runs on, and how the nodes follow it: [docs/ups.md](docs/ups.md).

`bin/check-policies.sh` checks the policies of the bare-metal k3s nodes,
`bin/lint.sh` the Ruby style, and `bin/*-test.sh` the scripts and some of the
recipes. CI runs them all.
