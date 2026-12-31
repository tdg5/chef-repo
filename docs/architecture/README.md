# Architecture

Architecture documents for tdg5/chef-repo, drawn from the code and dated. When a document here and the code disagree, the code is right and the disagreement is a finding for the next review.

| File | What it shows |
|---|---|
| [system-context.md](system-context.md) | This repository, the machines it configures, and the systems it depends on or serves |
| [component-map.md](component-map.md) | Policies, cookbooks and scripts by layer, and the dependency rules between them |
| [lifecycles.md](lifecycles.md) | A change from pull request to every machine, and a node from bare OS to Ready |
| [key-flows.md](key-flows.md) | Three flows step by step: a converge, a k3s config change, a node joining |
| [ownership.md](ownership.md) | Each store of truth: who owns it, who else writes it, what is copied from it |

All were drawn on 2026-12-31 from commit `e54846f`. Phave machines appear only where they share code with the rest.

## Where decisions are recorded

There is no ADR directory. Look, in this order:

1. **Comments at the top of the policy, recipe or attributes file** they apply to, such as `policyfiles/k3s-bare-metal-server.rb` and `cookbooks/ufw/attributes/default.rb`.
2. **[docs/k3s-cluster.md](../k3s-cluster.md) and [docs/ups.md](../ups.md)**: what this repository owns, the runbooks, and the UPS choices.
3. **The infrastructure repository's `plans/cerberus-node-roles/`**: node roles, the control plane, joins, and the alternatives rejected.
4. **Merged pull request descriptions**, for the reasons behind a single change.

Each review lists the decisions it checked under "Decisions and the code".

## Reviews

| Date | Commit | File |
|---|---|---|
| 2026-12-31 | `e54846f` | [reviews/2026-12-31.md](reviews/2026-12-31.md) (first review) |

A review is never overwritten.
