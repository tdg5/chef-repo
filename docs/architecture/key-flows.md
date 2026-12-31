# Key flows

Drawn 2026-12-31 from commit `e54846f`.

## 1. A converge

```mermaid
sequenceDiagram
  participant Op as Operator
  participant Run as bin/run.sh
  participant Upd as bin/update-policies.sh
  participant Cinc as cinc export
  participant Client as cinc-client
  Op->>Run: bin/run.sh NODE, optionally --why-run
  Run->>Run: check that policyfiles/NODE.rb exists (29-33)
  Run->>Upd: --if-stale NODE (41)
  Upd->>Upd: rebuild the lock and those it includes, if missing or stale (31-58, 141-152)
  Upd-->>Run: a failure stops the run (42-43)
  Run->>Run: remove the old export and cached cookbooks (49-62)
  Run->>Cinc: export the policy to .cache/NODE (64)
  Run->>Client: sudo cinc-client -z (67)
  Client-->>Op: result on the terminal only
  Run->>Run: remove the export (69)
```

The number in brackets is the line in the script doing the step.

## 2. A k3s config change reaches the servers

```mermaid
sequenceDiagram
  participant Op as Operator
  participant Pol as policyfiles/k3s-bare-metal-server.rb
  participant S1 as First server
  participant K as k3s_node resource
  participant S2 as Next server
  Op->>Pol: edit k3s.config, merge
  Op->>S1: git pull, bin/run.sh
  S1->>K: write config.yaml (node.rb:62-68)
  K->>S1: delayed restart of k3s
  Op->>S1: wait for Ready and three started etcd members
  Note over Op,S1: this wait is a comment (k3s-bare-metal-server.rb:17-19), not a check
  Op->>S2: git pull, bin/run.sh
```

## 3. A bare-metal agent joins

```mermaid
sequenceDiagram
  participant Op as Operator
  participant Node as New node
  participant Srv as k3s server
  Op->>Node: bin/init-ubuntu.sh installs packages, clones, installs Cinc
  Op->>Node: bin/run.sh writes host prep, ufw and config.yaml
  Note over Node: steps needing a k3s unit are skipped (node.rb:80,100,116,127)
  Op->>Srv: create a short-lived join token
  Op->>Node: bin/install-k3s-agent.sh with URL, token and version
  Node->>Srv: register, with labels and taints from config.yaml
  Op->>Node: bin/run.sh again adds the drop-ins
  Op->>Srv: kubectl adds the node-restriction labels
```

The full steps are in [docs/k3s-cluster.md](../k3s-cluster.md), "Joining a bare-metal agent". A server joins differently: see "Joining an HA control plane" there.
