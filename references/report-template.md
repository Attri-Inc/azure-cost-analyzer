# Cost Analysis Report Template

Use this template structure when compiling the final report. Replace placeholders in `{BRACES}` with actual data.

This template is the canonical output contract for the skill's five analysis agents:

1. **Compute, Containers & Commitment Discounts**
2. **Data, Storage & Backup**
3. **Networking & Data Transfer**
4. **Observability, Security, Integration & AI/ML**
5. **FinOps, Cost Truth & Completeness** (runs LAST — owns reconciliation, Advisor, governance, guardrails)

Every cost figure must be sourced from **live data** and labelled accordingly:

- **Billed actuals** → Azure Cost Management Query API (`ActualCost` + `AmortizedCost`, api-version `2025-03-01`).
- **Unit rates** → Azure Retail Prices API (`https://prices.azure.com/api/retail/prices`), filtered by `serviceName`/`armRegionName`/`meterName`.
- Offline `references/pricing-reference.md` is a **fallback only** — if a number comes from it, mark the figure `(approx — offline fallback)`.
- Never invent a price. Any unverified number is labelled `(approx)` and the live source is named.

Cross-references used below (relative paths):
- Coverage backbone: [`resource-coverage-matrix.md`](resource-coverage-matrix.md), [`matrix-keys.txt`](matrix-keys.txt)
- Playbooks: [`commitment-discounts.md`](commitment-discounts.md), [`networking-cost-analysis.md`](networking-cost-analysis.md), [`ai-ml-integration-cost-analysis.md`](ai-ml-integration-cost-analysis.md), [`finops-framework-and-tooling.md`](finops-framework-and-tooling.md)
- Commands & queries: [`azure-cli-commands.md`](azure-cli-commands.md), [`resource-graph-queries.md`](resource-graph-queries.md)
- Safety: [`safety-checklist.md`](safety-checklist.md)

---

```markdown
# Azure Cost Analysis Report: {RESOURCE_GROUP_NAME}

**Generated**: {DATE}
**Subscription**: {SUBSCRIPTION_NAME} ({SUBSCRIPTION_ID})
**Region**: {REGION}
**Analysis Period**: Last 6 months ({START_DATE} - {END_DATE})
**Cost Data Source**: Cost Management Query API (Actual + Amortized) · Retail Prices API for unit rates
**Analyzer Agents**: 5 (Compute · Data/Storage · Networking · Observability/Security/AI · FinOps/Completeness)

---

## Executive Summary

**Authoritative Monthly Cost**: ${TOTAL_MONTHLY_COST}  ·  **Basis**: {billed | list-price model (credit/sponsorship — billed shows $0)}
**Billed Monthly Cost (actual, last full month)**: ${BILLED_MONTHLY_COST}  _(may be $0 on credit/sponsorship subscriptions — not free)_
**Amortized Monthly Cost (RI/SP spread)**: ${AMORTIZED_MONTHLY_COST}
**List-price Monthly Cost (Retail API / web, run-date)**: ${ESTIMATED_MONTHLY_COST}
**6-Month Total Spend (actual)**: ${TOTAL_6MONTH_SPEND}
**Cost Trend**: {TREND_DIRECTION} ({TREND_PERCENTAGE}% over 6 months)
**Resources Analyzed**: {RESOURCE_COUNT}
**Distinct ARM Types Discovered / Analyzed**: {TYPES_ANALYZED} / {TYPES_DISCOVERED}
**Completeness attestation**: {N} of {N} resource types analyzed, 0 gaps  ·  **Disposition coverage**: {M} of {M} resources assigned a verdict, 0 unreviewed
**Optimization Opportunities Found**: {OPPORTUNITY_COUNT}
**Total Identified Savings**: ~${TOTAL_SAVINGS}/month (~${TOTAL_SAVINGS_ANNUAL}/year)
**Azure Advisor Score (Cost)**: {ADVISOR_COST_SCORE}/100

### Top 3 Savings Opportunities

1. **{OPPORTUNITY_1_TITLE}** - Potential savings: ~${SAVINGS_1}/month
   - {OPPORTUNITY_1_DESCRIPTION}  _(source: {AGENT_TAG})_
2. **{OPPORTUNITY_2_TITLE}** - Potential savings: ~${SAVINGS_2}/month
   - {OPPORTUNITY_2_DESCRIPTION}  _(source: {AGENT_TAG})_
3. **{OPPORTUNITY_3_TITLE}** - Potential savings: ~${SAVINGS_3}/month
   - {OPPORTUNITY_3_DESCRIPTION}  _(source: {AGENT_TAG})_

### Critical Issues

{LIST_ANY_CRITICAL_ISSUES: expiring certs, security warnings, governance gaps, imminent retirements}

---

## Resource Coverage Reconciliation

> **MANDATORY GATE.** The report is COMPLETE only when this table accounts for *every* distinct
> ARM type discovered in the resource group and the residual GAP set is empty. This is the skill's
> single-source-of-truth guarantee: no resource is silently dropped, no cost is unaccounted for.

**How this table is produced** (enumerate → coverage-matrix → reconcile engine, owned by the FinOps & Completeness agent):

1. **STAGE 1 — ENUMERATE** (Phase 2): the authoritative, lowercased set of distinct ARM types is
   pulled from Azure Resource Graph and persisted to `~/azure-cost-analysis/{RESOURCE_GROUP_NAME}-discovered-types.txt`.

   ```bash
   az graph query -q "Resources | where resourceGroup =~ '$RG' | summarize Count=count() by type" \
     --first 1000 \
     --query "data[].type" -o tsv | tr '[:upper:]' '[:lower:]' | sort -u \
     > ~/azure-cost-analysis/$RG-discovered-types.txt
   # If >1000 distinct types (rare), paginate with --skip-token from the previous response.
   ```

2. **STAGE 2 — ANALYZE via COVERAGE MATRIX**: each discovered type whose lowercased key exists in
   [`matrix-keys.txt`](matrix-keys.txt) / [`resource-coverage-matrix.md`](resource-coverage-matrix.md)
   is analyzed by its single owning agent and tagged **Analyzed (specialized)**.

3. **STAGE 3 — RECONCILE** (Phase 5, FinOps agent): compute the gap of types with no specialized rule.

   ```bash
   comm -23 \
     <(sort -u ~/azure-cost-analysis/$RG-discovered-types.txt) \
     <(sort -u references/matrix-keys.txt) \
     > ~/azure-cost-analysis/$RG-gap-types.txt
   ```

   Every type in the gap runs the **GENERIC FALLBACK PATH** and is tagged **Analyzed (generic)**:
   (a) pull billed `EffectiveCost` per `ResourceId` from the Cost Management Query API (AmortizedCost,
   api-version `2025-03-01`); (b) resolve a live unit price via the Retail Prices API by `serviceName` +
   `armRegionName`; (c) attempt a generic idle heuristic from `az monitor metrics list-definitions
   --resource <id>` then sample the most cost-relevant metric over 30 days; (d) read tags + locks.

| # | ARM Type (lowercased) | Resource Count | Status | Owning Agent | Billed $/mo | Notes |
|---|-----------------------|----------------|--------|--------------|-------------|-------|
{COVERAGE_MATRIX_ROWS}

**Status legend**: `Analyzed (specialized)` = matched a coverage-matrix rule · `Analyzed (generic)` = no specialized rule, priced + idle-checked via the generic fallback · `Analyzed (generic) — cost unavailable, manual review needed` = no Retail Prices match (e.g. brand-new preview type) but still listed · `GAP` = unaccounted (MUST be zero before sign-off).

**Invariant**: the count of report rows by type equals the discovered-type count. A type that cannot be priced is still listed explicitly — never silently dropped.

> **ATTESTATION**: `{TYPES_ANALYZED} of {TYPES_DISCOVERED} resource types analyzed, 0 gaps`

_(If this line does not read `0 gaps`, the run is INCOMPLETE and must not be delivered.)_

---

## Resource Inventory & Disposition Register

> **This table is the single source of truth.** Every resource in the RG appears here exactly once
> with exactly one **Disposition** verdict. It is the authoritative answer to "what exists, and what
> should we do about each thing."

**Disposition vocabulary (pick exactly one per resource):**

| Disposition | Meaning |
|---|---|
| **KEEP** | Reviewed and intentionally retained as-is (must carry a one-line justification — not the same as "unreviewed") |
| **OPTIMIZE** | Right-size / downgrade tier / change redundancy / enable autoscale — keep the resource, cut its rate |
| **DELETE** | Orphaned / unused / zombie — remove it (dependency check + snapshot/rollback first) |
| **ARCHIVE** | Move cold data to a cheaper tier or pause/deallocate (blob→Cool/Cold/Archive, snapshot-then-delete, VM stop-deallocate, Synapse pause) |
| **MIGRATE** | On a retiring SKU/feature — move before the deadline (Basic IP→Standard, AppGw v1→v2, classic FD/CDN) |
| **CONSOLIDATE** | Merge with siblings (App Service Plans, Log Analytics workspaces, alert rules, Front Door profiles) |
| **INVESTIGATE** | Ambiguous utilization (low-but-nonzero) — explicitly parked for owner input, NOT kept by omission |

> **Cost is never null.** The `Cost $/mo` cell always carries a figure **and a basis** — one of
> `billed` · `list (Retail API)` · `list (web, <url>)` · `manual`. On a **credit/sponsorship subscription**
> Cost Management reports `$0` because credits cover spend, so `$0 billed ≠ free`: show the list-price model
> as the cost (e.g. `$0 billed → $42 (list, Retail API)`). Never leave an unexplained `$0`.

| # | Resource Name | Type | Kind | SKU/Tier | Location | Cost $/mo (basis) | **Disposition** | Projected $/mo | Savings $/mo | Action (`az` cmd) | Risk | Dep-check | Safety ref |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
{RESOURCE_INVENTORY_ROWS}

**Total Monthly Cost**: ${TOTAL_MONTHLY_COST} ({COST_BASIS_SUMMARY: e.g. "billed" | "list-price — credit subscription, billed shows \$0"})  ·  **Total Identified Savings/mo**: ${TOTAL_SAVINGS}

> **Disposition-coverage gate (MANDATORY):** every inventoried resource has exactly one disposition and a
> non-null cost+basis; 0 resources left without a verdict or a cost. State:
> **`{M} of {M} resources assigned a disposition + cost basis, 0 unreviewed, 0 unpriced`.**
> Risk column = `reversible` (rate change) or `destructive` (deletion/redundancy/retention reduction).

### Disposition Summary (rollup)

| Disposition | # Resources | Total $/mo savings |
|---|---|---|
| KEEP | {N_KEEP} | $0 |
| OPTIMIZE | {N_OPTIMIZE} | ${SAVINGS_OPTIMIZE} |
| DELETE | {N_DELETE} | ${SAVINGS_DELETE} |
| ARCHIVE | {N_ARCHIVE} | ${SAVINGS_ARCHIVE} |
| MIGRATE | {N_MIGRATE} | ${SAVINGS_MIGRATE} |
| CONSOLIDATE | {N_CONSOLIDATE} | ${SAVINGS_CONSOLIDATE} |
| INVESTIGATE | {N_INVESTIGATE} | (TBD) |
| **Total** | **{M}** | **${TOTAL_SAVINGS}** |

> The savings column here MUST reconcile to **${TOTAL_SAVINGS}** in the Executive Summary, and the three
> Optimization Scenarios below are derived from these dispositions + risk (so savings are never double-counted).

---

## Actual vs Estimated Cost Reconciliation

> Reconciles the per-resource SKU **estimate** against the **billed** figure from Cost Management.
> The gap between list price and billed effective cost is the discount you have *already* captured
> (RI, Savings Plan, Hybrid Benefit, EA/CSP negotiated rate, free tiers, throttling).

> ⚠️ **Credit / Sponsorship subscription mode** — *include this banner verbatim when the preflight reports
> `cost_visibility=credits-likely`, or when billed cost is `$0` while resources clearly consume.*
> Azure Cost Management reports **`$0`** here because **credits/sponsorship cover the spend** — this does **NOT**
> mean the workload is free. All cost figures in this report are therefore the **list-price model**
> (`usage × current Retail Prices API rate`, or a web-searched price where the API has no match), representing
> what the workload draws down from credits / would cost at Pay-As-You-Go. Billed `$0` is shown only as
> "covered by credits". Use these list-price figures for every savings and disposition decision.

Pull billed amortized cost grouped by `ResourceId` for the last full month:

```bash
# api-version 2025-03-01 — AmortizedCost spreads RI/SP upfront charges across the term
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --body '{
    "type": "AmortizedCost",
    "timeframe": "MonthToDate",
    "dataset": {
      "granularity": "None",
      "aggregation": { "totalCost": { "name": "Cost", "function": "Sum" } },
      "grouping": [ { "type": "Dimension", "name": "ResourceId" } ]
    }
  }'
```

| Resource (ResourceId) | List Cost $/mo | Billed EffectiveCost $/mo | Discount Captured $/mo | SKU Estimate $/mo | Estimate Variance | Notes |
|-----------------------|----------------|---------------------------|------------------------|-------------------|-------------------|-------|
{ACTUAL_VS_ESTIMATED_ROWS}

- **List Cost** = on-demand rate × usage (Retail Prices API; label `(approx)` if modelled).
- **Billed EffectiveCost** = what Cost Management actually charged (source of truth).
- **Discount Captured** = `ListCost − EffectiveCost` (positive = savings already realised).
- **Estimate Variance** = `SKU Estimate − Billed EffectiveCost`; large variance flags a wrong SKU assumption or unmetered usage to investigate.

**Reconciliation total**: list ${TOTAL_LIST_COST} − billed ${BILLED_MONTHLY_COST} = **${TOTAL_DISCOUNT_CAPTURED} already saved/mo**. See [`finops-framework-and-tooling.md`](finops-framework-and-tooling.md) for the FOCUS-aligned cost columns.

---

## Cost Trend Analysis (6-Month)

### Monthly Cost Breakdown

| Month | Billed Cost | Amortized Cost | Change |
|-------|-------------|----------------|--------|
{MONTHLY_COST_ROWS}

### Cost by Service Category

{ASCII_CHART_OR_TABLE_SHOWING_COST_DISTRIBUTION}

Example ASCII chart (proportional bars, billed actuals):

App Service Plans  ████████████████████  $XXX  (XX%)
Redis Cache        ████████████         $XXX  (XX%)
Storage            ██████               $XXX  (XX%)
Networking         ████                 $XXX  (XX%)
Monitoring         ███                  $XXX  (XX%)
Other              ██                   $XXX  (XX%)

---

## Rate Optimization (Commitment Discounts)

> Reduce the **rate** you pay without changing what runs. Lowest-risk savings: every action here is a
> **reversible rate change**, not a destructive one. Detail and decision trees in
> [`commitment-discounts.md`](commitment-discounts.md).

### Reserved Instance (RI) & Savings Plan Recommendations

Pull live recommendations (these reflect your actual usage, not list assumptions):

```bash
# Reserved Instance purchase recommendations (e.g. last 30 days, 3yr term)
az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Consumption/reservationRecommendations?api-version=2024-08-01&\$filter=properties/scope eq 'Shared'"

# Savings Plan recommendations (compute, flexible across VM/ACI/Functions Premium)
az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.CostManagement/benefitRecommendations?api-version=2024-08-01"
```

| Workload / SKU Family | Recommended Qty | Term | On-Demand $/mo | Committed $/mo | Savings $/mo | Savings % | RI vs SP Guidance |
|-----------------------|-----------------|------|----------------|----------------|--------------|-----------|-------------------|
{COMMITMENT_RECOMMENDATION_ROWS}

**RI vs Savings Plan guidance** (label each line):
- **Reserved Instance** — best for stable, unchanging SKU/region/family; typically deepest discount; locked to a specific instance size family.
- **Savings Plan (compute)** — best for dynamic/mixed compute (resize, region shift, VM↔ACI↔Functions); flexible but usually a smaller discount than a matched RI.
- Compare the **1-year vs 3-year delta** ({COMMITMENT_1YR_SAVINGS}/mo vs {COMMITMENT_3YR_SAVINGS}/mo) against workload longevity confidence before committing 3-year.

### Existing Reservation & Savings Plan Utilization

```bash
# Reservation utilization (flag any <90%)
az rest --method get \
  --url "https://management.azure.com/providers/Microsoft.Capacity/reservationorders?api-version=2022-11-01"
az rest --method get \
  --url "https://management.azure.com/providers/Microsoft.CostManagement/reservationDetails?api-version=2024-08-01&\$filter=properties/usageDate ge $START_DATE"
```

| Benefit (RI / Savings Plan) | Scope | Utilization % | Status | Expiry | Auto-Renew | Wasted $/mo | Action |
|-----------------------------|-------|---------------|--------|--------|------------|-------------|--------|
{RESERVATION_UTILIZATION_ROWS}

- **Utilization < 90%** = flagged waste (you are paying for committed capacity you are not using).
- Flag **expiring within 60 days** and confirm **auto-renew** intent (avoid silent re-commit of the wrong SKU).

### Azure Hybrid Benefit (AHB) Eligibility

```bash
# Windows VMs not yet using Hybrid Benefit (license-included = candidate)
az vm list -g "$RG" --query "[?storageProfile.osDisk.osType=='Windows'].{name:name, license:licenseType}" -o table

# Enable AHB on an eligible Windows Server VM (reversible rate change)
az vm update -g "$RG" -n {VM_NAME} --license-type Windows_Server

# SQL: enable AHB on SQL Database / Managed Instance (set license to BasePrice = AHB)
az sql db update -g "$RG" -s {SQL_SERVER} -n {DB_NAME} --license-type BasePrice
az sql mi update -g "$RG" -n {MI_NAME} --license-type BasePrice
```

| Resource | OS / Engine | Current License | AHB Eligible | Est. Savings $/mo | Enable Command |
|----------|-------------|-----------------|--------------|-------------------|----------------|
{HYBRID_BENEFIT_ROWS}

---

## Per-Resource Deep Analysis

{FOR EACH RESOURCE, include a section like:}

### {RESOURCE_NAME} ({RESOURCE_TYPE})

**Analyzed by**: {AGENT_TAG}  ·  **Coverage status**: {Analyzed (specialized) | Analyzed (generic)}

**Disposition**: {KEEP | OPTIMIZE | DELETE | ARCHIVE | MIGRATE | CONSOLIDATE | INVESTIGATE} — *mandatory; if KEEP, give the one-line reason it is intentionally retained (distinguishes "reviewed & kept" from "not analyzed").*

**Configuration**:
- SKU/Tier: {SKU}
- Location: {LOCATION}
- Created: {CREATION_DATE}
- Tags: {TAGS}

**Utilization** (last 30 days):
- {METRIC_1}: {VALUE} (avg) / {PEAK_VALUE} (peak)
- {METRIC_2}: {VALUE} (avg) / {PEAK_VALUE} (peak)

**Cost**:
- Billed EffectiveCost: ~${BILLED_COST}/mo (Cost Management)
- SKU model estimate: ~${ESTIMATED_COST}/mo (Retail Prices API; `(approx)` if modelled)

**Dependencies**:
- {Connected resources, e.g., "Used by webapp-prod via connection string REDIS_URL"}

**Recommendations**:
- {Specific actionable recommendation}
- `az` command to implement: `{AZ_CLI_COMMAND}`
- Projected savings: ~${REC_SAVINGS}/mo · Risk: {reversible rate-change | destructive} · Safety: see [`safety-checklist.md`](safety-checklist.md)

---

## Networking & Data Transfer

> Premium network appliances bill a **fixed hourly charge** whether or not traffic flows — they are the
> most common source of silent spend. Plus metered egress/peering/cross-AZ transfer. Full inventory
> heuristics and meter mapping in [`networking-cost-analysis.md`](networking-cost-analysis.md).

### Premium Network Service Inventory

| Service | Type | SKU/Tier | Fixed $/mo (approx) | Utilization Signal | Verdict | Action |
|---------|------|----------|---------------------|--------------------|---------|--------|
{NETWORKING_INVENTORY_ROWS}

Cover, at minimum, all premium-billed types present:
- **Azure Firewall** (`microsoft.network/azurefirewalls`) — Standard/Premium fixed + data-processing $/GB.
- **VPN Gateway / ExpressRoute Gateway** (`microsoft.network/virtualnetworkgateways`) — gateway SKU hourly + ER circuit.
- **Application Gateway / WAF** (`microsoft.network/applicationgateways`) — fixed + Capacity Units (v2).
- **Front Door** (`microsoft.cdn/profiles`, Standard/Premium) — base + routing/WAF.
- **Bastion** (`microsoft.network/bastionhosts`) — fixed hourly per Basic/Standard.
- **NAT Gateway** (`microsoft.network/natgateways`) — fixed hourly + data-processing $/GB.
- **DDoS Protection** (`microsoft.network/ddosprotectionplans`) — high fixed monthly plan charge.

**Verdict legend**: `idle` (no/near-zero traffic → candidate to remove or downgrade) · `right-sized` · `oversized` (downgrade SKU/tier) · `consolidate` (multiple appliances doing one job).

### Egress / Peering / Cross-AZ Data Transfer

Estimate metered transfer from Cost Management meters (do not guess — read the bill):

```bash
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --body '{
    "type": "ActualCost",
    "timeframe": "TheLastMonth",
    "dataset": {
      "granularity": "None",
      "aggregation": { "totalCost": { "name": "Cost", "function": "Sum" } },
      "filter": { "dimensions": { "name": "MeterCategory", "operator": "In", "values": ["Bandwidth", "Virtual Network"] } },
      "grouping": [ { "type": "Dimension", "name": "Meter" } ]
    }
  }'
```

| Transfer Type | Meter | GB/mo | $/mo | Optimization |
|---------------|-------|-------|------|--------------|
{DATA_TRANSFER_ROWS}

---

## AI/ML, Integration & Data Platform Efficiency

> Right-size capacity-priced AI and integration services and reclaim idle compute. Decision trees,
> PTU break-even math, and tier-fit tables in [`ai-ml-integration-cost-analysis.md`](ai-ml-integration-cost-analysis.md).

| Service | Resource | Current Model/Tier | Signal | Finding | Recommendation | Savings $/mo |
|---------|----------|--------------------|--------|---------|----------------|--------------|
{AI_ML_INTEGRATION_ROWS}

Checklist of what to surface (only for types present in the RG):
- **Azure OpenAI** (`microsoft.cognitiveservices/accounts`, kind `OpenAI`) — PTU (provisioned) vs PAYG break-even; flag **zero-traffic deployments** still holding PTU capacity.
- **Cognitive / AI Services** — commitment-tier vs consumption fit.
- **Azure ML** (`microsoft.machinelearningservices/workspaces`) — idle compute instances/clusters not scaled to zero.
- **AI Search** (`microsoft.search/searchservices`) — replica/partition search units vs query load.
- **APIM** (`microsoft.apimanagement/service`) — tier fit (Premium/Developer/Consumption); idle units.
- **Service Bus / Event Hubs** (`microsoft.servicebus/*`, `microsoft.eventhub/*`) — Premium MU / throughput-unit right-sizing; auto-inflate.
- **Logic Apps** (`microsoft.logic/workflows`) — Standard plan vs Consumption fit.
- **Synapse** (`microsoft.synapse/workspaces`) — SQL pool pause schedule; **Databricks** / **ADF** idle integration runtime compute.

---

## Observability & Security Economics

> Telemetry and security tooling scale with ingested volume and can quietly dominate spend. Right-size
> ingestion, retention, and tiering. See [`finops-framework-and-tooling.md`](finops-framework-and-tooling.md).

| Service | Resource | Driver | Current | Finding | Recommendation | Savings $/mo |
|---------|----------|--------|---------|---------|----------------|--------------|
{OBSERVABILITY_SECURITY_ROWS}

Surface (where present):
- **Log Analytics** (`microsoft.operationalinsights/workspaces`) — top ingesting tables; **commitment-tier** vs PAYG; move high-volume verbose tables to **Basic/Auxiliary logs**; retention tuning.

  ```kql
  Usage
  | where TimeGenerated > ago(30d)
  | summarize IngestedGB = sum(Quantity) / 1000 by DataType
  | order by IngestedGB desc
  | take 15
  ```

- **Application Insights** (`microsoft.insights/components`) — enable/raise **sampling**; cap daily ingestion.
- **Microsoft Sentinel** — analytics-tier surcharge; separate operational data from security data to avoid double-charge.
- **Alert rules** (`microsoft.insights/metricalerts`, `scheduledqueryrules`) — audit count × evaluation frequency for per-rule charges; remove duplicate/never-fired rules.
- **Key Vault / Managed HSM** (`microsoft.keyvault/*`) — Premium HSM vs Standard fit; transaction volume.
- **Container Registry** (`microsoft.containerregistry/registries`) — SKU storage tier; untagged/old manifest hygiene (purge tasks).

---

## Architecture & Dependency Map

{Describe or visualize the relationships between resources}

Example:

[Web App: app-prod] --HTTPS--> [Internet]
        |
        |--Redis--> [Redis: cache-prod]
        |--Storage--> [Storage: stprod]
        |--SQL--> [SQL DB: db-prod]
        |
[App Insights: ai-prod] --logs--> [Log Analytics: la-prod]

### External Dependencies

{List any external services, domains, or third-party integrations discovered}

| Dependency | Type | Referenced By |
|------------|------|---------------|
{EXTERNAL_DEPENDENCY_ROWS}

---

## Azure Advisor Recommendations

**Azure Advisor Score (Cost)**: {ADVISOR_COST_SCORE}/100 _(tracked maturity KPI — pull live)_

```bash
# Advisor score, Cost category
az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Advisor/advisorScore?api-version=2023-01-01" \
  --query "value[?name=='Cost'].properties.lastRefreshedScore.score"

# Cost recommendations scoped to the RG
az advisor recommendation list --category Cost \
  --query "[?contains(resourceGroup, '$RG')]" -o table
```

### Cost Recommendations

{LIST_ADVISOR_COST_RECOMMENDATIONS}

### Security Recommendations

{LIST_ADVISOR_SECURITY_RECOMMENDATIONS}

### Reliability Recommendations

{LIST_ADVISOR_RELIABILITY_RECOMMENDATIONS}

### Performance Recommendations

{LIST_ADVISOR_PERFORMANCE_RECOMMENDATIONS}

---

## Orphaned & Zombie Resources

{Results from Resource Graph queries — see references/resource-graph-queries.md}

| Resource | Type | Issue | Billed Waste $/mo | Owning Agent |
|----------|------|-------|-------------------|--------------|
{ORPHANED_RESOURCE_ROWS}

---

## Action View: Resources to DELETE

> **VERIFICATION GATE (Phase 6).** This view contains **only** findings the verifier
> ([`../scripts/verify-findings.sh`](../scripts/verify-findings.sh)) returned as **`VERIFIED_SAFE`** —
> i.e. every automated dependency proof passed. Anything `NEEDS_CONFIRMATION` or `REJECTED` was
> auto-demoted to INVESTIGATE / KEEP and is NOT here. Even so, review [`safety-checklist.md`](safety-checklist.md)
> and snapshot data first — commands are `[UNVERIFIED]` (emitted, never executed).

| Resource | Type | Reason | Verdict (proof) | Save $/mo | Snapshot first | Delete command |
|---|---|---|---|---|---|---|
{DELETE_ROWS_VERIFIED_SAFE_ONLY}

**Total recoverable by deletion (verified)**: ${SAVINGS_DELETE}/mo

> If the gate returned **0** `VERIFIED_SAFE` deletes, this view is empty and every delete candidate
> appears under INVESTIGATE with its evidence — that is the correct, safe outcome, not a failure.

## Action View: Resources to ARCHIVE / PARK

> Cold or intermittently-used resources to move to a cheaper state rather than delete — with the
> retrieval/rehydration caveat noted. (Disposition = ARCHIVE.)

| Resource | Type | Archive/Park Action | Savings $/mo | Retrieval / rehydration caveat | Command |
|---|---|---|---|---|---|
{ARCHIVE_ROWS}

Common archive/park levers: blob **Hot→Cool/Cold→Archive** tiering (rehydration latency + read cost on Archive); **snapshot-then-delete** an unattached disk; **VM stop-deallocate** for dev/test (disks still bill); **Synapse dedicated SQL pool pause**; **AML compute scale-to-zero**; **PostgreSQL/MySQL Flexible Server stop** (storage-only billing).

**Total deferrable by archiving/parking**: ${SAVINGS_ARCHIVE}/mo

## Action View: Resources to CONSOLIDATE

> Multi-resource merges that can't live in a single per-resource row. (Disposition = CONSOLIDATE.)

| Consolidation | Resources involved | Target | Savings $/mo | Risk | Notes |
|---|---|---|---|---|---|
{CONSOLIDATE_ROWS}

Common consolidations: multiple **App Service Plans** → fewer plans with higher app density; multiple **Log Analytics workspaces** → one (then commitment tier); overlapping/duplicate **alert rules** → shared action groups; many **Front Door / CDN profiles** → fewer Premium profiles; per-spoke **Azure Bastion / Firewall** → one hub instance over peered VNets.

**Total recoverable by consolidation**: ${SAVINGS_CONSOLIDATE}/mo

## Action View: INVESTIGATE (owner decision needed)

> Ambiguous-utilization resources AND destructive findings the verification gate did **not** mark
> `VERIFIED_SAFE` (verdict `NEEDS_CONFIRMATION`). Listed so they are never "kept by omission" — but
> never presented as confident actions. Each carries the verifier's evidence and the exact thing to confirm.

| Resource | Type | Verdict | Evidence / why parked | What to confirm before acting | Potential $/mo |
|---|---|---|---|---|---|
{INVESTIGATE_ROWS_WITH_VERDICT}

---

## Verification Summary (Phase 6 gate)

> Output of `scripts/verify-findings.sh` — the proof behind every action's disposition.

**Attestation**: {V} of {V} destructive findings verified; {N_VERIFIED} VERIFIED_SAFE · {N_CONFIRM} NEEDS_CONFIRMATION (→ INVESTIGATE) · {N_REJECTED} REJECTED (→ KEEP).

| ID | Action | Resource | Verdict | Evidence |
|---|---|---|---|---|
{VERIFICATION_ROWS}

---

## Retirements & Migration Watchlist

> Track Azure service retirements/deprecations affecting this RG. Each has a hard deadline; missing it
> forces an unplanned migration or service disruption. Dates below are placeholders — **confirm the
> current official deadline** at the Azure Updates / retirements page before acting.

| Retiring Item | Deadline | Affected Resources (this RG) | Migration Action |
|---------------|----------|------------------------------|------------------|
{RETIREMENTS_ROWS}

Items to check for (only list rows that affect resources in this RG):
- **Basic SKU public IP addresses** — retiring {DEADLINE}; migrate to Standard SKU (zone-redundant).
- **Basic Load Balancer** — retiring {DEADLINE}; upgrade to Standard Load Balancer.
- **Application Gateway v1** — retired/retiring {DEADLINE}; migrate to v2.
- **Classic Azure Front Door / classic CDN profiles** — retiring {DEADLINE}; migrate to Front Door Standard/Premium.
- **Non-availability-zone VPN gateways** — migrate to AZ-enabled gateway SKUs by {DEADLINE}.
- **Default outbound access for VMs** — retiring {DEADLINE}; add explicit outbound (NAT Gateway / Standard LB / public IP).
- **Batch low-priority VMs** — retiring in favour of Spot; migrate by {DEADLINE}.
- **Classic Application Insights** (workspace-based migration) — retired; confirm workspace-based.
- **Standard HDD considerations / 128 KiB minimum billable object size** (Blob) — review for cost impact by {DEADLINE}.

---

## Optimization Scenarios

### Scenario 1: Conservative (Low Risk)

**Estimated Savings**: ~${CONSERVATIVE_SAVINGS}/month

Actions that can be taken immediately with minimal risk (reversible rate changes, orphan cleanup):
{LIST_CONSERVATIVE_ACTIONS}

### Scenario 2: Moderate (Medium Risk)

**Estimated Savings**: ~${MODERATE_SAVINGS}/month

Actions requiring some testing and validation (right-sizing, tier downgrades, commitment purchases):
{LIST_MODERATE_ACTIONS}

### Scenario 3: Aggressive (Higher Risk, Maximum Savings)

**Estimated Savings**: ~${AGGRESSIVE_SAVINGS}/month

Actions requiring significant testing, possible architecture changes:
{LIST_AGGRESSIVE_ACTIONS}

---

## Governance & Compliance

### Tag Compliance

| Resource | Required Tags Present | Missing Tags |
|----------|-----------------------|--------------|
{TAG_COMPLIANCE_ROWS}

### Resource Locks

| Resource | Lock Type | Notes |
|----------|-----------|-------|
{RESOURCE_LOCK_ROWS}

### Security Findings

{Any security-related observations from the analysis}

---

## Operate-Phase Guardrails

> Forward-looking controls so savings persist *after* this run. The FinOps & Completeness agent
> recommends (and, when authorised, creates) these. Reference: [`finops-framework-and-tooling.md`](finops-framework-and-tooling.md).

### Budgets

```bash
# Create/confirm a monthly budget on the RG with 80% / 100% threshold alerts
az consumption budget create \
  --budget-name "{RG}-monthly" \
  --resource-group "$RG" \
  --amount {BUDGET_AMOUNT} \
  --time-grain Monthly \
  --start-date {BUDGET_START} --end-date {BUDGET_END} \
  --category Cost
```

| Budget | Scope | Amount $/mo | Thresholds | Status |
|--------|-------|-------------|------------|--------|
{BUDGET_ROWS}

### Cost Anomaly Alerts (ML-based)

Create an `InsightAlert` scheduled action so anomalies are caught automatically:

```bash
az rest --method put \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.CostManagement/scheduledActions/{RG}-anomaly?api-version=2024-08-01" \
  --body '{
    "kind": "InsightAlert",
    "properties": {
      "displayName": "{RG} cost anomaly alert",
      "status": "Enabled",
      "notification": { "to": ["{ALERT_EMAIL}"], "subject": "Cost anomaly detected in {RG}" },
      "schedule": { "frequency": "Daily" }
    }
  }'
```

| Alert | Scope | Type | Recipients | Status |
|-------|-------|------|------------|--------|
{ANOMALY_ALERT_ROWS}

### Scheduled FOCUS Export

```bash
# Recurring FOCUS-format cost export to Blob storage (daily, month-to-date)
az costmanagement export create \
  --name "{RG}-focus-export" \
  --scope "subscriptions/$SUB_ID/resourceGroups/$RG" \
  --storage-account-id {STORAGE_ACCOUNT_ID} \
  --storage-container "focus-exports" \
  --storage-directory "{RG}" \
  --recurrence Daily \
  --recurrence-period from={EXPORT_START} to={EXPORT_END} \
  --schedule-status Active \
  --dataset-type FocusCost
```

| Export | Format | Scope | Destination | Cadence | Status |
|--------|--------|-------|-------------|---------|--------|
{FOCUS_EXPORT_ROWS}

---

## Unit Economics & Sustainability (optional)

> Include only when a business driver (customers, transactions, request units) is known/derivable.

### Cost per Unit

| Metric | Value | Driver Source | Trend |
|--------|-------|---------------|-------|
| Cost / customer | ${COST_PER_CUSTOMER} | {DRIVER} | {TREND} |
| Cost / transaction | ${COST_PER_TXN} | {DRIVER} | {TREND} |
| Cost / RU (Cosmos/DB) | ${COST_PER_RU} | {DRIVER} | {TREND} |

### Carbon (Sustainability)

Tie idle/orphan cleanup to emissions reduction via the Carbon Optimization API:

| Action | Resources | Est. kgCO2e/mo Avoided | $/mo Saved |
|--------|-----------|------------------------|------------|
{CARBON_ROWS}

---

## Prioritized Action Plan

> The single, ranked to-do list. Every line carries: exact `az` command · projected $ savings (from
> live billed data / Retail Prices) · risk level · safety-checklist reference. Risk =
> **reversible rate-change** (tier/license/commitment — undo by reverting) vs **destructive**
> (delete/scale-down losing data — requires the full pre-deletion protocol in
> [`safety-checklist.md`](safety-checklist.md)).

| # | Action | Resource | Command | Savings $/mo | Risk | Source Agent | Safety Ref |
|---|--------|----------|---------|--------------|------|--------------|------------|
{PRIORITIZED_ACTION_ROWS}

Example rows:

| 1 | Delete orphaned Premium SSD disk | `disk-old-01` | `az disk delete -g $RG -n disk-old-01 --yes` | ~$XX | destructive | Data/Storage | safety-checklist.md §Disks |
| 2 | Enable Azure Hybrid Benefit | `vm-app-01` | `az vm update -g $RG -n vm-app-01 --license-type Windows_Server` | ~$XX | reversible rate-change | Compute/Commitment | n/a (reversible) |
| 3 | Purchase 3yr compute Savings Plan | scope: RG | (Portal/Benefits API — see commitment-discounts.md) | ~$XX | reversible rate-change | Compute/Commitment | n/a (reversible) |

### Grouped by Horizon

#### Immediate (This Week)

- [ ] {ACTION_ITEM_1}
- [ ] {ACTION_ITEM_2}

#### Short-Term (This Month)

- [ ] {ACTION_ITEM_3}
- [ ] {ACTION_ITEM_4}

#### Long-Term (This Quarter)

- [ ] {ACTION_ITEM_5}
- [ ] {ACTION_ITEM_6}

---

## Methodology

This report was generated using a **live-first** cost methodology:

- **Actual spend** from the Azure Cost Management Query API — `ActualCost` (cash) and `AmortizedCost`
  (RI/SP upfront spread), api-version `2025-03-01`.
- **Unit rates** from the Azure Retail Prices API (`prices.azure.com/api/retail/prices`), filtered by
  `serviceName` / `armRegionName` / `meterName`. Offline `references/pricing-reference.md` is a fallback
  only; any figure derived from it is labelled `(approx — offline fallback)`.
- **Completeness** via the enumerate → coverage-matrix → reconcile engine (Resource Graph type
  enumeration, [`resource-coverage-matrix.md`](resource-coverage-matrix.md) / [`matrix-keys.txt`](matrix-keys.txt),
  and the generic fallback path for any unmatched type).
- **Utilization** from Azure Monitor metrics (30-day window).
- **Orphan/zombie detection** from Azure Resource Graph ([`resource-graph-queries.md`](resource-graph-queries.md)).
- **Advisor** recommendations + Advisor Score (Cost).
- **Activity logs** for change detection (6-month window).
- **Five analysis agents**: Compute/Commitment · Data/Storage/Backup · Networking · Observability/Security/AI · FinOps/Completeness (reconciliation, Advisor, governance, guardrails).

**Note**: Billed figures are authoritative for this subscription's negotiated EA/CSP pricing, reservations,
savings plans, and Hybrid Benefit. SKU model estimates are planning aids and are labelled `(approx)`.

---

*Generated by Azure Cost Analyzer skill for Claude Code*
*Report location: ~/azure-cost-analysis/{RESOURCE_GROUP_NAME}-cost-analysis.md*
```

---

## Template Usage Notes

1. Replace all `{PLACEHOLDER}` values with actual data from the analysis.
2. **Do not** remove the **Resource Coverage Reconciliation** section — it is the mandatory completeness
   gate. Other domain sections may be omitted only when *no* resource of that domain exists in the RG
   (but the corresponding type still appears in the reconciliation table).
3. The attestation line must read `N of N resource types analyzed, 0 gaps` before delivery; otherwise the
   run is incomplete.
4. The ASCII chart for cost distribution should use proportional bar lengths from **billed** actuals.
5. Always include the Methodology section for transparency.
6. Prefer **billed EffectiveCost** in headline figures; show SKU estimates beside them for sanity-checking.
7. Every actionable recommendation carries: exact `az` command, projected $ savings, risk level
   (reversible rate-change vs destructive), source agent, and a safety-checklist reference.
8. Optimization scenarios are ordered by risk (conservative first); the Prioritized Action Plan is ordered
   by savings-per-risk.
9. Tag every finding with the producing agent (1–5) for provenance and auditability.
10. Never invent a price; label modelled numbers `(approx)` and name the live source.
11. **Disposition is mandatory and exhaustive:** every resource in the Inventory & Disposition Register gets
    exactly one of KEEP/OPTIMIZE/DELETE/ARCHIVE/MIGRATE/CONSOLIDATE/INVESTIGATE; the Disposition Summary must
    reconcile to the Executive Summary's Total Identified Savings, and the disposition-coverage line must read
    `M of M resources assigned a disposition, 0 unreviewed`.
12. **Mark every mutating `az` command `[UNVERIFIED]`** until it has been confirmed against a live run —
    especially direction-sensitive ones (VM/SQL `--license-type` for Hybrid Benefit, redundancy/tier downgrades,
    `az consumption budget create`). The report emits commands for a human to review; it never executes them.
