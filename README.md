# Azure Resource Group Cost Analyzer

A [Claude Code](https://claude.com/claude-code) **skill** that performs a deep, read-only
FinOps analysis of an Azure resource group and produces a single, complete cost report —
following the Microsoft Well-Architected Framework (Cost Optimization pillar) and FinOps
Foundation practices.

It is designed to be a **single source of truth** for a resource group: it accounts for
every resource, tells the complete cost story, and never recommends a destructive change it
hasn't independently proven safe.

> **License:** Apache-2.0 · **Status:** read-only analysis tool · **Runtime:** Claude Code + Azure CLI

---

## What it does

Given a resource group name, the skill runs an 8-phase workflow and writes a Markdown report
to `~/azure-cost-analysis/<rg>-cost-analysis.md` containing:

- A complete, **itemized inventory** of every resource with its monthly cost and a single
  **disposition** verdict — `KEEP` / `OPTIMIZE` / `DELETE` / `ARCHIVE` / `MIGRATE` /
  `CONSOLIDATE` / `INVESTIGATE`.
- **Cost** from live data first: actual billed cost (Azure Cost Management) and live unit
  rates (Azure Retail Prices API), with a measured **variable/usage** breakdown.
- **Optimization opportunities** with the exact `az` command, projected savings, and a risk level.
- **Governance** (tag compliance, resource locks), **Azure Advisor** recommendations, a
  **retirements/migration watchlist**, and commitment-discount analysis (Reserved Instances,
  Savings Plans, Azure Hybrid Benefit).

### Three things that make it trustworthy

1. **Guaranteed coverage.** An *enumerate → coverage-matrix → reconcile* engine
   (`scripts/reconcile.sh`) proves every discovered ARM type was analyzed — the report can only
   attest `N of N resource types analyzed, 0 gaps` when that is actually true. Unmatched types
   fall through to a generic fallback so nothing is silently dropped.
2. **Proof-gated actions.** A verification gate (`scripts/verify-findings.sh`) independently
   re-proves every destructive recommendation against live Azure and **auto-demotes anything it
   cannot prove safe to `INVESTIGATE`.** The report's delete list contains only verified-safe
   items, so following it cannot lead you into a deletion the tool hasn't evidenced.
3. **Complete SSOT.** A report gate (`scripts/ssot-gate.sh`) fails the run unless every resource
   is itemized and all mandatory sections (governance, Advisor, fixed + variable cost,
   verification, attestations) are present.

### Cost on credit/sponsorship subscriptions

On Azure Sponsorship/credit/free-trial/MSDN subscriptions, Cost Management often reports `$0`
because credits cover the spend. `$0 billed ≠ free`. The skill detects this and switches to a
**list-price model** (`usage × current Retail Prices API rate`, with a web-search fallback for
SKUs the API doesn't list), so every resource always has a meaningful cost and a stated basis.

---

## Requirements

- [Claude Code](https://claude.com/claude-code)
- [Azure CLI](https://aka.ms/installazurecli), authenticated (`az login`)
- `jq`, `curl`, and the Azure CLI `resource-graph` extension (auto-installed by the preflight)
- **Azure RBAC (least privilege):** `Reader` on the resource group; `Cost Management Reader`
  for actual cost; optionally `Billing Reader` (billing scope) for reservation/savings-plan
  recommendations. Missing optional roles degrade gracefully to estimate-only mode.

## Install

Clone into your Claude Code skills directory (or your project's `.claude/skills/`):

```bash
git clone https://github.com/Attri-Inc/azure-cost-analyzer.git ~/.claude/skills/azure-cost-analyzer
```

The analyst subagent ships with the skill at `.claude/agents/azure-infra-engineer.md`.

## Usage

In Claude Code, invoke the skill with a resource group name (and optional region):

```
analyze the costs of my <resource-group> resource group
```

Or run the gates directly:

```bash
bash scripts/az-preflight-check.sh <resource-group>   # Phase 1: validate env + seed inventory
bash scripts/reconcile.sh        <resource-group>     # Phase 5: completeness gate
bash scripts/verify-findings.sh  <resource-group>     # Phase 6: verification gate
bash scripts/ssot-gate.sh        <resource-group>     # Phase 7: report SSOT gate
```

The report is written to `~/azure-cost-analysis/<resource-group>-cost-analysis.md`.

---

## Safety & honest limitations

- **Read-only.** The skill and its scripts only `list`/`show`/`query` resources, metrics,
  Cost Management, and the Retail Prices API. They never create, update, or delete anything.
  Remediation commands are emitted as text marked `[UNVERIFIED]` for a human to review.
- **Not a guarantee of completeness against the outside world.** The verification gate
  eliminates every dependency discoverable via the Azure control plane (DNS records, resource
  associations, locks, app config, geo-replication). It cannot see hardcoded references in
  application code, other subscriptions, or out-of-band systems — so connectivity deletes (e.g.
  private endpoints) are capped at "needs confirmation," never auto-marked safe. Always review
  `references/safety-checklist.md` before acting.
- **Costs are estimates.** Figures are list-price/modelled where billed data is unavailable
  (e.g. credit subscriptions) and are point-in-time. Verify against the live Azure Retail
  Prices API and Cost Management before making financial decisions.

## Repository layout

```
SKILL.md                          Skill entry point + 8-phase workflow
.claude/agents/                   azure-infra-engineer analyst subagent (ships with the skill)
scripts/                          Read-only gates: preflight, reconcile, verify-findings, ssot-gate
references/                       On-demand knowledge: coverage matrix, CLI/KQL, pricing, FinOps,
                                  networking, AI/ML, commitment discounts, report template, safety
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). In short: run `shellcheck scripts/*.sh`, keep
`references/matrix-keys.txt` in sync with the coverage matrix, and make sure the gates pass.

## Security

To report a vulnerability, see [SECURITY.md](SECURITY.md). Please do not open a public issue
for security reports.

## License

Apache License 2.0 — see [LICENSE](LICENSE) and [NOTICE](NOTICE).

> Not affiliated with or endorsed by Microsoft. "Azure" and "Microsoft" are trademarks of
> Microsoft Corporation.
