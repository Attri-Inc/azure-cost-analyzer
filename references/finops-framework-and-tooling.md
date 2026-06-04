# FinOps Framework & Authoritative Cost-Data Tooling

This is the reference for **how to get cost truth** in an Azure resource-group analysis and **how to frame findings as a FinOps deliverable**. It is owned operationally by analysis Agent 5 (FinOps, Cost Truth & Completeness) but is consumed by all agents.

Core principle: **LIVE-first cost methodology.** Actual spend comes from the **Cost Management Query API** (`ActualCost` + `AmortizedCost`); unit rates come from the **Azure Retail Prices API**. The offline `references/pricing-reference.md` table is a **fallback only** when those APIs are unreachable. **Never present a hardcoded number as authoritative**; label every estimate as approximate and point to the live source.

**Required RBAC for the core run:** reading cost data needs **Cost Management Reader** (or Cost Management Contributor / Contributor) at the subscription or resource-group scope — *not* "Billing Reader". Reservation and savings-plan **purchase recommendations** may additionally require **Billing Reader** at the billing-account scope (and **Reservations Reader** to view existing reservation utilization). The Retail Prices API (Section 1) is unauthenticated and needs no role. Carbon Optimization (Section 8) needs the separate **Carbon Optimization Reader** role.

Standard placeholders used throughout (bash):

```bash
RG="my-resource-group"           # target resource group
SUB_ID="00000000-0000-0000-0000-000000000000"   # subscription GUID
SCOPE="/subscriptions/$SUB_ID"   # subscription scope
RG_SCOPE="/subscriptions/$SUB_ID/resourceGroups/$RG"
```

Cross-links:
- Commitment-discount deep playbook: [`commitment-discounts.md`](./commitment-discounts.md)
- Networking cost analysis: [`networking-cost-analysis.md`](./networking-cost-analysis.md)
- AI/ML & integration cost analysis: [`ai-ml-integration-cost-analysis.md`](./ai-ml-integration-cost-analysis.md)
- Completeness backbone: [`resource-coverage-matrix.md`](./resource-coverage-matrix.md) and [`matrix-keys.txt`](./matrix-keys.txt)
- Generic CLI inventory: [`azure-cli-commands.md`](./azure-cli-commands.md); KQL: [`resource-graph-queries.md`](./resource-graph-queries.md)
- Safety gates for any write/remediation command: [`safety-checklist.md`](./safety-checklist.md)

---

## 1. Live Retail Prices API (primary unit-rate source)

Free, **unauthenticated** REST endpoint. Replaces hardcoded per-SKU prices as the **primary** rate source. Microsoft prices everything in USD; non-USD figures are reference estimates only.

- **Endpoint:** `https://prices.azure.com/api/retail/prices`
- **API version:** use `api-version=2023-01-01-preview`. This is a **preview** api-version, and it is the version required to get `savingsPlan[]` rate arrays and `Reservation` price rows. The **GA** api-version (`2023-01-01`, no `-preview` suffix) is consumption-only — it does **not** return the `savingsPlan[]` section. So any commitment-rate (savings-plan / reservation) work must use the `-preview` version; verify the exact current preview vs GA strings against the live docs, since Microsoft rolls these forward. The preview version is backward-compatible with earlier GA versions.
- **`$filter` is CASE-SENSITIVE** in `2023-01-01-preview` (and `2023-01-01`) (`'Virtual Machines'`, not `'virtual machines'`). A wrong-case filter returns an empty `Items` array, not an error — so empty results often mean a casing bug, not "no price".
- **Pagination:** 1000 records/page; follow `NextPageLink` until null.
- **Currency:** add `&currencyCode='EUR'` (etc.) for reference conversion; default USD.
- **Primary meters only:** add `&meterRegion='primary'` or filter `isPrimaryMeterRegion eq true` to avoid duplicate billing meters.

### Supported `$filter` fields

`armRegionName`, `location`, `meterId`, `meterName`, `productId`, `skuId`, `productName`, `skuName`, `serviceName`, `serviceId`, `serviceFamily`, `priceType` (`Consumption` | `Reservation` | `DevTestConsumption`), `armSkuName`.

### Key response fields

| Field | Meaning |
|---|---|
| `retailPrice` | Public list price per `unitOfMeasure` |
| `unitPrice` | Price for the priced quantity (tiered meters) |
| `unitOfMeasure` | e.g. `1 Hour`, `1 GB`, `1M Operations` |
| `priceType` | `Consumption` / `Reservation` / `DevTestConsumption` |
| `reservationTerm` | `1 Year` / `3 Years` (only on `Reservation` rows) |
| `savingsPlan[]` | Array of `{ term, retailPrice }` — savings-plan hourly rate per term |
| `armSkuName` | ARM SKU (joins to resource inventory) |
| `isPrimaryMeterRegion` | True for the billing meter |
| `effectiveStartDate` | When this price took effect |

### Consumption (PAYG) price for one VM SKU, including savings-plan rates

```bash
curl -s "https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&\$filter=armRegionName eq 'eastus' and armSkuName eq 'Standard_D4s_v5' and priceType eq 'Consumption'" \
  | jq '.Items[] | {meterName, retailPrice, unitOfMeasure, savingsPlan}'
```

### Reservation prices for a service (1yr / 3yr)

```bash
curl -s "https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&\$filter=serviceName eq 'Virtual Machines' and armRegionName eq 'eastus' and priceType eq 'Reservation'" \
  | jq '.Items[] | {armSkuName, reservationTerm, retailPrice, unitOfMeasure}'
```

### Per-run caching pattern (call once, reuse)

The price set is large and changes slowly. Fetch once per run, page through `NextPageLink`, cache to a temp file, and look up locally.

```bash
CACHE="$HOME/azure-cost-analysis/.cache/retail-prices-${RG}.json"
mkdir -p "$HOME/azure-cost-analysis/.cache"
URL="https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&\$filter=armRegionName eq 'eastus' and priceType eq 'Consumption'"
: > "$CACHE"
while [ -n "$URL" ] && [ "$URL" != "null" ]; do
  PAGE=$(curl -s "$URL")
  echo "$PAGE" | jq -c '.Items[]' >> "$CACHE"
  URL=$(echo "$PAGE" | jq -r '.NextPageLink')
done
# Local lookup (no further network calls this run):
jq -s 'map(select(.armSkuName=="Standard_D4s_v5")) | .[0].retailPrice' "$CACHE"
```

> The price returned is a **list price**, not what the customer actually pays. For what is billed, use the Cost Management Query API (Section 2). Always reconcile list vs effective.

---

## 2. Cost Management Query API (ground truth — billed spend)

This is the **source of truth** and takes precedence over any estimate. Use it for what the customer is actually billed, per resource, per service, per tag.

- **API version:** `2025-03-01`
- **Scopes:** subscription, resource group, management group, billing account.
- **Two metrics — always pull both:**
  - `ActualCost` — cash outlay as billed (reservation/savings-plan purchases land as lump sums on purchase date).
  - `AmortizedCost` — spreads commitment upfront fees evenly across the term, attributing the amortized slice to the consuming resource. **AmortizedCost is what you use to attribute committed-discount spend to a ResourceId.**
- **Grouping (`grouping[]`):** `Dimension` (e.g. `ResourceId`, `ServiceName`, `ResourceType`, `ResourceLocation`, `MeterCategory`) or `TagKey` (e.g. `CostCenter`).
- **Refresh / rate limits:** Cost data refreshes **every ~4 hours** — querying more often returns identical data. The Query API is QPU rate-limited (~12 QPU/10s, 60 QPU/min, 600 QPU/hr; roughly 1 QPU per month of data queried). **Call cost APIs at most once per day** and cache results per run.
- A single resource can legitimately emit **multiple billing records per day** (different datacenter/usage attributes) — **sum** them, don't dedupe.

> **CLI note:** the old `az costmanagement query` subcommand has been **removed** from the `costmanagement` extension (only `az costmanagement export …` remains). Use the **`az rest`** form shown below as the primary way to call the Query API. The two body `"type"` values are `ActualCost` and `AmortizedCost`.

### Actual billed cost per ResourceId (6 months)

> macOS / GNU date for a rolling 6-month / today window:
> - macOS: `FROM=$(date -v-6m +%Y-%m-01); TO=$(date +%Y-%m-%d)`
> - GNU/Linux: `FROM=$(date -d '-6 months' +%Y-%m-01); TO=$(date +%Y-%m-%d)`

```bash
FROM=$(date -v-6m +%Y-%m-01 2>/dev/null || date -d '-6 months' +%Y-%m-01)
TO=$(date +%Y-%m-%d)
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --body "{\"type\":\"ActualCost\",\"timeframe\":\"Custom\",\"timePeriod\":{\"from\":\"$FROM\",\"to\":\"$TO\"},\"dataset\":{\"granularity\":\"Monthly\",\"aggregation\":{\"totalCost\":{\"name\":\"Cost\",\"function\":\"Sum\"}},\"grouping\":[{\"type\":\"Dimension\",\"name\":\"ResourceId\"}]}}"
```

### Amortized cost per ServiceName (reveals committed-discount spread)

```bash
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --body "{\"type\":\"AmortizedCost\",\"timeframe\":\"Custom\",\"timePeriod\":{\"from\":\"$FROM\",\"to\":\"$TO\"},\"dataset\":{\"granularity\":\"Monthly\",\"aggregation\":{\"totalCost\":{\"name\":\"Cost\",\"function\":\"Sum\"}},\"grouping\":[{\"type\":\"Dimension\",\"name\":\"ServiceName\"}]}}"
```

### Cost grouped by a tag (showback / chargeback)

```bash
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --body '{"type":"ActualCost","timeframe":"MonthToDate","dataset":{"granularity":"None","aggregation":{"totalCost":{"name":"Cost","function":"Sum"}},"grouping":[{"type":"TagKey","name":"CostCenter"}]}}'
```

**Precedence rule:** when billed `EffectiveCost` exists *and is non-zero* for a ResourceId, report it as the cost; show any SKU-table estimate only as a labeled cross-check. `ListCost − EffectiveCost` quantifies the discount already captured (see Section 3 / FOCUS). When billed is `$0`/unavailable, follow the Cost Resolution Chain below — **never report `$0`/blank**.

---

## 2b. Cost Resolution Chain — *cost is never null* (credit/sponsorship + web-search fallback)

**The problem.** On **credit / sponsorship** subscriptions (Azure Sponsorship `MS-AZR-0036P`, Free Trial, MSDN/Visual Studio, Azure Pass, Azure for Students, Microsoft for Startups), Cost Management commonly returns **`$0`** for resources because **credits cover the spend** — per Microsoft, "sponsorship credits cover the full cost of eligible services, [so] Cost Management may show zero charges." **`$0` billed does NOT mean the resource is free.** A cost tool that trusts billed-only would report a fully-loaded environment as costing nothing.

**Detection.** The preflight emits `cost_visibility` (`credits-likely` when `subscriptionPolicies.quotaId` matches `Sponsored|FreeTrial|MSDN|AzurePass|Student|AzureForStudents|MPN|BizSpark`). Also treat it empirically: if a ResourceId's billed cost is `$0` while the resource clearly consumes (running VM, provisioned DB, units > 0), switch that resource to the list-price model.

**The chain — resolve every resource in order, and record the basis:**

1. **`billed`** — Cost Management amortized `EffectiveCost` by ResourceId (Section 2), **only if non-zero**.
2. **`list (Retail API)`** — compute the modelled monthly cost: `usage quantity × current unit retail price`, where the unit rate comes from the **Azure Retail Prices API** (Section 1), region-correct and priced **as of the run date**. Quantity comes from SKU/config/metrics, e.g. `units × 730 h`, vCPU-hours, provisioned GB-months, RU/s × 730. This is the authoritative cost on credit/sponsorship subscriptions.
3. **`list (web, <url>, <date>)`** — when the Retail Prices API has **no match** (Marketplace/third-party offers, brand-new/preview SKUs, services the API does not list). WebSearch the current price and compute:

   ```text
   WebSearch: "Azure <service> <SKU/tier> <region> price per <unit> <Month Year>"
   Prefer azure.microsoft.com/pricing/details/<service>/ or the Azure Pricing Calculator.
   Capture: unit, unit price, currency, region, source URL, date-accessed.
   Compute: monthly cost = quantity × unit price; record basis = "list (web, <url>, <date>)".
   ```

4. **`manual`** — only if no price can be found anywhere: emit `price unavailable — manual review` with the reason (e.g. private Marketplace offer). **Never a silent `$0`.**

**Invariant (cost-never-null):** every resource row carries a numeric cost **and** one of these four bases. The report's headline figure is the sum of resolved costs; on a credit subscription it is explicitly the **list-price model**, with billed `$0` shown as "covered by credits". Stamp the **pricing date** so the numbers are reproducible.

---

## 3. Cost Details API & FOCUS exports (line-item / richest dataset)

### Cost Details API (EA / MCA only, asynchronous)

For **unaggregated** line items (one row per usage record). Not available on MOSP/PAYG. Asynchronous: POST to generate, poll the `Location` header, then download from the returned blob link (URL expires ~1 hour).

```bash
# macOS: START=$(date -v1d -v-1m +%Y-%m-%d); END=$(date -v-1d +%Y-%m-%d)
# GNU:   START=$(date -d "$(date +%Y-%m-01) -1 month" +%Y-%m-%d); END=$(date -d "$(date +%Y-%m-01) -1 day" +%Y-%m-%d)
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.CostManagement/generateCostDetailsReport?api-version=2025-03-01" \
  --body '{"metric":"AmortizedCost","timePeriod":{"start":"2026-05-01","end":"2026-05-31"}}'
# -> poll the operation URL from the response 'Location' header until status=Completed, then curl the blobLink
```

`metric` is `ActualCost` or `AmortizedCost`. Use this when you need per-line ResourceId + MeterId granularity that the aggregated Query API does not return.

### FOCUS exports (FinOps Open Cost & Usage Specification)

Azure exports **FOCUS 1.0r2** and **1.2-preview**. This is the richest, vendor-neutral dataset. Read an *existing* FOCUS export from storage (CSV/parquet) when one is present; standing up a *new* scheduled export is an optional operate-phase write (Section 6).

Key FOCUS columns:

| Column | Meaning |
|---|---|
| `BilledCost` | Invoiced cost (cash basis, includes upfront purchases) |
| `EffectiveCost` | Amortized cost incl. committed-discount spread — **use for attribution** |
| `ListCost` | Cost at public list price (no discount) |
| `ContractedCost` | Cost at negotiated/contracted unit price |
| `ListUnitPrice`, `ContractedUnitPrice` | Per-unit list / contracted price |
| `ChargeCategory` | Usage / Purchase / Tax / Credit / Adjustment |
| `CommitmentDiscountId/Type/Category` | Links usage to the RI/savings-plan that discounted it |
| `PricingQuantity`, `ConsumedQuantity` | Priced vs consumed units |
| `ServiceCategory`, `ServiceName` | Service taxonomy |
| `ResourceId`, `ResourceType` (`x_ResourceType` = ARM type) | Resource identity |
| `x_ResourceGroupName`, `RegionId` | Placement |
| `SkuId`, `SkuPriceId`, `x_SkuTerm` | SKU / commitment term |
| `Tags` | Allocation tags |
| `x_ServiceModel` | IaaS / PaaS / SaaS |
| `x_*InUsd` variants | USD-normalized cost columns |

**Scope limits:** FOCUS exports are **not supported on MOSP/PAYG** subscriptions or at **Management Group** scope. Quantify discounts captured as `ListCost − EffectiveCost` per `ResourceId`.

---

## 4. Commitment-discount recommendation & utilization APIs

> Full strategy, decision tree (RI vs Savings Plan vs AHB), and per-service buy/utilization tactics live in [`commitment-discounts.md`](./commitment-discounts.md). The data-plane calls are summarized here because they are part of cost truth.

### Reservation purchase recommendations

`reservationRecommendations` simulates quantities across **7 / 30 / 60-day** look-backs to maximize savings; it **excludes** already-owned reservations/savings plans and classic resources. Scope is `Single` (this subscription) or `Shared`.

```bash
az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Consumption/reservationRecommendations?api-version=2024-08-01&\$filter=properties/scope eq 'Single' and properties/lookBackPeriod eq 'Last30Days'"
```

### Savings-plan (benefit) recommendations

Uses the **lower** of a 3-day and 30-day simulation to avoid overcommitting on stale usage.

```bash
az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.CostManagement/benefitRecommendations?api-version=2024-08-01"
```

### Reservation utilization (flag waste & expiry)

```bash
az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Consumption/reservationSummaries?grain=monthly&api-version=2024-08-01"
```

Flag any reservation with **utilization < 80%** (Microsoft's documented default threshold for reservation-utilization alerts) as waste, and any reservation **expiring soon / without auto-renew** as a renewal risk. Use **< 90%** only as an optional, stricter threshold when the team wants tighter commitment hygiene. Savings ranges (illustrative — verify per-SKU/region via Retail Prices API, never hardcode): RIs ~up to 40-65% (1yr) / 55-72% (3yr); Savings Plan for Compute ~up to 65% (more flexible, lower ceiling); Spot up to ~90%; Azure Hybrid Benefit up to ~85% on Windows when combined with RI and up to ~55% on SQL.

> **Advisor limitation:** Advisor only surfaces **single-subscription** 3-year (or 1-year fallback) reservation recs. For **Shared** scope and resource-group-scoped recommendations, use the recommendation APIs/portal above.

---

## 5. Azure Advisor cost catalog & Advisor Score

Azure Advisor pre-computes dozens of **resource-specific, authoritative, free** cost recommendations. Ingest the **entire** Cost category, map each to its target resource, and treat the **Advisor Score (Cost)** as a tracked maturity KPI.

### Ingest the full cost catalog

```bash
az advisor recommendation list --category Cost -o json          # subscription-wide
az advisor recommendation list --resource-group "$RG" --category Cost -o json   # scoped
```

### Advisor Score for the Cost category (maturity KPI)

```bash
az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Advisor/advisorScore/Cost?api-version=2025-01-01"
```

### Key Advisor cost recommendation IDs by service

Use these IDs to recognize and label findings deterministically (the GUID is stable in the `recommendationTypeId`/short-id field).

| ID | Service | Recommendation |
|---|---|---|
| `702b474d` | Managed Disks / Snapshots | Move snapshots Premium → Standard (~60% saving) |
| `39a8510f` | App Service | Delete empty App Service plan (`numberOfSites == 0`) |
| `cc9d34f5` | App Service | Right-size / consolidate underutilized App Service plan |
| `cdf51428` | Cosmos DB | Enable autoscale on provisioned throughput |
| `a4255ba5` | Cosmos DB | Idle containers (30d) → serverless or delete |
| `4a993d7c` | Cosmos DB | Free-tier overage (>1000 RU/s) |
| `ceb9372d` | Cosmos DB | Upgrade MongoDB API to 4.2 (storage/query savings) |
| `a205074f` | Cosmos DB | Buy Cosmos reserved capacity |
| `805748e7` | Log Analytics | Tables eligible for Basic Logs (>1 GB/mo) |
| `c68d7dd0` | Log Analytics | Buy commitment tier |
| `3dfe0963` | Log Analytics | Ingestion anomaly |
| `eb22702a` | Log Analytics | Unused restored tables |
| `706d4bdc` | AKS / Log Analytics | Migrate container metrics → Managed Prometheus (~up to 80% cheaper) |
| `22ae3910` | AKS | VPA-based pod rightsizing |
| `56b0837b` | AKS | Enable AKS Cost Analysis add-on |
| `82d10dcf` | AKS | Configure cluster autoscaler profile |
| `17f6ab99` | AKS | Add Spot node pools (up to ~90% off) |
| `83cf9b6e` | Backup | Switch SQL/HANA backups to differential/incremental |
| `dadc1876` | Azure OpenAI | Reserve Provisioned Throughput Units (PTU) |
| `24d8db35` / `37cc8f6a` / `4cfb349a` / `c1c98b41` / `da48cdd1` / `e4429ab9` | Cognitive Services | Commitment-tier recs (LUIS / Vision / Translator / Language / Form Recognizer / Speech) |
| `bce95beb` / `2397042e` / `d9c2f871` / `354d7bbb` / `947a627a` | Azure Data Explorer | Cluster rightsizing / Optimized Autoscale / reserved capacity |
| `afdf4c1a` / `00b1ef72` | Synapse | Spark autoscale / auto-pause |
| `8bd8e2a7` | Databricks | Right-size / autoscale clusters |
| `f6e3ad9c` | Data Factory | Delete failing pipelines |
| `2e0c70b1` | Front Door | Consolidate profiles |
| `e6744163` | Front Door | Migrate Classic → Standard/Premium |

> The deep service-specific tactics for the AI/Integration/Data rows are in [`ai-ml-integration-cost-analysis.md`](./ai-ml-integration-cost-analysis.md); networking rows in [`networking-cost-analysis.md`](./networking-cost-analysis.md). Advisor is **authoritative** — when it and an estimate disagree, prefer Advisor + billed cost.

---

## 6. Operate-phase guardrails (sustain savings after the run)

> **OPTIONAL / ADVANCED — forward-looking guardrails, not part of the core RG cost analysis.** The core run is read-only and produces the cost-truth findings; everything in this section *writes* configuration into the customer's environment to sustain savings afterward. Only set these up when the user explicitly asks for ongoing governance.

A point-in-time analysis decays immediately. Install ongoing controls so findings persist. **Any create/PUT command below is a write operation — gate it through [`safety-checklist.md`](./safety-checklist.md) and confirm with the user before executing.**

### Budgets with actual + forecast alerts

```bash
# macOS: START=$(date +%Y-%m-01); END=$(date -v+1y +%Y-%m-01)
# GNU:   START=$(date +%Y-%m-01); END=$(date -d '+1 year' +%Y-%m-01)
START=$(date +%Y-%m-01)
END=$(date -v+1y +%Y-%m-01 2>/dev/null || date -d '+1 year' +%Y-%m-01)
az consumption budget create \
  --budget-name "$RG-monthly" \
  --amount 1000 --category Cost --time-grain Monthly \
  --start-date "$START" --end-date "$END" \
  --resource-group "$RG"
```

Budgets evaluate **once per day** and fire email/action-group notifications at configured thresholds (e.g. 80% actual + 100% forecast). Underlying API: `Microsoft.Consumption/budgets`.

### ML-based cost anomaly alerts (`scheduledActions`, kind `InsightAlert`) — OPTIONAL / ADVANCED

Anomaly detection runs ML on daily spend and emails when a deviation is detected. This is an *operate-phase* control that writes a scheduled action into the subscription; it is not required for the core analysis.

```bash
# macOS: SD=$(date +%Y-%m-%dT00:00:00Z); ED=$(date -v+1y +%Y-%m-%dT00:00:00Z)
# GNU:   SD=$(date +%Y-%m-%dT00:00:00Z); ED=$(date -d '+1 year' +%Y-%m-%dT00:00:00Z)
SD=$(date +%Y-%m-%dT00:00:00Z)
ED=$(date -v+1y +%Y-%m-%dT00:00:00Z 2>/dev/null || date -d '+1 year' +%Y-%m-%dT00:00:00Z)
az rest --method put \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.CostManagement/scheduledActions/anomaly-$RG?api-version=2025-03-01" \
  --body "{\"kind\":\"InsightAlert\",\"properties\":{\"displayName\":\"Daily anomaly $RG\",\"status\":\"Enabled\",\"viewId\":\"/providers/Microsoft.CostManagement/views/ms:DailyAnomalyByResourceGroup\",\"schedule\":{\"frequency\":\"Daily\",\"startDate\":\"$SD\",\"endDate\":\"$ED\"},\"notification\":{\"subject\":\"Cost anomaly detected\",\"to\":[\"finops@contoso.com\"]}}}"
```

### Scheduled FOCUS export to storage — OPTIONAL / ADVANCED

This stands up a recurring export job in the customer's tenant (a write). The core run reads cost data directly via the Query API (Section 2) and, where available, an *existing* FOCUS export; it does not need a new scheduled export to complete. Set this up only for ongoing governance.

```bash
SA_ID="/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Storage/storageAccounts/myexportsa"
az costmanagement export create \
  --name "$RG-focus-daily" \
  --type FocusCost \
  --scope "$SCOPE" \
  --storage-account-id "$SA_ID" \
  --storage-container "exports" \
  --storage-directory "focus/$RG" \
  --timeframe MonthToDate \
  --recurrence Daily \
  --recurrence-period-from "${SD}" --recurrence-period-to "${ED}" \
  --schedule-status Active
```

These three controls map directly to the FinOps **Operate** phase (Section 9).

---

## 7. Governance: tag allocation, required-tag policy, change tracking

### Untagged-resource audit (cost-allocation gap)

Unallocated cost is typically **15-30%** before tagging is enforced.

```bash
az graph query -q "Resources | where resourceGroup =~ '$RG' | where isnull(tags) or array_length(bag_keys(tags)) == 0 | summarize Count=count() by type | order by Count desc" --first 1000 -o table
```

```kql
Resources
| where resourceGroup =~ '$RG'
// test the dynamic bag directly — do not compare tags to the string '{}'
| where isnull(tags) or array_length(bag_keys(tags)) == 0
| project name, type, location
| order by type asc
```

### Tag inheritance (Cost Management)

Enable **tag inheritance** so subscription/RG tags are applied to child usage records (propagates within ~24h) — this fixes allocation without re-tagging every resource. Configure under Cost Management → Settings → "Tag inheritance" (subscription/billing-account scope).

### Required-tag Azure Policy

Enforce mandatory tags (`CostCenter`, `Owner`, `Environment`) so new resources cannot be created untagged, and inherit RG tags onto resources.

```bash
# "Require a tag on resources" (built-in policy def id: 871b6d14-10aa-478d-b590-94f262ecfa99)
az policy assignment create \
  --name "require-costcenter" \
  --scope "$RG_SCOPE" \
  --policy "871b6d14-10aa-478d-b590-94f262ecfa99" \
  --params '{"tagName":{"value":"CostCenter"}}'

# "Inherit a tag from the resource group" (modify effect)
az policy assignment create \
  --name "inherit-costcenter" \
  --scope "$RG_SCOPE" \
  --policy "cd3aa116-8754-49c9-a813-ad46512ece54" \
  --params '{"tagName":{"value":"CostCenter"}}'
```

### Cost-spike root cause via `resourcechanges` (14-day retention)

Correlate a cost spike with the SKU scale-up / new-resource / tier-change that caused it, and identify the actor.

```kql
resourcechanges
| where properties.targetResourceId contains '$RG'
| extend t=todatetime(properties.changeAttributes.timestamp),
         ct=tostring(properties.changeType),
         who=tostring(properties.changeAttributes.changedBy),
         rt=tostring(properties.targetResourceType)
| where t > ago(14d)
| project t, ct, who, rt, properties.changes
| order by t desc
```

> Retention for `resourcechanges` / `resourcecontainerchanges` is **14 days** — pull within that window or the spike's origin is lost.

---

## 8. Unit economics & carbon

### Cloud unit economics

Mature FinOps reports express **cost per business unit**, not just total spend. Compute these where a driver is known:

- **cost / customer** = allocated `EffectiveCost` ÷ active customers
- **cost / transaction** = allocated `EffectiveCost` ÷ transactions processed
- **cost / RU** = Cosmos `EffectiveCost` ÷ provisioned or consumed RU/s
- **cost / GB** = storage/ingestion `EffectiveCost` ÷ GB stored or ingested

Drive the numerator from billed `EffectiveCost` (Section 2/3), grouped by the allocation tag that maps to the business unit.

### Carbon Optimization API (free) — OPTIONAL / ADVANCED

Attaches a sustainability dimension to idle/orphan cleanup. **Free for all customers**, `api-version=2025-04-01`, covers **all** resource types via billing/usage. Data is **monthly with 12-month retention**; the prior month is available by the **19th**. This is a *nice-to-have* enrichment, not a requirement for the core RG cost analysis — skip it if the prerequisite role is missing.

**Prerequisite:** the calling principal needs the **Carbon Optimization Reader** role (built-in role `fa0d39e6-28e5-40cf-8521-1eb320653a4c`; grants `Microsoft.Carbon/carbonEmissionReports/action` + `/read`) on the subscription(s) you query. Without it the call returns an access-denied / empty result.

**Endpoint is TENANT-ROOT, not subscription-scoped.** Post to `…/providers/Microsoft.Carbon/carbonEmissionReports` with **no** `/subscriptions/$SUB_ID` prefix; put the subscription(s) in the request body via `subscriptionList`. The subscription-prefixed URL **404s**.

```bash
# macOS: pick a completed prior month, e.g. M_START=$(date -v-1m +%Y-%m-01)
# GNU:   M_START=$(date -d "$(date +%Y-%m-01) -1 month" +%Y-%m-01)
# Use the last full calendar month; the previous month is published by the 19th.
az rest --method post \
  --url "https://management.azure.com/providers/Microsoft.Carbon/carbonEmissionReports?api-version=2025-04-01" \
  --body "{\"reportType\":\"ItemDetailsReport\",\"subscriptionList\":[\"$SUB_ID\"],\"carbonScopeList\":[\"Scope1\",\"Scope2\",\"Scope3\"],\"dateRange\":{\"start\":\"2026-04-01\",\"end\":\"2026-04-30\"},\"categoryType\":\"ResourceGroup\"}"
```

The response surfaces carbon-reduction recommendations (efficient SKUs, shut down idle resources) with both kgCO2e and cost impact — pair each idle/orphan finding with its emissions saving.

---

## 9. FinOps Framework phase mapping & WAF Cost Optimization checklist

### FinOps Framework 2025 — phase mapping

Map every finding to a phase so the report reads as a FinOps deliverable, not a flat resource list.

| Phase | Goal | This skill's outputs that belong here |
|---|---|---|
| **Inform** | Visibility, allocation, benchmarking | Cost Management actual/amortized spend; coverage reconciliation; tag/allocation audit; unit economics; Advisor Score (Cost) baseline |
| **Optimize** | Rate & usage optimization | Commitment-discount recs (RI/SP/AHB); idle/orphan cleanup; autoscale/rightsizing; Advisor cost catalog; deprecation migrations |
| **Operate** | Continuous governance (OPTIONAL / ADVANCED writes) | Budgets; ML anomaly alerts (`scheduledActions` InsightAlert); scheduled FOCUS export; required-tag policy + tag inheritance |

The **Operate** outputs are *optional, forward-looking guardrails* — they write configuration into the customer's environment (Section 6) and are not required for the core read-only analysis. Surface them as recommendations and only stand them up when the user asks. Note which **capabilities the environment is missing** (e.g. no budgets, no anomaly alerts, untagged resources) — gaps are themselves findings.

### WAF Cost Optimization checklist (CO:01–CO:14)

Cross-reference findings to the Azure Well-Architected Framework Cost Optimization recommendations:

| ID | Recommendation (summary) |
|---|---|
| CO:01 | Create a culture of financial responsibility |
| CO:02 | Create and maintain a cost model (forecast/budget) |
| CO:03 | Collect and review cost data (actual + amortized + allocation) |
| CO:04 | Set spending guardrails (budgets, policies, release gates) |
| CO:05 | Get the best rates from resources (RI / Savings Plan / AHB / dev-test) |
| CO:06 | Align usage to billing increments (avoid sub-billing-unit waste) |
| CO:07 | Optimize component costs (right service/SKU for the job) |
| CO:08 | Optimize environment costs (non-prod scale-down, shared resources) |
| CO:09 | Optimize flow costs (data transfer, message volume) |
| CO:10 | Optimize data costs (tiering, retention, redundancy) |
| CO:11 | Optimize code costs (efficiency, fewer resources) |
| CO:12 | Optimize scaling costs (autoscale, scale-to-zero) |
| CO:13 | Optimize personnel time (automation, observability) |
| CO:14 | Consolidate (co-locate, consolidate plans/profiles, reduce sprawl) |

---

## 10. Consolidated retirement / deprecation register

Flag any of these found in the RG, with the deadline and migration path. Detection KQL is in [`resource-graph-queries.md`](./resource-graph-queries.md); cross-domain detail in the networking and other siblings.

| Resource / SKU | Deadline | Status / impact | Migration path |
|---|---|---|---|
| **Basic SKU public IP addresses** | **30 Sep 2025** (retired) | No new Basic IPs after 31 Mar 2025; existing Basic IPs unsupported | Migrate to **Standard SKU** public IPs |
| **Application Gateway v1** (`sku.tier` Standard / WAF v1) | **28 Apr 2026** | v1 resources stopped/deleted after the date | Migrate to **App Gateway v2** (Standard_v2 / WAF_v2) |
| **Basic VPN Gateway SKUs** | Phasing out | Legacy; avoid new long-term commitments | Migrate to current VpnGw1–5 / AZ SKUs |
| **Classic compute / classic resources** | Phased out | Excluded from reservation recommendations | Migrate to ARM (Resource Manager) resources |
| **Classic CDN profiles** | Phasing out | Legacy CDN | Migrate to Front Door Standard/Premium (Advisor `e6744163`) |
| **Cosmos DB MongoDB API < 4.2** | N/A (not a retirement, but inefficient) | Higher storage/query cost | Upgrade to 4.2 (Advisor `ceb9372d`) |

Detection example (Basic public IP + App Gateway v1):

```kql
Resources
| where resourceGroup =~ '$RG'
| where (type =~ 'microsoft.network/publicipaddresses' and tostring(sku.name) == 'Basic')
     or (type =~ 'microsoft.network/applicationgateways' and tostring(sku.tier) in ('Standard','WAF'))
| project name, type, sku=tostring(sku.name), tier=tostring(sku.tier), location
```

---

## Appendix: completeness reconciliation hooks (this file's tie-in)

Agent 5 owns the **enumerate → coverage-matrix → reconcile** gate. The cost-truth APIs above are what make the **generic fallback path** possible: for any ARM type with no specialized rule, pull its billed `EffectiveCost` (Section 2/3) and live unit price (Section 1), run a generic idle check via `az monitor metrics list-definitions`, and emit a "Generic analysis (no specialized rule)" row so nothing is silently dropped.

```bash
# Authoritative distinct-type set in the RG (completeness seed). $SUB_ID scopes to one subscription.
az graph query -q "Resources | where resourceGroup =~ '$RG' | distinct type" --subscriptions "$SUB_ID" --first 1000 --query "data[].type" -o tsv \
  | tr '[:upper:]' '[:lower:]' | sort -u > "$HOME/azure-cost-analysis/$RG-discovered-types.txt"
# Diff against the matrix keys (path resolved relative to the skill's references/ dir).
# In practice use scripts/reconcile.sh, which resolves matrix-keys.txt relative to its own location.
comm -23 "$HOME/azure-cost-analysis/$RG-discovered-types.txt" <(sort -u references/matrix-keys.txt)
```

```bash
# Generic idle-check fallback for an unknown resource
az monitor metrics list-definitions --resource "$RESOURCE_ID" --query '[].name.value' -o tsv
# When pulling actual metric values, pass metric names as SPACE-separated tokens, not one comma-joined string:
#   az monitor metrics list --resource "$RESOURCE_ID" --metric "Percentage CPU" "Network In Total" --interval PT1H
```

The run is **complete only when the gap set is empty**. See [`resource-coverage-matrix.md`](./resource-coverage-matrix.md) for the matrix structure and per-type analyzer assignment.

---

### Sources (verify current details against these)

- FinOps Framework & 2025 update, phases: finops.org/framework, /insights/2025-finops-framework, /framework/phases
- Microsoft FinOps guidance: learn.microsoft.com/cloud-computing/finops/framework
- Unit economics: learn.microsoft.com/.../finops/framework/quantify/unit-economics; finops.org/wg/introduction-cloud-unit-economics
- FOCUS: focus.finops.org/focus-specification; learn.microsoft.com/.../dataset-schema/cost-usage-details-focus
- WAF Cost Optimization checklist: learn.microsoft.com/.../well-architected/cost-optimization/checklist
- Retail Prices API (preview vs GA api-version, savingsPlan, case-sensitivity): learn.microsoft.com/.../cost-management/retail-prices/azure-retail-prices
- Cost Management automation / exports / Query API / Cost Details: learn.microsoft.com/.../cost-management-billing/costs/manage-automation, /tutorial-improved-exports, REST query/usage (2025-03-01), generate-cost-details-report
- Cost Management RBAC roles (Cost Management Reader): learn.microsoft.com/.../cost-management-billing/costs/assign-access-acm-data; API permissions: /automate/cost-management-api-permissions
- Budgets / alerts / anomaly: learn.microsoft.com/.../costs/cost-mgt-alerts-monitor-usage-spending; REST consumption/budgets
- Reservation & savings-plan recs: learn.microsoft.com/.../reservations/reserved-instance-purchase-recommendations, /savings-plan/purchase-recommendations, /savings-plan/decide-between-savings-plan-reservation; REST benefit-recommendations/list
- Reservation utilization alerts (80% default threshold): learn.microsoft.com/.../cost-management-billing/costs/reservation-utilization-alerts
- Carbon Optimization API (tenant-root endpoint, subscriptionList body) & permissions (Carbon Optimization Reader): learn.microsoft.com/.../azure/carbon-optimization/api-export-data, /azure/carbon-optimization/permissions; REST: learn.microsoft.com/.../rest/api/carbon/carbon-service
