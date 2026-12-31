# Lifecycles

Drawn 2026-12-31 from commit `e54846f`. "F" numbers refer to the [2026-12-31 review](reviews/2026-12-31.md).

## A change, from pull request to every machine

```mermaid
stateDiagram-v2
  [*] --> Open: pull request
  Open --> Checked: cookstyle, check-policies, self-tests
  Checked --> Merged: operator merges
  Merged --> Pulled: operator runs git pull on each machine
  Pulled --> LockCurrent: run.sh rebuilds a stale lock
  Pulled --> Stopped: the rebuild failed
  LockCurrent --> Exported: cinc export
  Exported --> Previewed: --why-run changes nothing
  Previewed --> Exported: run again for real
  Exported --> Converging: sudo cinc-client -z
  Converging --> Applied: every resource succeeded
  Converging --> Failed: a resource raised
  Converging --> HalfApplied: the process was killed
  Failed --> Exported: operator runs it again
  HalfApplied --> Exported: operator runs it again
  Applied --> [*]
```

| Step | What makes it happen | What is missing |
|---|---|---|
| Open to Checked | `.github/workflows/cookstyle.yml`, `policies.yml` | Only the three server policies are built (F5) |
| Merged to Pulled | An operator, on each machine | No list of which machines a change concerns |
| Pulled to LockCurrent | `bin/run.sh:41`, `bin/update-policies.sh --if-stale` | |
| Pulled to Stopped | `bin/run.sh:42-43`: it won't apply an old policy | |
| Exported to Converging | `bin/run.sh:64-67` | On a server, no check of the other servers (F1) |
| Converging to Applied | cinc-client | Nothing records the commit, the mode or the result (F2) |
| HalfApplied, run again | The files are already right, so nothing is notified | The k3s restart is lost (F13) |

Some changes wait after Applied:

| Change | Takes effect |
|---|---|
| k3s `config.yaml` or `resolv.conf` | At the end of the converge, by restarting k3s (`cookbooks/k3s/resources/node.rb:52,67`) |
| The mount guard and `ExecStart` drop-ins | The next time k3s starts |
| Kernel command line, module blacklists | The next boot |
| Labels and taints | Only when a node registers. On a live node, also by `kubectl` |
| A ufw rule removed from the repository | When someone deletes it by hand |

## A bare-metal node, from bare OS to Ready

```mermaid
stateDiagram-v2
  [*] --> BareOS
  BareOS --> Bootstrapped: bin/init-ubuntu.sh
  Bootstrapped --> Prepared: first bin/run.sh writes host prep and k3s config
  Prepared --> AgentJoined: bin/install-k3s-agent.sh
  Prepared --> ServerInstalled: bin/install-k3s-server.sh with K3S_BARE_ARGS=1
  AgentJoined --> Managed: second bin/run.sh adds the drop-ins
  ServerInstalled --> Managed: second bin/run.sh adds the drop-ins
  Managed --> Ready: k3s runs, started by hand on a server
  Ready --> Ready: kured reboots, upgrade controller replaces k3s
  Ready --> [*]: removed by hand
```

The operator does each step from [docs/k3s-cluster.md](../k3s-cluster.md). Labels under `node-restriction.kubernetes.io` are added by hand after the node is Ready. Reboots and k3s upgrades belong to the infrastructure repository.
