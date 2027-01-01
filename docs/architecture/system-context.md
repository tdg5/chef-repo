# System context

Drawn 2026-12-31 from commit `e54846f`.

There is no Chef server. Each machine keeps its own checkout, builds its own policy lock, and converges itself when an operator tells it to.

```mermaid
flowchart LR
  op[Operator]
  subgraph gh[GitHub]
    repo[tdg5/chef-repo main]
    ci[Actions: cookstyle.yml, policies.yml]
    infra[tdg5/infrastructure]
  end
  subgraph hosts[Machines]
    servers[k3s servers: zelle, blackrock, crackbook]
    agents[k3s agents: zendesk, iffy, gal, java, boba, bigmac]
    others[Workstations and VMs]
  end
  subgraph ext[Downloads during a converge]
    super[Chef Supermarket]
    omni[omnitruck.cinc.sh]
    k3sio[get.k3s.io]
    rel[apt repositories, GitHub repositories and releases]
  end
  cluster[cerberus cluster services]

  op -->|pull request, merge| repo
  repo --> ci
  op -->|ssh: git pull, bin/run.sh| servers
  op -->|ssh: git pull, bin/run.sh| agents
  op -->|bin/run.sh| others
  servers -->|git pull| repo
  agents -->|git pull| repo
  servers -->|resolve a stale lock| super
  agents -->|resolve a stale lock| super
  servers -->|first install only| omni
  servers -->|first install only| k3sio
  servers --> rel
  agents --> rel
  infra -->|Argo CD deploys, upgrade controller replaces the k3s binary| cluster
  cluster -->|runs on| servers
  cluster -->|runs on| agents
```

| Neighbour | What passes between them | Where |
|---|---|---|
| Operator | Runs every pull, converge, join and live label change | `bin/run.sh`, `docs/k3s-cluster.md` |
| tdg5/infrastructure | Owns everything in the cluster and the k3s version. Relies on this repository for node labels, taints, mount paths, the NFS export, open ports and the `runsc` runtime | `docs/k3s-cluster.md` "What lives where", `cookbooks/k3s/resources/node.rb` |
| Chef Supermarket | Asked whenever a lock is rebuilt, even though most cookbooks are local | `bin/run.sh:35-44` |
| omnitruck.cinc.sh | Cinc Workstation and Client, on first install or upgrade | `bin/install-cinc.sh` |
| get.k3s.io | k3s, on first install | `bin/install-k3s-server.sh`, `bin/install-k3s-agent.sh` |
| GitHub | Pull requests and CI, plus git repositories that recipes check out | `.github/workflows/`, `cookbooks/liquidprompt`, `cookbooks/vim_plugins` |
| The router | Gives each node its reserved address, which its policy repeats as `node-ip` | `docs/k3s-cluster.md` |
| The UPS | Read by java over USB and shared with five nodes, which only log for now | `docs/ups.md`, `cookbooks/ups` |
