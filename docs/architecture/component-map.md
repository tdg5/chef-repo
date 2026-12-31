# Component map

Drawn 2026-12-31 from commit `e54846f`: 26 policies, 45 cookbooks, 19 scripts (7 of them self-tests).

```mermaid
flowchart TB
  subgraph scripts[bin: how a policy reaches a machine]
    run[run.sh]
    upd[update-policies.sh]
    chk[check-policies.sh]
    inst[install-cinc.sh, install-k3s-server.sh, install-k3s-agent.sh]
  end
  subgraph node[Node policies: one per machine]
    srv[zelle, blackrock, crackbook]
    agt[zendesk, iffy, gal, java, boba, bigmac]
    ws[beastie, atlas, titan, beast and others]
  end
  subgraph shared[Shared policies]
    kbms[k3s-bare-metal-server]
    base[ubuntu-base, macos-base, multipass-vm, kubernetes-client, golang, dotnet]
  end
  subgraph cook[Cookbooks]
    host[Host prep: ufw, kube-prep, swap, smartd, cluster-storage, nfs-server, ups, config sshd and chrony]
    kube[Cluster: k3s, etcdctl, gvisor]
    shell[Shell: bash_config, vim_plugins, vim_wrapper, liquidprompt, config git, vim and tmux]
    spec[node-specific: one recipe per machine, plus power-on-after-outage and usb-lan]
    tools[Tools: helm, kustomize, sops, argocd and others]
  end
  run --> upd
  run --> node
  chk --> upd
  chk --> srv
  srv -->|include_policy| kbms
  ws -->|include_policy| base
  kbms --> kube
  kbms --> host
  srv --> cook
  agt --> cook
  base --> shell
  base --> tools
```

The six agent policies include no shared policy. Each lists its cookbooks and run list in full.

| Rule | Where it is stated | Holds? |
|---|---|---|
| A policy depends on cookbooks, never the reverse | Policyfile structure | Yes |
| Settings common to the k3s servers live only in the shared policy | `policyfiles/k3s-bare-metal-server.rb:23-27` | Yes, checked by `bin/check-policies.sh` |
| ufw rules every node needs live in the cookbook, extras in the policy | `cookbooks/ufw/attributes/default.rb:19-25` | No: three policies repeat the defaults (F12 in the 2026-12-31 review) |
| ufw rules are applied before k3s starts | `bin/check-policies.sh` | Yes on the servers, where it is checked. The agents' run lists have the same order, unchecked |
| Flags for k3s come only from `config.yaml` | `cookbooks/k3s/resources/node.rb` | Yes after the first converge |
| What several machines need is a shared recipe, not a copy | `node-specific::power-on-after-outage` and `node-specific::usb-lan` | No (F6, F7) |

## Largest cookbooks

| Cookbook | Lines | Policies that declare it |
|---|---|---|
| `node-specific` | 983 | 9 |
| `config` | 699 | 13 |
| `bash_config` (without vendored completion) | 412 | 11 |
| `vim_plugins` | 367 | 11 |
| `cluster-storage` | 350 | 5 |
| `ups` | 274 | 6 |
