# Commitment Discounts & Rate Optimization

The single reference for every **rate-optimization lever** in Azure: Reserved Instances (RI),
Azure Savings Plans, Azure Hybrid Benefit (AHB), Spot, and reservation-waste remediation.
These levers change the **unit rate** you pay for a resource you have already decided to keep
running — they are orthogonal to (and stack on top of) rightsizing, scheduling, and orphan
cleanup covered elsewhere.

**Cost methodology is LIVE-first.** Never hardcode a price.
- **Actual spend** comes from the Cost Management Query API (`type=ActualCost` and
  `type=AmortizedCost`).
- **Unit rates / discount deltas** come from the Azure Retail Prices API
  (`priceType=Consumption|Reservation|DevTestConsumption` plus the `savingsPlan[]` array in the
  `2023-01-01-preview` version).
- `references/pricing-reference.md` is an **offline fallback only**.

Every savings percentage below is **approximate** and illustrative; confirm exact deltas per
SKU/region/term against the live APIs.

Standard placeholders used throughout: `$RG` (resource group), `$SUB_ID` (subscription ID),
`$REGION` (ARM region, e.g. `eastus`). Assume `bash`.

This file covers only the **rate** lever (what you pay per unit). The orthogonal **shape** lever —
per-VM rightsizing, the Advisor P95-CPU shutdown/resize/B-series rules, and the CPU thresholds that
decide whether a VM should be reserved, resized, or turned off — lives in
[`references/resource-coverage-matrix.md`](./resource-coverage-matrix.md) (Agent 1 VM row) and the
runnable commands in [`references/azure-cli-commands.md`](./azure-cli-commands.md). Always settle the
shape first (rightsize/shutdown), **then** commit to a rate on the corrected footprint — committing
to an oversized VM just locks in the waste.

Cross-links:
- Compute resource discovery & rightsizing → see the Compute analyzer references.
- Per-VM rightsizing CPU thresholds (Advisor P95 shutdown/resize/B-series rules) →
  [`references/resource-coverage-matrix.md`](./resource-coverage-matrix.md) (Agent 1 VM row) and
  [`references/azure-cli-commands.md`](./azure-cli-commands.md). The rate (this file) and shape
  (those files) levers are complementary — rightsize before you reserve.
- FOCUS columns, Cost Management Query API limits, budgets/anomaly guardrails →
  [`references/finops-framework-and-tooling.md`](./finops-framework-and-tooling.md).
- Per-ARM-type coverage → [`references/resource-coverage-matrix.md`](./resource-coverage-matrix.md)
  and [`references/matrix-keys.txt`](./matrix-keys.txt).
- Live Retail Prices API and live actual-cost queries are also documented in
  [`references/pricing-reference.md`](./pricing-reference.md) (fallback) and the FinOps reference.

---

## 1. Decision tree: RI vs Savings Plan vs Spot vs AHB

Pick the lever by **workload shape**. The levers are not mutually exclusive — AHB stacks on top
of RI/Savings Plan, and RIs apply *before* Savings Plans in the discount-matching order.

```
Is the workload interruptible (batch, dev/test, stateless, CI, render)?
├─ YES → SPOT  (up to ~90% off, no SLA, 30s eviction notice; not on B-series/promo SKUs)
└─ NO  → Is it steady-state / always-on (>~60-70% of the month)?
         ├─ NO (bursty, scales to zero) → no commitment; use Consumption/serverless + autoscale
         └─ YES → Is the SKU/family/region stable over 30-90 days?
                  ├─ YES, single SKU/family, won't change → RESERVED INSTANCE
                  │        (highest depth: ~35% 1yr / ~55-72% 3yr; enable instance-size flexibility)
                  └─ NO, spend shifts across family/size/region/OS → COMPUTE SAVINGS PLAN
                           (fully flexible, lower ceiling ~up to 65%; commit a fixed $/hour)

   THEN, on top of RI / Savings Plan / on-demand, if you hold eligible licenses:
   Windows Server / SQL Server / RHEL / SLES with Software Assurance or subscription?
   └─ YES → AZURE HYBRID BENEFIT  (drops the OS/SQL software fee; stacks with RI)
```

Heuristics:

| Workload signal | Recommended lever |
|---|---|
| Always-on VM, same family for months | **RI** (size-locked or instance-size-flexible) |
| Mixed VM families/regions, fluctuating but steady total $/hr | **Compute Savings Plan** |
| Mixed but always-on **and** SQL/App Service heavy | Savings Plan covers compute breadth |
| Interruptible / fault-tolerant / can checkpoint | **Spot** |
| Windows/SQL/RHEL/SLES license already owned | **AHB** (layer onto whatever rate above) |
| Scales to zero, sporadic | No commitment (serverless Consumption / Flex Consumption) |

> RI matching order: **Reservations are applied before Savings Plans**. Buy RIs for the stable
> single-SKU core first, then a Savings Plan to mop up the flexible remainder, then layer AHB.

### 1.1 RI-coverage vs Savings-Plan breakpoint

RIs and Savings Plans are **layered, not either/or**. The breakpoint is set by how much of your
spend is a *flat, single-SKU 24x7 baseline* vs *variable / multi-family spend on top of it*.

- **Cover the stable 24x7 baseline with RIs** when one dominant SKU/family runs flat all month
  and the family/region won't change over the term. RIs buy the deepest discount (~55-72% at 3yr)
  but only for that locked footprint. Enable instance-size flexibility so size drift within the
  family doesn't strand the RI.
- **Use a Compute Savings Plan for everything above the baseline** — variable hours, multiple
  families/regions/OSes, or spend that migrates SKU over the term. The Savings Plan trades a few
  points of depth for full flexibility and auto-applies to whatever eligible compute is running.

Rough **coverage heuristic** (validate against your own `reservationRecommendations` /
`benefitRecommendations` net-savings — §2 — before buying):

| Signal from usage history | Lever | Target coverage |
|---|---|---|
| The "floor" of $/hr that is **never** undercut over a 30-90d window (single dominant family) | **RI** | ~the floor: aim to keep RI utilization ≥90% (cover ~60-80% of total committed-eligible spend with RIs **only** if that much is truly flat) |
| Spend **above** the floor that fluctuates or spans families/regions | **Compute Savings Plan** | a fixed $/hr at or just below the typical (not peak) sustained level above the RI floor |
| The top, spiky, infrequent peaks | **None (PAYG)** | leave uncommitted — a few hours of PAYG beats a 1-3yr commit on capacity you rarely run |

The combined RI + Savings-Plan commitment should sit **at or below the sustained-usage line, never
the peak** — over-committing converts savings into `UnusedReservation` / Savings-Plan overage waste
(§3). When in doubt, under-commit and add a second Savings Plan later; commitments only ever stack.

Reference: [decide-between-savings-plan-reservation](https://learn.microsoft.com/en-us/azure/cost-management-billing/savings-plan/decide-between-savings-plan-reservation).

---

## 2. Pulling recommendations (RI + Savings Plan)

### 2.1 Reserved Instance recommendations — `Microsoft.Consumption/reservationRecommendations`

The engine evaluates **7 / 30 / 60-day look-backs**, simulates purchase quantities to maximize
savings, and **excludes** already-owned reservations/savings plans and classic resources. Pull
both **Shared** (subscription-wide matching) and **Single** (single-subscription) scopes and
multiple look-backs, then compare projected savings.

```bash
# Shared scope, default look-back
az rest --method get --url \
  "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Consumption/reservationRecommendations?api-version=2024-08-01&\$filter=properties/scope eq 'Shared'" \
  -o json

# Single scope, explicit 30-day look-back (also try Last7Days / Last60Days)
az rest --method get --url \
  "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Consumption/reservationRecommendations?api-version=2024-08-01&\$filter=properties/scope eq 'Single' and properties/lookBackPeriod eq 'Last30Days'" \
  -o json
```

Key response fields: `recommendedQuantity`, `netSavings`, `costWithNoReservedInstances`,
`totalCostWithReservedInstances`, `firstUsageDate`, `term` (`P1Y`/`P3Y`), `lookBackPeriod`,
`instanceFlexibilityRatio`/`instanceFlexibilityGroup` (VM families), `scope`.

> **Advisor caveat:** Azure Advisor only surfaces **single-subscription, 3-year (1-year fallback)**
> reservation recs. For **Shared** and **resource-group** scope you must call this API or use the
> portal. Advisor explicitly excludes **classic** VMs from reservation recs.

### 2.2 Savings Plan recommendations — `Microsoft.CostManagement/benefitRecommendations`

Savings-plan recommendations use the **lower of the 3-day and 30-day** simulation to avoid
overcommitting from a stale/atypical usage window. Pull both terms (`P1Y`, `P3Y`).

```bash
# 3-year term, 30-day look-back
az rest --method get --url \
  "https://management.azure.com/providers/Microsoft.CostManagement/benefitRecommendations?api-version=2024-08-01&\$filter=properties/term eq 'P3Y' and properties/lookBackPeriod eq 'Last30Days'" \
  -o json

# 1-year term for comparison
az rest --method get --url \
  "https://management.azure.com/providers/Microsoft.CostManagement/benefitRecommendations?api-version=2024-08-01&\$filter=properties/term eq 'P1Y' and properties/lookBackPeriod eq 'Last30Days'" \
  -o json
```

Key response fields: `recommendedQuantity` / `commitmentAmount` (the fixed $/hour to commit),
`savingsAmount`, `savingsPercentage`, `coverage`, `overageCost`, `term`, `lookBackPeriod`,
`armSkuName`. Usage **beyond** the committed $/hour bills at on-demand (PAYG) rates.

> 3-day vs 30-day "lower-of" logic: if the 3-day window shows a spike, the engine will not let it
> inflate the commitment beyond what the 30-day baseline supports, and vice-versa. Validate the
> recommendation against your own Cost Management actuals before purchasing.

References:
[reserved-instance-purchase-recommendations](https://learn.microsoft.com/en-us/azure/cost-management-billing/reservations/reserved-instance-purchase-recommendations),
[savings-plan purchase-recommendations](https://learn.microsoft.com/en-us/azure/cost-management-billing/savings-plan/purchase-recommendations),
[benefit-recommendations API](https://learn.microsoft.com/en-us/rest/api/cost-management/benefit-recommendations/list).

---

## 3. Reservation utilization & waste

Buying a reservation is only half the job — an under-used reservation is **pure waste**
(the `UnusedReservation` charge type). Industry data cited in 2025 puts average enterprise
reservation waste near ~$180K/yr. **Utilization below ~90% over a sustained window (7+ days)
is the waste threshold to flag** (Advisor/portal alerting defaults often use 80% — flag at <90%
to be conservative, alert at <80% as a hard guardrail).

### 3.1 List reservations and daily utilization

```bash
# Enumerate reservation orders
az reservations reservation-order list -o json

# Daily utilization % for a given order over the last 30 days
az consumption reservation summary list \
  --reservation-order-id "$ORDER_ID" \
  --grain daily \
  --start-date "$(date -u -v-30d +%Y-%m-%d)" \
  --end-date   "$(date -u +%Y-%m-%d)" \
  -o json
# GNU/Linux equivalent for the start date:
#   --start-date "$(date -u -d '30 days ago' +%Y-%m-%d)"
```

`reservationSummaries` returns `usedHours`, `reservedHours`, `avgUtilizationPercentage`,
`minUtilizationPercentage`, `maxUtilizationPercentage`, `usedQuantity`, `reservedQuantity`.

### 3.2 Quantify unused spend via the amortized Cost Management query

`ChargeType = UnusedReservation` in an **AmortizedCost** query is the dollar value of the
reservation you paid for but did not consume.

```bash
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --body '{
    "type": "AmortizedCost",
    "timeframe": "MonthToDate",
    "dataset": {
      "granularity": "Daily",
      "aggregation": { "totalCost": { "name": "Cost", "function": "Sum" } },
      "grouping": [
        { "type": "Dimension", "name": "ChargeType" },
        { "type": "Dimension", "name": "ReservationName" }
      ]
    }
  }' -o json
```

Filter the result rows to `ChargeType == "UnusedReservation"`; non-zero daily values are wasted
committed spend attributable to a named reservation.

### 3.3 Remediation playbook for low utilization

| Cause | Fix |
|---|---|
| Reservation locked to one subscription that lost the workload | **Change scope to `Shared`** so it matches matching usage across the billing scope |
| RI size-locked but usage drifted to a different size in the same family | **Enable instance-size flexibility (`On`)** so one RI covers multiple sizes in the family (costs ~2-3% less depth than a size-locked RI but eliminates the mismatch) |
| Wrong SKU/family entirely | **Exchange** the reservation for the correct SKU (where still permitted), or **refund/trade-in** within policy limits |
| Workload retired | Refund (subject to the cancellation cap) or let it run to expiry and **do not auto-renew** |
| Expiry approaching | Decide renew vs. let-lapse based on *current* utilization; set **auto-renew** only if utilization is healthy |

Set **reservation utilization alerts** (portal: Reservations → utilization alert rule, e.g. alert
when avg utilization < 80% over the period). Track **expiring** reservations and the
**auto-renew** flag — an auto-renew on a no-longer-needed reservation silently re-commits spend.

References:
[reservation-utilization](https://learn.microsoft.com/en-us/azure/cost-management-billing/reservations/reservation-utilization),
[troubleshoot-reservation-utilization](https://learn.microsoft.com/en-us/azure/cost-management-billing/reservations/troubleshoot-reservation-utilization),
[reservation-utilization-alerts](https://learn.microsoft.com/en-us/azure/cost-management-billing/costs/reservation-utilization-alerts).

---

## 4. Azure Hybrid Benefit (AHB) detection

AHB lets you apply licenses you already own (Windows Server / SQL Server via Software Assurance or
subscription; RHEL/SLES via cloud-access "BYOS") to drop the **software fee** portion of the bill.
It **stacks** on top of RI/Savings Plan rates.

> **Always confirm the org actually holds the underlying license entitlement (Software Assurance /
> RHEL Cloud Access / SLES subscription) before recommending AHB.** AHB only changes the billing
> flag; it assumes you are license-compliant.

### 4.1 VM detection (`licenseType`)

- **Windows VM with empty/null `licenseType` = AHB candidate** (currently paying full PAYG Windows
  software fee).
- **RHEL/SLES VM with a PAYG license type** (`RHEL_BASE`, `RHEL_EUS`, `RHEL_SAPAPPS`,
  `RHEL_SAPHA`, `RHEL_BASESAPAPPS`, `RHEL_BASESAPHA`, `SLES`, `SLES_SAP`, `SLES_HPC`, …)
  **= BYOS candidate**.

```kql
// Windows VMs NOT using AHB (licenseType not set to Windows_Server)
Resources
| where type =~ 'microsoft.compute/virtualmachines'
| where resourceGroup =~ '$RG'
| where properties.storageProfile.osDisk.osType =~ 'Windows'
| extend lic = tostring(properties.licenseType)
| where isempty(lic) or lic !~ 'Windows_Server'
| project name, vmSize=tostring(properties.hardwareProfile.vmSize), licenseType=lic, location
```

```kql
// RHEL/SLES VMs on PAYG software (BYOS / AHB-for-Linux candidates)
Resources
| where type =~ 'microsoft.compute/virtualmachines'
| where resourceGroup =~ '$RG'
| extend lic = tostring(properties.licenseType)
| where lic in ('RHEL_BASE','RHEL_EUS','RHEL_SAPAPPS','RHEL_SAPHA','RHEL_BASESAPAPPS','RHEL_BASESAPHA','SLES','SLES_SAP','SLES_HPC')
| project name, licenseType=lic, vmSize=tostring(properties.hardwareProfile.vmSize), location
```

Per-VM check via CLI:

```bash
az vm get-instance-view -g "$RG" -n "$VM" --query licenseType -o tsv
# empty on Windows  -> AHB candidate
# RHEL_*/SLES (non-BYOS) -> BYOS candidate
```

### 4.2 Apply AHB to VMs

```bash
# Windows Server AHB
az vm update -g "$RG" -n "$VM" --license-type Windows_Server

# RHEL BYOS (requires Red Hat Cloud Access registration)
az vm update -g "$RG" -n "$VM" --license-type RHEL_BYOS

# SLES BYOS
az vm update -g "$RG" -n "$VM" --license-type SLES_BYOS

# Bulk-apply across every RHEL VM in the RG from an ID list
az vm update -g "$RG" --license-type RHEL_BYOS \
  --ids $(az vm list -g "$RG" --query "[].id" -o tsv)
```

To **remove** AHB (revert to PAYG) set `--license-type None`.

### 4.3 SQL Database / Managed Instance AHB

SQL DB and SQL MI expose AHB through the **license type** on the database/instance (vCore-based
purchasing model only). `LicenseIncluded` = paying the SQL license premium; `BasePrice` /
`Base Price` (AHB) = bringing your own SQL Server license.

```bash
# SQL Managed Instance -> AHB
az sql mi update -g "$RG" -n "$SQLMI" --license-type BasePrice

# Single SQL Database (vCore model) -> AHB
az sql db update -g "$RG" -s "$SQLSERVER" -n "$SQLDB" --license-type BasePrice

# Elastic pool -> AHB
az sql elastic-pool update -g "$RG" -s "$SQLSERVER" -n "$POOL" --license-type BasePrice
```

```kql
// SQL MIs still paying the SQL license premium (LicenseIncluded)
Resources
| where type =~ 'microsoft.sql/managedinstances'
| where resourceGroup =~ '$RG'
| extend lic = tostring(properties.licenseType)
| where lic =~ 'LicenseIncluded'
| project name, sku=tostring(sku.name), vCores=toint(properties.vCores), licenseType=lic, location
```

### 4.4 Approximate AHB savings (confirm live)

| Resource | Approx. AHB savings | Notes |
|---|---|---|
| Windows Server VM | **~36-49%** off the VM cost | Drops the Windows software fee only |
| Windows + 3yr RI combined | up to **~85%** | AHB stacks on the reserved rate |
| Linux RHEL/SLES BYOS + 3yr RI | up to **~76%** | e.g. D2s v5 East US, Sept-2024 illustrative figure |
| SQL Server (DB / MI / pool) | **~avg 29%**, up to **~55%** | vCore model only |

> These are illustrative. Resolve the exact per-SKU delta by comparing the Retail Prices API
> meter **with** vs **without** the software-fee meter for the region (see §6).

References:
[Azure Hybrid Benefit (Linux)](https://learn.microsoft.com/en-us/azure/virtual-machines/linux/azure-hybrid-benefit-linux),
[Hybrid Benefit offer](https://azure.microsoft.com/en-us/pricing/offers/hybrid-benefit).

---

## 5. Spot playbook

Spot VMs run on Azure's spare capacity at a **variable price up to ~90% below PAYG** (capped at the
standard PAYG price). There is **no SLA**; Azure can evict with a **30-second notice** delivered via
**Scheduled Events** when it needs the capacity back (or, if you cap price, when the spot price
exceeds your max).

**Constraints:** **B-series and promo (`_Promo`) SKUs are NOT spot-eligible.** Spot has a
**separate quota pool**. AKS **system** node pools cannot be Spot (only **user** node pools).

### 5.1 Find the cheapest SKU/region with the lowest eviction rate (`SpotResources` ARG)

Query the live spot price history and the 28-day eviction rate, then pick the SKU/region that
minimizes both. These two tables live in the **`SpotResources`** Resource Graph table (not
`Resources`).

```kql
// Live latest Spot price per SKU/region/OS (skuspotpricehistory)
SpotResources
| where type =~ 'microsoft.compute/skuspotpricehistory/ostype/location'
| where sku.name in~ ('standard_d4s_v5','standard_d8s_v5')
| where properties.osType =~ 'linux'
| where location in~ ('eastus','westus2')
| project skuName=tostring(sku.name), location,
          latestSpotPriceUSD=todouble(properties.spotPrices[0].priceUSD)
| order by latestSpotPriceUSD asc
```

```kql
// 28-day eviction rate per SKU/region (skuspotevictionrate) — pair with the price query above
SpotResources
| where type =~ 'microsoft.compute/skuspotevictionrate/location'
| where sku.name in~ ('standard_d4s_v5','standard_d8s_v5')
| where location in~ ('eastus','westus2')
| project skuName=tostring(sku.name), location,
          evictionRate=tostring(properties.evictionRate)
```

Eviction-rate buckets are reported as ranges (e.g. `0-5`, `5-10`, `10-15`, `15-20`, `20+` %) over
the trailing 28 days. Prefer the lowest bucket your SLA tolerance allows.

**Eviction-bucket → required handling.** Map the 28-day bucket to how much checkpoint/architecture
work the workload must absorb before it is safe to run on Spot:

| 28-day eviction bucket | Risk | Required handling |
|---|---|---|
| **`0-5`** | Low | Minimal — handle the 30s Scheduled-Event eviction notice (drain/flush) but no persistent checkpointing needed; safe for most batch/stateless jobs |
| **`5-10` / `10-15` / `15-20`** | Medium | **Checkpoint + retry**: persist progress to durable storage (Blob/queue) on the eviction signal and resume on the next node; idempotent work units; use `--eviction-policy Delete` for stateless so evicted disks don't keep billing |
| **`20+`** | High | **Avoid, or diversify**: spread across multiple SKUs/families and zones/regions (e.g. VMSS with several Spot SKUs, or AKS Spot pool + on-demand fallback) so a single SKU's eviction storm can't drain capacity; keep an on-demand/standard baseline for anything latency-sensitive |

If the workload cannot checkpoint and the only acceptable SKU sits in a high bucket, it is not a
Spot candidate — fall back to the rate-vs-shape levers below (RI/Savings Plan on a standard-priority
baseline).

### 5.2 Find standard-priority workloads to migrate to Spot

```kql
// VMSS running standard (non-Spot) priority — Spot candidates
Resources
| where type =~ 'microsoft.compute/virtualmachinescalesets'
| where resourceGroup =~ '$RG'
| extend priority = tostring(properties.virtualMachineProfile.priority)
| where isempty(priority) or priority !~ 'Spot'
| project name, capacity=toint(sku.capacity), sku=tostring(sku.name), priority, location
```

### 5.3 Create / configure Spot

```bash
# Spot VM: Delete eviction policy avoids disk charges on eviction; max-price -1 = never evicted on price
az vm create ... --priority Spot --eviction-policy Delete --max-price -1

# Spot VMSS
az vmss create ... --priority Spot --eviction-policy Delete --max-price -1

# AKS Spot USER node pool (system pool cannot be Spot)
az aks nodepool add -g "$RG" --cluster-name "$AKS" -n spotpool \
  --priority Spot --eviction-policy Delete --spot-max-price -1 \
  --enable-cluster-autoscaler --min-count 0 --max-count 10
```

**Eviction policy choice:**

| Policy | Behavior | When to use |
|---|---|---|
| `Delete` | VM + its disks deleted on eviction | **Stateless** — avoids paying for orphaned disks after eviction |
| `Deallocate` | VM deallocated, can be restarted later; **disks keep billing** | Redeployable workloads that must resume on the same disk |

**`--max-price -1`** means "pay up to the standard PAYG price" — you are **only** ever evicted for
**capacity**, never for price. A positive cap (e.g. `--max-price 0.05`) also evicts when the spot
price rises above the cap.

> **Azure Batch retirement:** low-priority VMs were **retired 30 September 2025**. Migrate Batch
> pools (`targetLowPriorityNodes > 0`) to **Spot** pools and set autoscale to zero idle nodes.

References:
[Spot VMs](https://learn.microsoft.com/en-us/azure/virtual-machines/spot-vms),
[Spot eviction](https://learn.microsoft.com/en-us/azure/architecture/guide/spot/spot-eviction),
[AKS Spot node pool](https://learn.microsoft.com/en-us/azure/aks/spot-node-pool),
[Batch Spot VMs](https://learn.microsoft.com/en-us/azure/batch/batch-spot-vms).

---

## 6. Savings-range table (confirm every number live)

All percentages are **approximate** and illustrative. The authoritative source for the exact delta
is the **Azure Retail Prices API** (compare `priceType=Consumption` against `Reservation` rows and
the `savingsPlan[]` array) and the **Cost Management** ActualCost/AmortizedCost actuals. **Do not
hardcode these into a report.**

| Lever | 1-year (approx.) | 3-year (approx.) | Flexibility | Notes |
|---|---|---|---|---|
| **Reserved Instance** | ~**35%** (VM); up to ~40-65% across services | ~**55-72%** | Low — SKU/family-locked (instance-size flexibility softens this) | Highest depth; applies **before** Savings Plans |
| **Compute Savings Plan** | up to ~**65%** (commonly ~11-30%) | up to ~**65%** (commonly ~28%) | High — any family/size/region/OS | Commit a fixed $/hour; overage at PAYG |
| **Azure Hybrid Benefit (Windows)** | ~**36-49%** | stacks with RI (up to ~**85%** combined) | n/a (license-based) | Drops Windows software fee |
| **Azure Hybrid Benefit (Linux RHEL/SLES)** | — | up to ~**76%** combined with 3yr RI | n/a | BYOS; requires cloud-access entitlement |
| **Azure Hybrid Benefit (SQL)** | ~avg **29%** | up to ~**55%** | n/a | vCore model only |
| **Spot** | up to ~**90%** off PAYG | — | n/a | Variable, no SLA, 30s eviction; not B-series/promo |

Confirm via the live API:

```bash
# All four price types for one SKU in one region (Consumption + Reservation rows + savingsPlan[])
curl -s "https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&\$filter=serviceName eq 'Virtual Machines' and armRegionName eq '$REGION' and armSkuName eq 'Standard_D4s_v5'" \
  | jq '.Items[] | {sku:.armSkuName, type:.type, term:.reservationTerm, price:.retailPrice, savingsPlan:.savingsPlan}'

# Just Reservation rows
curl -s "https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&\$filter=armRegionName eq '$REGION' and armSkuName eq 'Standard_D4s_v5' and priceType eq 'Reservation'" \
  | jq '.Items[] | {meterName, reservationTerm, retailPrice, unitOfMeasure}'
```

> **Retail Prices API notes:** free + unauthenticated; **filter values are CASE-SENSITIVE** in
> `2023-01-01-preview` (`'Virtual Machines'`, not `'virtual machines'`); the `savingsPlan[]` array
> is **only** returned by the preview version; paginate via `NextPageLink` (1000 rows/page); all
> rates are USD (non-USD via `currencyCode=` is reference-only). See
> [Azure Retail Prices API](https://learn.microsoft.com/en-us/rest/api/cost-management/retail-prices/azure-retail-prices)
> and [`references/pricing-reference.md`](./pricing-reference.md).

---

## 7. Per-service reserved-capacity applicability

Reservations and Savings Plans cover different services through different mechanisms. Pull
recommendations per `resourceType` from `Microsoft.Consumption/reservationRecommendations` (§2.1),
then verify the live reserved rate via the Retail Prices API (`priceType=Reservation`).

| Service | ARM type | Commitment available | Mechanism / notes |
|---|---|---|---|
| **Virtual Machines** | `microsoft.compute/virtualmachines` | RI (1/3yr) + **Compute Savings Plan** + AHB | Enable **instance-size flexibility**; Savings Plan spans families |
| **VM Scale Sets** | `microsoft.compute/virtualmachinescalesets` | RI + Savings Plan + AHB (on the always-on baseline) | Cover the min/baseline capacity; Spot the burst tier |
| **AKS** | `microsoft.containerservice/managedclusters` | RI / Savings Plan / AHB **via the node VMs** | No commitment on the control-plane tier; reserve/AHB the underlying node-pool VM SKUs |
| **SQL Database** | `microsoft.sql/servers/databases` | **Reserved vCores** (vCore model) + AHB | DTU model not reservable; AHB = `BasePrice` license type |
| **SQL Managed Instance** | `microsoft.sql/managedinstances` | Reserved vCores + AHB | AHB up to ~55% |
| **Azure Database for PostgreSQL** | `microsoft.dbforpostgresql/flexibleservers` | **Reserved compute** (1/3yr) | Flexible Server compute tiers |
| **Azure Database for MySQL** | `microsoft.dbformysql/flexibleservers` | **Reserved compute** (1/3yr) | Flexible Server compute tiers |
| **Cosmos DB** | `microsoft.documentdb/databaseaccounts` | **Reserved capacity** (RU/s; provisioned-throughput) | New 100 RU/s tiers; Advisor rec `a205074f`; not for serverless |
| **Azure Cache for Redis** | `microsoft.cache/redis`, `microsoft.cache/redisenterprise` | **Reserved capacity** (1/3yr) | Per cache tier/size |
| **Storage / Blob** | `microsoft.storage/storageaccounts` | **Reserved capacity** (Block Blob & ADLS Gen2, 100 TB / 1 PB units) | Hot/Cool/Archive; per redundancy |
| **Managed Disks** | `microsoft.compute/disks` | **Reserved capacity** (Premium SSD) | Steady premium SSD footprint |
| **App Service** | `microsoft.web/serverfarms` | RI + Savings Plan — **Premium v3 (P0v3/Pv3/Pmv3) & Isolated v2 ONLY** | **Not** on Basic/Standard; up to ~55% off; Linux ~20% cheaper than Windows |
| **Azure NetApp Files** | `microsoft.netapp/netappaccounts` | **Reserved capacity** (TiB, per service level) | Capacity-pool commitment |
| **Backup storage** | `microsoft.recoveryservices/vaults` | **Reserved capacity** (Backup Storage) | Right-size GRS→LRS first; see backup analyzer |
| **Azure Data Explorer (ADX)** | `microsoft.kusto/clusters` | **Reserved capacity** (markup units) + autoscale | Reserve steady clusters; enable Optimized Autoscale |
| **Synapse Analytics** | `microsoft.synapse/workspaces` | **Reserved** (dedicated SQL pool DWU / pre-purchase) | Auto-pause/auto-scale Spark first |
| **Azure OpenAI** | `microsoft.cognitiveservices/accounts` (+ `/deployments`) | **PTU reservation** (Provisioned Throughput Units) | Reserve steady PTU; Advisor rec `dadc1876` |
| **Cognitive Services** | `microsoft.cognitiveservices/accounts` | **Commitment tiers** (not classic reservations) | Vision/Speech/Language/Translator/Document Intelligence; Advisor commitment-tier recs |

For the AI/ML and Cognitive Services commitment-tier and OpenAI PTU detail, see
[`references/ai-ml-integration-cost-analysis.md`](./ai-ml-integration-cost-analysis.md). For data
& storage reserved capacity (SQL, Cosmos, Redis, Storage, Disks, NetApp, Backup) detail, see the
data/storage analyzer reference. For networking, see
[`references/networking-cost-analysis.md`](./networking-cost-analysis.md).

> **Not reservable / no commitment:** serverless and consumption tiers (Cosmos serverless,
> SQL serverless DTU, Functions Consumption/Flex Consumption, Container Apps Consumption,
> Logic Apps Consumption), and **classic** resources (explicitly excluded from reservation recs).
> For these, the rate levers are rightsizing, scale-to-zero, and Spot (where applicable).

---

## 8. End-to-end workflow (what the analyzer runs)

1. **Discover** steady-state vs interruptible vs bursty workloads (compute analyzer inventory).
2. **Pull recommendations:** RI (`reservationRecommendations`, Shared + Single, 7/30/60d) and
   Savings Plan (`benefitRecommendations`, P1Y + P3Y) — §2.
3. **Pull existing commitments + utilization** (`reservation-order list`,
   `reservation summary list`) and the `UnusedReservation` amortized query — §3. Flag <90%.
4. **Detect AHB gaps** (Windows empty `licenseType`, RHEL/SLES PAYG, SQL `LicenseIncluded`) — §4.
5. **Spot candidates:** standard-priority interruptible workloads + `SpotResources` price/eviction
   lookup — §5.
6. **Confirm every rate live** via the Retail Prices API and validate projected savings against
   Cost Management AmortizedCost — §6.
7. **Emit recommendations** ordered by net savings, noting term, scope, instance-size-flexibility,
   and any retirement deadline (Batch low-priority retired 30 Sep 2025; classic excluded).

All commitment-discount findings must reconcile against
[`references/resource-coverage-matrix.md`](./resource-coverage-matrix.md) so no reservable service
is silently skipped.
