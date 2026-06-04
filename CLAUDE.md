# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

<!-- AUTO-MANAGED: project-description -->
## Overview

**azure-cost-analyzer** is a Claude Code Skill (not an application or library). The deliverable is the skill definition itself: a structured workflow that Claude follows to analyze an Azure resource group's costs, detect orphaned/underutilized resources, model rate-optimization (Reserved Instances / Savings Plans / Hybrid Benefit / Spot), and produce a professional FinOps report. It is designed to be a **single source of truth** — a guaranteed-completeness engine ensures no resource type is ever silently skipped.

- **Entry point:** `SKILL.md` (YAML frontmatter + a 7-phase analysis workflow).
- **Invocation:** triggered when a user asks to analyze Azure resource-group spending. Takes a resource group name (`$0`, required) and an optional region (`$1`).
- **Analysis fan-out:** 5 `azure-infra-engineer` agents — 4 domain specialists in parallel (Compute & Commitment, Data & Backup, Networking & Data Transfer, Observability/AI/Integration) + a FinOps/Completeness agent that runs last.
- **Completeness guarantee:** enumerate → coverage-matrix → reconcile, attesting `N of N resource types analyzed, 0 gaps`; unmatched types hit a generic fallback.
- **Cost methodology:** live-first — actual billed cost from the Cost Management Query API (ActualCost + AmortizedCost) and live unit rates from the Azure Retail Prices API; `pricing-reference.md` is an offline fallback only.
- **Output:** a compiled report at `~/azure-cost-analysis/{rg-name}-cost-analysis.md`, plus per-agent intermediate files in the same directory.
- **Standards:** Microsoft Well-Architected Framework (Cost Optimization pillar) and FinOps Foundation practices.

<!-- END AUTO-MANAGED -->

<!-- AUTO-MANAGED: build-commands -->
## Build & Development Commands

There is no compiled build, package manager, or test framework — the repo is Markdown plus four Bash scripts (preflight, reconcile, verify-findings, ssot-gate). The relevant commands are operational:

```bash
# Lint all scripts (preferred check after editing any)
shellcheck scripts/*.sh

# Run/test the pre-flight gate against a real resource group
bash scripts/az-preflight-check.sh <resource-group-name>

# Phase 5 completeness gate (after analysis files exist): exit 0 = "N of N, 0 gaps"
bash scripts/reconcile.sh <resource-group-name>

# Completeness backbone self-check (no dup keys; well-formed lowercased ARM types)
sort references/matrix-keys.txt | uniq -d            # expect no output
grep -vE '^[a-z0-9.]+/[a-z0-9/_-]+$' references/matrix-keys.txt   # expect no output

# Lint scripts after editing
shellcheck scripts/az-preflight-check.sh scripts/reconcile.sh
```

**Runtime dependencies** the skill assumes are present on the machine:
- Azure CLI (`az`) — logged in via `az login`
- `jq` — JSON processing in CLI command snippets
- `curl` — Azure Retail Prices API (live unit pricing)
- Azure CLI `resource-graph` extension — installed automatically by the pre-flight script if missing (`az extension add --name resource-graph`)
- Optional (degrade to estimate-only if missing): `billing-reader` for reservation/savings-plan recommendation APIs; Advisor read access

<!-- END AUTO-MANAGED -->

<!-- AUTO-MANAGED: architecture -->
## Architecture

```
SKILL.md                              # Skill entry: frontmatter + 7-phase workflow, 5-agent roster
.claude/agents/
  azure-infra-engineer.md             # Read-only analyst subagent SHIPPED with the skill (Phase 3/4)
scripts/
  az-preflight-check.sh               # Phase 1 validator + type/kind enumeration + credit detection; trap-guaranteed JSON
  reconcile.sh                        # Phase 5 code-enforced completeness gate (exits non-zero on gaps)
  verify-findings.sh                  # Phase 6 evidence-based verification gate: re-proves every destructive finding live, auto-demotes unproven
references/                           # Loaded on demand by SKILL.md, never all at once
  resource-coverage-matrix.md         # BACKBONE: every ARM type -> owning agent + analysis + levers
  matrix-keys.txt                     # Flat lowercased ARM-type key set for the reconcile gate
  matrix-kind-keys.txt                # Kind-discriminated keys (web/sites: web|function|logic app)
  commitment-discounts.md             # RI / Savings Plans / Azure Hybrid Benefit / Spot + recommendation APIs
  networking-cost-analysis.md         # Premium-service utilization, orphan KQL, retirement watchlist, egress
  ai-ml-integration-cost-analysis.md  # OpenAI PTU, Sentinel, LAW table plans, ACR, integration, data platforms
  finops-framework-and-tooling.md     # Live Retail Prices API, Cost Management, Advisor, budgets, FOCUS, carbon
  azure-cli-commands.md               # az commands grouped by resource type
  resource-graph-queries.md           # KQL: completeness seed + orphaned/zombie/idle detection
  pricing-reference.md                # OFFLINE FALLBACK estimated monthly $ by SKU
  report-template.md                  # Final report structure (FinOps format) incl. reconciliation gate
  safety-checklist.md                 # Pre-deletion protocol + reversible-vs-destructive guidance
```

**Workflow phases (defined in `SKILL.md`):**
1. **Pre-flight validation** — `scripts/az-preflight-check.sh`; validates env + API reachability and seeds `$0-discovered-types.txt`. Hard checks stop the run; warn checks degrade to estimate-only.
2. **Resource discovery & type enumeration** — distinct-type ARG query + `az resource list`; map types to owning agents via the coverage matrix.
3. **Parallel deep analysis** — 4 domain `azure-infra-engineer` agents run in parallel; each writes `~/azure-cost-analysis/$0-*-analysis.md`.
4. **FinOps, cost truth & governance** — 5th agent (runs after Phase 3): Cost Management ground truth, Advisor + score, commitment-discount consolidation, governance, Operate-phase guardrails.
5. **Completeness reconciliation (gate)** — `reconcile.sh`: `comm -23` discovered-types vs `matrix-keys.txt`; generic fallback for any gap; attest `N of N types analyzed, 0 gaps`.
6. **Evidence-based verification (gate)** — `verify-findings.sh`: independently re-proves every destructive finding (DELETE/downgrade) against live Azure; auto-demotes anything not `VERIFIED_SAFE` to INVESTIGATE; REJECTS in-use resources. The report's DELETE view contains only verified-safe items.
7. **Report compilation** — merge agent outputs + verification verdicts into `report-template.md`; live costs first; Conservative/Moderate/Aggressive scenarios.
8. **Summary & recommendations** — completeness + verification attestations, top savings, rate optimization, retirements, guardrails; next steps gated by `safety-checklist.md`.

**Data flow:** pre-flight JSON + discovered-types.txt → resource inventory → 4 domain agent files → FinOps agent (cost truth + reconciliation) → merged report. References are pulled in only for the phase that needs them, keeping the skill context lean.

<!-- END AUTO-MANAGED -->

<!-- AUTO-MANAGED: conventions -->
## Code Conventions

**SKILL.md:**
- Must keep the YAML frontmatter `name` + `description`; the description states when to use the skill and its arguments.
- Positional arguments: `$0` = resource group, `$1` = region. Reference them consistently in CLI snippets.
- Link reference files relatively (e.g. `[references/azure-cli-commands.md](./references/azure-cli-commands.md)`).

**Bash (`scripts/`):**
- Start with `#!/usr/bin/env bash` and `set -euo pipefail`.
- Default unset args safely: `RG="${1:-}"`.
- Emit machine-readable JSON to stdout; use status values `pass` / `warn` / `fail` and exit non-zero on hard failures.
- Probe for tooling with `command -v ... &>/dev/null` before use; degrade to `warn` (not `fail`) when a capability is optional.

**Reference docs (`references/`):**
- Organize by Azure resource type with fenced ```bash``` / ```kql``` blocks that are copy-paste runnable.
- Treat `$RG` / `$SUB_ID` as the standard placeholders inside snippets.

<!-- END AUTO-MANAGED -->

<!-- AUTO-MANAGED: patterns -->
## Detected Patterns

- **Guaranteed completeness (enumerate → matrix → reconcile):** every discovered ARM type is matched to an owning agent via `resource-coverage-matrix.md` / `matrix-keys.txt`; the reconcile gate routes unmatched types to a generic fallback and the run attests `N of N types analyzed, 0 gaps`. No silent drops.
- **Live cost truth over estimates:** Cost Management (ActualCost + AmortizedCost) and the Azure Retail Prices API take precedence; `pricing-reference.md` is fallback only.
- **Rate optimization is first-class:** always surface both buy signals (RI / Savings Plans / Azure Hybrid Benefit / Spot) and waste (reservations <90% utilized).
- **Adaptive analysis:** never assume a fixed resource list — branch on the resource types actually discovered in Phase 2.
- **Parallel agent fan-out:** 4 domain agents run in parallel and write separate files; the FinOps/completeness agent runs last to consolidate and reconcile.
- **Reference-on-demand:** `SKILL.md` stays thin and pulls a `references/*.md` file only for the phase that needs it.
- **Safety-first:** destructive recommendations route through `safety-checklist.md` (lock before delete); reversible rate changes use a lighter verification path.
- **Actionable output:** every finding is paired with the concrete `az` command, projected savings, and a risk level.
- **Cross-reference dependencies:** map resource relationships (e.g. App Service → Redis, Web App → Storage, PE → Private DNS) before suggesting removal.
- **Retirement watchlist:** flag retiring SKUs with deadlines (Basic public IP/LB, App Gateway v1, classic Front Door/CDN, non-AZ VPN GW, Batch low-priority).
- **Graceful degradation:** optional capabilities (Cost Management, Advisor, commitment, resource-graph) warn instead of aborting the run.

<!-- END AUTO-MANAGED -->

<!-- AUTO-MANAGED: git-insights -->
## Git Insights

- Design rationale lives in the **Key Design Principles** section of `SKILL.md` — treat it as the source of truth for *why* the workflow is shaped this way; update it alongside workflow changes.
- When editing the workflow, keep `SKILL.md` phases and the `references/` files in sync (e.g. a new analysis step usually needs a matching CLI/KQL snippet).

<!-- END AUTO-MANAGED -->

<!-- AUTO-MANAGED: best-practices -->
## Best Practices

- Run `shellcheck scripts/*.sh` before committing; the four scripts (preflight, reconcile, verify-findings, ssot-gate) are the skill's executables and gates.
- **Completeness maintenance invariant:** whenever you add a specialized analyzer rule, add the matching row in `resource-coverage-matrix.md` **and** a key in `matrix-keys.txt`; keys must be unique, lowercased ARM types, each owned by exactly one of the five agents. Run the self-check in Build Commands.
- Treat cost numbers as **estimates** and prefer live sources (Cost Management Query API + Azure Retail Prices API); `pricing-reference.md` is an offline fallback, never billing-accurate.
- Preserve the FinOps report structure in `report-template.md` — especially the mandatory Resource Coverage Reconciliation gate; downstream summaries depend on its headings.
- Do not hardcode subscription IDs, tenant IDs, or resource names — derive them at runtime via `az` (the pre-flight script resolves subscription/location/currency/cloud).
- When adding a new resource category, update together: the coverage matrix (+ keys), the owning agent's instructions in `SKILL.md` Phase 3/4, and the corresponding `references/` CLI/KQL snippets.
- Keep `az` snippets portable: pair macOS `date -v` with the GNU/Linux `date -d` equivalent.

<!-- END AUTO-MANAGED -->

<!-- MANUAL -->
## Custom Notes

Add project-specific notes here. This section is never auto-modified.

<!-- END MANUAL -->
