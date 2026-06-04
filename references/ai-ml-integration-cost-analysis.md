# AI/ML, Integration & Data-Engineering Cost Analysis

Deep playbook for the **Observability, Security, Integration & AI/ML** analysis agent (agent 4) and shared by the **FinOps / Cost Truth & Completeness** agent (agent 5). Covers Azure OpenAI / Cognitive Services, Log Analytics, Application Insights, Microsoft Sentinel, Azure Monitor Alerts, Key Vault / Managed HSM, Azure Container Registry, the integration tiers (APIM, Service Bus, Event Hubs, Event Grid, Logic Apps), and the data/AI platforms (Data Factory, Synapse, Databricks, Azure ML, AI Search, SignalR).

> **Cost methodology is LIVE-first.** Every dollar figure below is **approximate** (USD, East US, pay-as-you-go, early/mid-2026) and is for *triage and ranking only*. The single source of truth is:
> - **Actual / amortized spend** -> Cost Management Query API (`ActualCost` + `AmortizedCost`), see [`finops-framework-and-tooling.md`](finops-framework-and-tooling.md).
> - **Unit rates** -> Azure Retail Prices API `https://prices.azure.com/api/retail/prices`.
> - Offline fallback only -> [`pricing-reference.md`](pricing-reference.md).
> Never quote a number from this file to the user without re-confirming it against live data. Azure pricing is regional and changes frequently.

**Standard placeholders** used throughout (bash): `$RG` (resource group), `$SUB_ID` (subscription id), plus per-resource names noted inline.

**Cross-links:** completeness backbone -> [`resource-coverage-matrix.md`](resource-coverage-matrix.md) and [`matrix-keys.txt`](matrix-keys.txt); commitments/reservations -> [`commitment-discounts.md`](commitment-discounts.md); egress/private-endpoint costs that touch these services -> [`networking-cost-analysis.md`](networking-cost-analysis.md); reconciliation & Advisor -> [`finops-framework-and-tooling.md`](finops-framework-and-tooling.md).

---

## 0) Domain enumeration & completeness guard (run FIRST)

Enumerate every ARM type this playbook owns so nothing is silently dropped. Each type returned here MUST appear in the coverage matrix with a verdict (optimization found, or explicit "no cost lever").

```bash
az graph query -q "Resources
| where resourceGroup =~ '$RG'
| where type in~ (
    'microsoft.operationalinsights/workspaces',
    'microsoft.insights/components',
    'microsoft.insights/scheduledqueryrules',
    'microsoft.insights/metricalerts',
    'microsoft.insights/activitylogalerts',
    'microsoft.insights/actiongroups',
    'microsoft.operationsmanagement/solutions',
    'microsoft.keyvault/vaults',
    'microsoft.keyvault/managedhsms',
    'microsoft.containerregistry/registries',
    'microsoft.apimanagement/service',
    'microsoft.servicebus/namespaces',
    'microsoft.eventhub/namespaces',
    'microsoft.eventgrid/topics',
    'microsoft.eventgrid/systemtopics',
    'microsoft.eventgrid/namespaces',
    'microsoft.logic/workflows',
    'microsoft.datafactory/factories',
    'microsoft.synapse/workspaces',
    'microsoft.databricks/workspaces',
    'microsoft.machinelearningservices/workspaces',
    'microsoft.cognitiveservices/accounts',
    'microsoft.search/searchservices',
    'microsoft.signalrservice/signalr',
    'microsoft.signalrservice/webpubsub',
    'microsoft.web/staticsites')
| extend skuName=tostring(sku.name), skuTier=tostring(sku.tier)
| project name, type, skuName, skuTier, location, tags
| order by type asc" --output json
```

Belt-and-suspenders "startswith" sweep (catches child resources and provider variants not in the exact list above):

```kql
Resources
| where resourceGroup =~ '$RG'
| where type startswith 'microsoft.operationalinsights'
    or type startswith 'microsoft.insights'
    or type startswith 'microsoft.securityinsights'
    or type startswith 'microsoft.operationsmanagement'
    or type startswith 'microsoft.keyvault'
    or type startswith 'microsoft.containerregistry'
    or type startswith 'microsoft.apimanagement'
    or type startswith 'microsoft.servicebus'
    or type startswith 'microsoft.eventhub'
    or type startswith 'microsoft.eventgrid'
    or type startswith 'microsoft.logic'
    or type startswith 'microsoft.datafactory'
    or type startswith 'microsoft.synapse'
    or type startswith 'microsoft.databricks'
    or type startswith 'microsoft.machinelearningservices'
    or type startswith 'microsoft.cognitiveservices'
    or type startswith 'microsoft.search'
    or type startswith 'microsoft.signalrservice'
    or type startswith 'microsoft.web/staticsites'
| summarize Count=count() by type
| order by Count desc
```

---

## 1) Azure OpenAI / Cognitive Services (Foundry & AI Services)

ARM types: `Microsoft.CognitiveServices/accounts` + child `Microsoft.CognitiveServices/accounts/deployments`. `kind` distinguishes the service: `OpenAI`, `AIServices` (Foundry multi-service), `CognitiveServices`, `SpeechServices`, `ComputerVision`, `TextTranslation`, `FormRecognizer`, etc.

### Why this is usually the #1 hidden line item

A single **idle Provisioned (PTU) deployment bills hourly REGARDLESS of traffic**. GPT-4o monthly reservation is **~$260/PTU/month** (approximate) -> a stale 25-PTU deployment is **~$6,500/mo of pure waste**. PAYG deployments (token-billed) scale to zero, so a forgotten PAYG deployment costs nothing — but a forgotten Provisioned one does not.

### Deployment types: PAYG (scale-to-zero) vs Provisioned (fixed hourly PTU)

| `sku.name` | Billing model | Idle cost | Use when |
|---|---|---|---|
| `Standard` | Per-token PAYG, regional | $0 idle | Single-region dev/low volume |
| `GlobalStandard` | Per-token PAYG, global routing | $0 idle | Spiky / unpredictable volume (default for most) |
| `DataZoneStandard` | Per-token PAYG, data-residency zone (EU/US) | $0 idle | PAYG with data-residency requirement |
| `ProvisionedManaged` | Hourly per **PTU**, regional | **Full hourly** | High steady throughput, regional residency |
| `GlobalProvisionedManaged` | Hourly per **PTU**, global | **Full hourly** | High steady throughput, latency-sensitive |
| `DataZoneProvisionedManaged` | Hourly per **PTU**, data zone | **Full hourly** | High steady throughput + data zone residency |

Anything whose `sku.name` contains `Provisioned` bills continuously. Treat those as the priority audit target.

### Enumerate accounts + deployments

```bash
# Accounts
az cognitiveservices account list --resource-group "$RG" \
  --query "[].{name:name, kind:kind, sku:sku.name, location:location}" --output table

# Deployments per account (flag PTU/Provisioned + capacity)
for a in $(az cognitiveservices account list -g "$RG" --query "[].name" -o tsv); do
  echo "== $a =="
  az cognitiveservices account deployment list --name "$a" --resource-group "$RG" \
    --query "[].{deployment:name, model:properties.model.name, version:properties.model.version, sku:sku.name, capacityPTU:sku.capacity}" \
    --output table
done
```

Resource Graph equivalent (flags Provisioned in one pass):

```kql
resources
| where type =~ 'microsoft.cognitiveservices/accounts/deployments'
| where resourceGroup =~ '$RG'
| extend skuName = tostring(sku.name), capacity = toint(sku.capacity), model = tostring(properties.model.name)
| project account=tostring(split(id,'/')[8]), deployment=name, model, skuName, capacityPTU=capacity,
          isProvisioned = (skuName has 'Provisioned')
| order by isProvisioned desc
```

### Detect zero-traffic PTU deployments (the money shot)

A Provisioned deployment with ~zero `ProcessedPromptTokens` / `GeneratedTokens` over 30 days is billing in full for nothing. Pull metrics per account (metrics are emitted at the account scope; split by deployment dimension where available):

```bash
# macOS (BSD date)
START=$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ)
END=$(date -u +%Y-%m-%dT%H:%M:%SZ)
# GNU/Linux equivalent:
# START=$(date -u -d '30 days ago' +%Y-%m-%dT%H:%M:%SZ)
# END=$(date -u +%Y-%m-%dT%H:%M:%SZ)

# --metric takes SPACE-separated metric-name tokens (NOT one comma-joined string)
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CognitiveServices/accounts/$AOAI" \
  --metric ProcessedPromptTokens GeneratedTokens "Provisioned-managed Utilization V2" \
  --interval P1D --start-time "$START" --end-time "$END" --output json
```

> **Metric-name note (verify live):** `ProcessedPromptTokens` and `GeneratedTokens` are the token-volume metrics for idle detection. The provisioned-utilization metric is currently named **`Provisioned-managed Utilization V2`** (the older `ProvisionedUtilization` / `Provisioned-managed Utilization` names are deprecated). If `az monitor metrics list-definitions --resource <account-id>` does not list the V2 name in your region, fall back to the name it reports. Azure Monitor has 30 s–15 min ingestion latency, so use a wide `--interval P1D` window.

Interpretation:
- `ProcessedPromptTokens` + `GeneratedTokens` near 0 across the window on a `*Provisioned*` deployment -> **delete or convert to GlobalStandard PAYG**.
- `Provisioned-managed Utilization V2` consistently low (e.g. <20%) -> deployment is **over-provisioned**; cut PTU capacity.
- `Provisioned-managed Utilization V2` consistently high with 429/throttling -> *not* a savings target; it is correctly sized (note for the report so it is not misflagged).

### Optimization tactics

1. **Delete idle/stale Provisioned deployments.**
   ```bash
   az cognitiveservices account deployment delete \
     --name "$AOAI" --resource-group "$RG" --deployment-name "$DEPLOYMENT"
   ```
   Saves the full hourly PTU charge (~$260/PTU/mo GPT-4o, approximate).
2. **Convert spiky/low-volume workloads to `GlobalStandard` PAYG** so they scale to zero between bursts.
3. **Reserve steady high-volume PTU** via a **PTU reservation**: 1-year ~**70% off** on-demand hourly, ~**15% off** the monthly reservation rate (approximate). See [`commitment-discounts.md`](commitment-discounts.md) for the reservation purchase/scope/utilization workflow — reservations are a FinOps-agent (agent 5) concern, so flag the candidate and hand off.
4. **Remove obsolete model-version deployments** (old GPT-3.5/4 versions left behind after upgrades) — each Provisioned one still bills.
5. **Right-size Cognitive Services commitment tiers** (Speech / Vision / Translator). Commitment tiers (e.g. Speech `2,000 / 10,000 / 50,000` hours/month) bill the **committed amount even if underused**. Compare committed volume to actual usage; drop or downsize over-committed tiers. Check the account's commitment plan:
   ```bash
   az cognitiveservices commitment-plan list --name "$ACCT" --resource-group "$RG" --output table
   ```

### Pricing notes (approximate — verify live)

- PAYG (`GlobalStandard`/`DataZoneStandard`/`Standard`): per **input/output token**, scales to zero. Rates vary widely by model — pull from Retail Prices API (`serviceName eq 'Cognitive Services'`).
- Provisioned: hourly per **PTU**; GPT-4o monthly reservation ~**$260/PTU/mo** (approx).
- Speech/Vision/Translator commitment tiers bill the committed block regardless of usage.

---

## 2) Log Analytics deep economics

ARM type: `Microsoft.OperationalInsights/workspaces`. Ingestion is almost always the dominant Azure Monitor cost. Four highest-leverage levers, in order: **commitment tiers, table plans (Basic/Auxiliary), per-table retention, DCR ingestion-time transformations.**

### Read workspace SKU, retention, daily cap, and table plans

```bash
az monitor log-analytics workspace show --resource-group "$RG" --workspace-name "$WS" \
  --query "{sku:sku.name, retentionDays:retentionInDays, dailyCapGb:workspaceCapping.dailyQuotaGb, capState:workspaceCapping.dataIngestionStatus}" \
  --output json

# Per-table plan + interactive vs total (long-term) retention
az monitor log-analytics workspace table list --resource-group "$RG" --workspace-name "$WS" \
  --query "[].{table:name, plan:plan, retention:retentionInDays, totalRetention:totalRetentionInDays}" \
  --output table
```

### Top tables by billed GB (the core ingestion-reduction query)

You need the **workspace GUID** (`customerId`), not the name, for the query endpoint:

```bash
WS_GUID=$(az monitor log-analytics workspace show -g "$RG" -n "$WS" --query customerId -o tsv)

az monitor log-analytics query --workspace "$WS_GUID" --analytics-query \
"Usage | where TimeGenerated > ago(30d) | where IsBillable == true | summarize BillableGB = sum(Quantity)/1000 by DataType | sort by BillableGB desc" \
  --output table
```

```kql
// 30-day billed GB by table + average GB/day (drives commitment-tier sizing)
Usage
| where TimeGenerated > ago(30d)
| where IsBillable == true
| summarize BillableGB = round(sum(Quantity)/1000, 2) by DataType
| extend AvgGBPerDay = round(BillableGB/30, 2)
| sort by BillableGB desc
```

### Lever A — Commitment (capacity reservation) tiers > 100 GB/day

If a workspace ingests **>100 GB/day**, a commitment tier saves **up to ~30%** vs PAYG (approximate). Tiers: 100 / 200 / 300 / 400 / 500 / 1000 / 2000 / 5000 GB/day. The portal's **Usage and estimated costs** page shows the optimal tier directly; reproduce the decision by comparing the 30-day avg GB/day above to the tier breakpoints.

```bash
az monitor log-analytics workspace update --resource-group "$RG" --workspace-name "$WS" \
  --sku CapacityReservation --sku-capacity 100   # capacity = committed GB/day
```

### Lever B — Basic / Auxiliary table plans for noisy tables

Move high-volume tables you rarely query interactively and do not alert on to a cheaper plan:

| Plan | Ingest (approx) | Query cost | Notes |
|---|---|---|---|
| Analytics | ~$2.76/GB | included | Full KQL, alerts, default |
| **Basic** | ~$0.65/GB (~4x cheaper) | ~$0.006/GB scanned | Limited KQL, no alerts on table; good for ContainerLogV2, AppTraces, AzureDiagnostics, Syslog |
| **Auxiliary** | ~$0.15/GB | ~$0.005/GB scanned + LT retention $0.02/GB/mo | Cheapest; verbose/compliance logs; GA 1 Apr 2025 |

```bash
az monitor log-analytics workspace table update \
  --resource-group "$RG" --workspace-name "$WS" --name ContainerLogV2 --plan Basic
```

Advisor surfaces *"Consider configuring the cost effective Basic logs plan on selected tables"* for tables >1 GB/mo — agent 5 reconciles Advisor; cross-link [`finops-framework-and-tooling.md`](finops-framework-and-tooling.md).

### Lever C — Per-table interactive vs long-term (total) retention

- First **31 days** interactive retention is free. Beyond that ~**$0.10/GB/mo** (approx).
- Set **interactive retention low** and push compliance data to **long-term / total retention** (up to **12 years**) at a fraction of interactive cost.

```bash
az monitor log-analytics workspace table update \
  --resource-group "$RG" --workspace-name "$WS" --name "$TABLE" \
  --retention-time 30 --total-retention-time 730   # 30d interactive, 2y total
```

### Lever D — DCR / workspace ingestion-time transformations

Diagnostic settings cannot filter granularly, so use a **Data Collection Rule (or workspace) transformation** to drop rows/columns *before* billing.

```bash
# Set a transformKql on a DCR (drops verbose rows + an unneeded column)
az monitor data-collection rule update --name "$DCR" --resource-group "$RG" \
  --transform-kql "source | where Level != 'Verbose' | project-away UnneededColumn"
```

> **50% floor caveat:** if a transformation filters **more than 50%** of incoming data, you are still billed for the filtered volume **above the 50% mark** (data-processing charge). Aggressive drops are fine, but the savings curve flattens past 50%.

### Free-to-ingest tables (do not flag as waste)

`AzureActivity`, `Heartbeat`, `Usage`, `Operation` are free to ingest. Billed record size also excludes 7 standard columns and averages ~25% smaller than raw JSON.

### Daily cap = guardrail, not a cost tool

A daily cap *stops* ingestion (and can blind you to security/ops events) — use it as a runaway guardrail, and set an alert at **90% of cap**, not as a cost-optimization mechanism.

---

## 3) Application Insights

ARM type: `Microsoft.Insights/components`. Workspace-based AI bills entirely through its backing Log Analytics workspace, so all Section 2 levers apply to its data too.

### Confirm workspace-based vs retired classic; read sampling & cap

```bash
az monitor app-insights component show --app "$AI" --resource-group "$RG" \
  --query "{ingestionMode:ingestionMode, workspace:workspaceResourceId, sampling:samplingPercentage, retentionDays:retentionInDays}" \
  --output json
```

Flag classic (non-workspace) components — they cannot use Basic logs / commitment tiers / table retention and are **retired (29 Feb 2024; auto-migration from Apr 2025)**:

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.insights/components'
| extend mode = tostring(properties.IngestionMode), ws = tostring(properties.WorkspaceResourceId)
| where mode != 'LogAnalytics' or isempty(ws)
| project name, mode, workspace=ws,
          note='Classic/legacy App Insights - migrate to workspace-based to enable Basic logs & commitment tiers'
```

### Sampling = the primary volume lever

Sampling cuts telemetry **50–90%** with minimal metric distortion (e.g. 10% fixed-rate). It is the single biggest App Insights lever — check it before anything else. Options: adaptive (SDK default for ASP.NET / ASP.NET Core), fixed-rate, ingestion sampling (last resort — you still pay network egress because data is dropped server-side after transmission), or the OpenTelemetry sampler. Set fixed-rate via app config/SDK; verify the effective `samplingPercentage` above.

#### Sampling-rate selection rule (run the dominant-table check first)

Sampling % is **kept telemetry**, so cost scales roughly linearly: 10% sampling ≈ ~90% volume reduction on the sampled telemetry types. Pick the mode and rate from your ingestion budget vs current billed volume.

1. **Run the dominant-table analysis below first.** Sampling on a type only helps in proportion to that type's share of volume. If one or two types (typically `AppDependencies` + `AppRequests`) dominate, sampling them is where the savings are. *Example: if dependencies are ~80% of volume and you sample them at 25% (drop 75%), total ingestion falls ~60%.*
2. **Compute the target sampling % from the budget:** `target % ≈ (monthly ingestion budget GB) ÷ (current 30-day billed GB) × current effective sampling %`. If sampling is currently off (100%), that simplifies to `budget ÷ current GB × 100`.
3. **Choose the mode:**
   - **Adaptive** (start here for a single app / hands-off): default for ASP.NET Core; auto-adjusts to traffic, preserves bursts. Set `MaxTelemetryItemsPerSecond` (SDK default 5/s) as the throttle. Good when traffic is spiky.
   - **Fixed-rate** (predictable cost, or multiple services into one component): set an explicit % so volume and bill are deterministic and the same items are kept across correlated services. Pick the % from step 2; common starting points **20–50%** for moderate apps, **5–10%** for very chatty/high-volume apps.
4. **Floor checks:** keep enough volume that p95/p99 latency and exception counts stay statistically meaningful — for low-traffic apps (<~1M telemetry items/mo) sampling may be unnecessary; for high-traffic apps don't go below ~5% without confirming error/exception fidelity. Never sample below the rate that drops your alert-driving signals (exceptions, failed requests) into noise.
5. Re-pull `samplingPercentage` and the 30-day billed GB after the change to confirm the realized reduction.

### Dominant-table analysis (in the linked workspace)

```kql
// Run against the App Insights component's backing workspace.
// Use billed bytes (not row count) so sampling targets are weighted by actual cost.
union AppRequests, AppDependencies, AppTraces, AppExceptions, AppPageViews, AppCustomEvents
| where TimeGenerated > ago(30d)
| summarize Count=count(), GB=round(sum(_BilledSize)/1e9, 2) by Type
| extend PctOfVolume = round(100.0 * GB / toscalar(
        union AppRequests, AppDependencies, AppTraces, AppExceptions, AppPageViews, AppCustomEvents
        | where TimeGenerated > ago(30d)
        | summarize sum(_BilledSize)/1e9), 1)
| order by GB desc
```

Tactics: ensure workspace-based; set the sampling mode/rate per the selection rule above; disable unneeded instrumentation, Ajax/dependency tracking, and high-cardinality custom-metric dimensions; set per-table retention; set daily cap = `min(AI cap, workspace cap)` as guardrail.

---

## 4) Microsoft Sentinel

Sentinel is enabled as the **SecurityInsights** solution on a Log Analytics workspace. ARM signals: `Microsoft.OperationsManagement/solutions` named `SecurityInsights(<workspace>)` (and `Microsoft.SecurityInsights/*` onboarding state). Frequently the single largest line item in a security RG.

### Why it matters: surcharge on ALL workspace data

Enabling Sentinel makes **every billable byte in that workspace** subject to the Sentinel **Analysis** charge **on top of** Log Analytics ingestion — effectively doubling the cost of any operational data that happens to share the workspace. The #1 Sentinel cost mistake is **co-locating operational/diagnostic data with security data.**

### Detect Sentinel-enabled workspaces

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.operationsmanagement/solutions'
| where name startswith 'SecurityInsights'
| extend workspace = tostring(properties.workspaceResourceId)
| project name, workspace, resourceGroup
```

Then read the pricing tier in **Sentinel Settings > Pricing** (simplified vs classic vs commitment) and which connectors are enabled.

### Operational-vs-security separation (top recommendation)

If a Sentinel workspace also holds `AzureDiagnostics`, `AppTraces`, perf counters, etc., move that operational data to a **separate (non-Sentinel) workspace** to drop the Analysis surcharge — this can roughly **halve** the cost of that data.

> Exception: only split if **each** dataset alone still reaches an attractive commitment tier. Combining can be cheaper when neither half hits 100 GB/day on its own (note: a **50 GB/day** commitment tier is in public preview as of Oct 2025 — sign-ups through 30 Jun 2026 lock promo pricing to 31 Mar 2027, which lowers the split threshold below).

#### Per-dataset GB/day decision triggers (concrete)

First quantify each table's billed volume and whether it is *security* or *operational* using the Section 2 `Usage` query (`AvgGBPerDay` per `DataType`). Then, per **dataset** (or per group of related operational tables), apply these thresholds. Numbers are rough rules of thumb — confirm the live per-GB delta against the Retail Prices API and the workspace's current tier before acting:

| Per-dataset volume (operational, non-security) | Action |
|---|---|
| **< ~5 GB/day** | Usually leave in place if it shares a security workspace only marginally; the surcharge waste is small. Prefer (b) below if the table is noisy/low-value. |
| **~5–50 GB/day of operational data in a Sentinel workspace** | **(a) Split it out** to a separate non-Sentinel Log Analytics workspace — every one of those GB is paying the Sentinel Analysis surcharge for no security value. This is the most common, highest-ROI move. |
| **Noisy / rarely-queried-interactively security or operational tables, any volume** | **(b) Move to Auxiliary / Data Lake (or Basic) plan** (`CommonSecurityLog`, `AzureDiagnostics`, verbose firewall/proxy/`AdditionalExtensions`, NetFlow). Cuts ingest ~4–18x vs Analytics; keep only the columns/rows you actually hunt on at the Analytics tier via a DCR transform. |
| **Combined billable security volume sustained ≥ ~50 GB/day (preview tier) or ≥ 100 GB/day** | **(c) Move to a commitment / simplified-pricing tier** sized to the 30-day `AvgGBPerDay`. Simplified tiers fold the Log Analytics + Sentinel meters into one rate (often cheaper, easier to reason about). Re-evaluate the tier whenever volume changes; you can raise it anytime but can only lower it every 31 days. |

Decision order: (b) trim/relocate noisy tables to cheaper plans first, then (a) split remaining operational data out of the Sentinel workspace, then (c) size a commitment tier on the genuinely-security volume that's left. Splitting *before* sizing the tier matters — moving operational GB out can drop the security workspace below a tier breakpoint, changing the optimal commitment.

### Free data tiers (do not flag, and lean on them)

- **Free trial:** first 10 GB/day for 31 days.
- **Free to ingest:** `AzureActivity`, Office 365 (SharePoint/Exchange/Teams), Defender XDR / Defender-product security **alerts** (raw logs still paid), `SentinelHealth`.
- **Defender for Servers** grants a **500 MB/server/day** allocation against specific security tables.
- Watch `CommonSecurityLog` / `AdditionalExtensions` — these connectors can be enormous and are *paid*.

### Simplified & commitment tiers

Commitment/simplified tiers start at **100 GB/day** (tiers: 100 / 200 / 300 / 400 / 500 / 1000 / 2000 / 5000 GB/day), plus a **50 GB/day** tier in public preview (sign-ups 1 Oct 2025 – 30 Jun 2026 lock promo pricing to 31 Mar 2027). Simplified tiers **unify the Log Analytics + Sentinel meters** into one rate (easier to reason about, often cheaper). Above the committed level, overage bills at the same effective commitment-tier rate. You can raise the tier anytime; lowering is allowed only every 31 days. Switch secondary security tables to the **Data Lake / Auxiliary** tier where interactive query isn't needed.

```bash
az sentinel setting list --resource-group "$RG" --workspace-name "$WS" --output json   # if the sentinel CLI extension is installed
```

### Retirement deadline

**Microsoft Sentinel leaves the Azure portal after 31 Mar 2027** (Defender portal only thereafter). Plan the migration; flag in the **Retirements & Migration Risk** report section.

---

## 5) Azure Monitor Alerts

Alert *rules themselves* cost money. ARM types: `Microsoft.Insights/metricAlerts`, `Microsoft.Insights/scheduledQueryRules` (log alerts), `Microsoft.Insights/activityLogAlerts` (free), `Microsoft.Insights/actionGroups`.

### Pricing (approximate)

| Rule type | Cost | Free allowance |
|---|---|---|
| Metric alert | ~$0.10 / monitored time-series / month | first 10 time-series free |
| Log (scheduled query) alert | ~$0.50 first time-series + ~$0.05 / additional dimension / month (scaled by eval frequency) | — |
| Simple log-search alert | ~$3 each | — |
| **Activity-log / Service-Health / Resource-Health** | **FREE** | — |
| Notifications | billed separately by type/volume | — |

At-scale multi-resource / multi-dimension log rules **multiply** per dimension and can cost several dollars/month each; large estates add up.

### Inventory & flag

```bash
az monitor metrics alert list --resource-group "$RG" \
  --query "[].{name:name, enabled:enabled, scopes:length(scopes), severity:severity}" --output table

az monitor scheduled-query list --resource-group "$RG" \
  --query "[].{name:name, enabled:enabled, freq:evaluationFrequency}" --output table

az monitor activity-log alert list --resource-group "$RG" --output table   # these are free
```

```bash
# Disabled paid rules still clutter and sometimes still bill - list them
az monitor metrics alert list --resource-group "$RG" --query "[?enabled==\`false\`].name" --output tsv
```

### Tactics

- Delete **disabled / duplicate / never-fired / obsolete** rules.
- **Reduce log-alert evaluation frequency** (cost scales with frequency).
- Narrow metric-alert scope; or convert many wide metric alerts into a **single log alert**.
- **Substitute free alert types**: replace paid alerts with Activity-log / Service-Health / Resource-Health alerts where equivalent.
- **Consolidate action groups**.

---

## 6) Key Vault / Managed HSM & Azure Container Registry

### 6a) Key Vault / Managed HSM

ARM types: `Microsoft.KeyVault/vaults`, `Microsoft.KeyVault/managedHSMs`.

Cost drivers (approximate): vault operations ~$0.03/10k transactions (Standard & Premium); **Premium HSM-protected keys ~$1/key/mo** (RSA-2048; advanced keys tiered) + ~$0.15/10k HSM ops — **billed only if the key was used in the last 30 days**; certificate renewals ~$3 each. **Managed HSM is cluster-priced (~$4.80/hr ≈ ~$3,500/mo) whether used or not** — this is the largest hidden cost.

```bash
# Vault tier (Standard vs Premium)
az keyvault list --resource-group "$RG" --query "[].{name:name, sku:properties.sku.name}" --output table

# Per-vault object inventory + expiry
az keyvault key list --vault-name "$KV" --query "[].{key:name, enabled:attributes.enabled, expires:attributes.expires}" --output table
az keyvault certificate list --vault-name "$KV" --query "[].{cert:name, expires:attributes.expires}" --output table
```

```kql
// Idle Managed HSM clusters (bill ~$4.80/hr regardless of use)
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.keyvault/managedhsms'
| project name, sku=tostring(sku.name), location,
          note='Managed HSM billed hourly per cluster whether used or not - decommission if idle'
```

Tactics: downgrade **Premium -> Standard** vaults when no HSM keys are required; delete/disable unused HSM keys (removes per-key/mo charge); **decommission idle Managed HSM clusters** (biggest win); consolidate sprawl; confirm cert auto-renewal vs churn.

### 6b) Azure Container Registry

ARM type: `Microsoft.ContainerRegistry/registries`. Daily SKU rate ~$5 (Basic, 10 GiB incl.) / ~$20 (Standard, 100 GiB incl.) / ~$50/mo (Premium, 500 GiB incl.); storage **beyond the included GiB** bills per-GB daily (Basic overage ~$0.003/GB/day ≈ ~$0.09/GB/mo). Egress on pulls. **Geo-replication is Premium-only**, adds a per-region SKU charge **and multiplies storage** by replica count.

```bash
# Storage used vs the included tier amount
az acr show-usage --name "$ACR" --output table

# Untagged / old manifests (orphaned CI layers)
az acr manifest list-metadata --registry "$ACR" --name "$REPO" \
  --query "[?tags==null].[digest, lastUpdateTime]" --output table
```

```kql
// SKU + geo-replica count (replicas multiply storage cost)
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.containerregistry/registries'
| extend skuTier = tostring(sku.tier)
| join kind=leftouter (
    resources
    | where type =~ 'microsoft.containerregistry/registries/replications'
    | extend reg = tostring(split(id,'/')[8])
    | summarize replicas = count() by reg
  ) on $left.name == $right.reg
| project name, skuTier, replicas = coalesce(replicas, 0), location
```

**Untagged-manifest cleanup (the #1 ACR win).** Premium has a built-in untagged-manifest **retention policy**; Basic/Standard must run **`acr purge` via an ACR Task**.

```bash
# DRY RUN first (always)
az acr run --registry "$ACR" \
  --cmd "acr purge --filter '$REPO:.*' --untagged --ago 30d --keep 5 --dry-run" /dev/null

# Then execute (reclaims orphaned CI layers across all repos)
az acr run --registry "$ACR" \
  --cmd "acr purge --filter '.*:.*' --untagged --ago 30d --keep 5" /dev/null
```

Tactics: enable/run untagged-manifest purge; right-size SKU to storage actually used; **remove geo-replicas not matched by real multi-region pulls** (~$50/mo each on Premium, approx); downgrade Premium -> Standard/Basic where private-link / geo / CMK aren't needed.

---

## 7) Integration tiers

### 7a) API Management — `Microsoft.ApiManagement/service`

Cost (approximate): classic **Developer ~$48/mo (no SLA)**; v2 tiers ~Basic v2 $150/mo, **Standard v2 ~$700/unit/mo** (+~$500/extra unit), **Premium v2 ~$2,800/unit/mo**. Consumption is per-call. Premium multi-region / self-hosted gateways multiply cost.

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.apimanagement/service'
| extend skuName = tostring(sku.name), capacity = toint(sku.capacity)
| project name, skuName, units=capacity, location,
          flag = case(skuName =~ 'Developer','Developer tier has no SLA - not for prod',
                      skuName =~ 'Premium','Verify multi-region/VNet/self-hosted-gateway need vs Standard v2', '')
```

Tactics: delete empty/abandoned instances (check API/operation count); move non-prod off Developer (or to Consumption); **Premium -> Standard v2** unless VNet isolation / multi-region / self-hosted gateways / workspaces are required (~$2,100/unit/mo saved, approx); reduce scale units to match throughput; **flag Developer-in-production**.

### 7b) Service Bus — `Microsoft.ServiceBus/namespaces`

Cost (approximate): Basic ~$0.05/M ops; Standard base (~$10/mo) + ~$0.80/M ops (per-op — can surprise at high volume); **Premium ~$670+/messaging-unit/mo** (1/2/4/8/16 MU), ops included.

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.servicebus/namespaces'
| extend skuName = tostring(sku.name), mu = toint(sku.capacity)
| where skuName =~ 'Premium'
| project name, skuName, messagingUnits=mu,
          note='Downgrade to Standard if low-throughput; reduce MUs to match load'
```

Validate with metrics before downgrading:

```bash
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.ServiceBus/namespaces/$SB" \
  --metric IncomingMessages ActiveConnections --interval P1D --output table   # space-separated metric tokens
```

Tactics: downgrade idle/low-throughput **Premium -> Standard** (~$670/MU/mo saved); reduce MUs; consolidate near-empty namespaces. For very high steady op counts, compare Standard per-op cost vs a Premium MU (per-op can exceed flat MU pricing at scale).

### 7c) Event Hubs — `Microsoft.EventHub/namespaces`

Cost: Standard billed per **throughput unit** (1 TU = 1 MB/s ingress / 2 MB/s egress, up to ~1,000 events/s) + ingress events; Premium/Dedicated capacity units; **Capture** adds a charge per purchased TU. Static over-provisioned TUs are the common waste.

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.eventhub/namespaces'
| extend tu = toint(sku.capacity), autoInflate = tobool(properties.isAutoInflateEnabled)
| where autoInflate == false and tu > 1
| project name, throughputUnits=tu, autoInflate,
          note='Enable Auto-Inflate (free) to scale TUs with load instead of paying for peak'
```

Tactics: **enable Auto-Inflate (free)** instead of static high TU counts so TUs scale with load; lower baseline TUs (validate with `IncomingBytes` / `ThrottledRequests` metrics); disable **Capture** if the data isn't consumed; consolidate idle namespaces.

### 7d) Event Grid — `Microsoft.EventGrid/{topics,systemTopics,namespaces}`

Cost: Basic ~$0.60/M operations (first 100k/mo free), charged per **64 KB** unit; **namespaces** (MQTT/pull) ops ~$0.48/M plus **pre-purchased throughput units**. Usually small, but high-volume fan-out adds up.

```kql
resources
| where resourceGroup =~ '$RG'
| where type startswith 'microsoft.eventgrid'
| project name, type, sku=tostring(sku.name), location
```

Tactics: use **Basic** unless MQTT/pull delivery is needed; right-size namespace throughput units (flag namespaces with provisioned TUs but little `PublishedEvents`); reduce delivery retries / dead-letter churn; batch events into fewer 64 KB units.

### 7e) Logic Apps — Consumption vs Standard break-even

ARM types: `Microsoft.Logic/workflows` (Consumption) and `Microsoft.Web/sites` with `kind` containing `workflowapp` (Standard, runs on a Workflow Standard / App Service plan).

Cost: **Consumption** per-action (built-in ~$0.000025, standard connector ~$0.000125, enterprise connector ~$0.001; first ~4,000 actions/mo free). **Standard** runs on a plan billed by **vCPU-hour 24/7** (~$0.192/vCPU-hr ≈ ~$140/vCPU/mo) regardless of executions. **Rough break-even ~1.5–2M actions/month** — below that, Consumption wins.

```kql
// Standard (single-tenant) Logic Apps on always-on plans
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.web/sites'
| where kind has 'workflowapp'
| extend plan = tostring(properties.serverFarmId)
| project name, kind, appServicePlan=tostring(split(plan,'/')[8]),
          note='Standard Logic App = always-on plan cost; compare to Consumption for low volume'
```

Tactics: move low/irregular-volume Standard workflows to **Consumption**; consolidate Standard workflows onto one right-sized plan; prefer **built-in over enterprise** connectors; reduce trigger polling frequency.

---

## 8) Data & AI platforms

### 8a) Azure Data Factory — `Microsoft.DataFactory/factories`

Cost drivers: activity-run orchestration; copy **DIU-hours**; **Mapping Data Flow vCore-hours (min 8 vCores)**; read/write $0.50/50k entities; monitoring $0.25/50k records; **Azure-SSIS IR billed hourly by node size/count while running**. Idle running SSIS IR and oversized data-flow clusters are the key waste.

```bash
# SSIS IR run-state (Started vs Stopped) and node config
az datafactory integration-runtime list --factory-name "$ADF" --resource-group "$RG" --output table
az datafactory integration-runtime get-status --factory-name "$ADF" --resource-group "$RG" --name "$SSISIR" --output json
```

Tactics: **stop Azure-SSIS IR when idle** (releases nodes, halts billing) or schedule start/stop; right-size data-flow cluster (TTL + compute size, drop below 8 vCores not possible so consolidate flows); **reserved capacity** for steady SSIS; reduce chatty monitoring/read-write ops; prefer self-hosted IR where on-prem compute already exists.

```bash
az datafactory integration-runtime stop --factory-name "$ADF" --resource-group "$RG" --name "$SSISIR"
```

### 8b) Synapse Analytics — `Microsoft.Synapse/workspaces` (sqlPools, bigDataPools)

Cost: **dedicated SQL pool billed by DWU while Online** (DW100c ~$1,100/mo, DW1000c ~$11,000/mo — approximate); pausing stops compute billing. Serverless SQL ~$5/TB processed (10 MB min/query). Spark pools per vCore-hour. **Un-paused dedicated pools off-hours are the dominant waste.**

```bash
az synapse sql pool list --workspace-name "$WS" --resource-group "$RG" \
  --query "[].{name:name, status:status, sku:sku.name}" --output table
```

```kql
// Dedicated SQL pools NOT paused
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.synapse/workspaces/sqlpools'
| extend status = tostring(properties.status), dwu = tostring(sku.name)
| where status =~ 'Online'
| project workspace=tostring(split(id,'/')[8]), pool=name, status, dwu,
          note='Pause off-hours to stop compute billing'
```

Tactics: **pause dedicated SQL pools nights/weekends** (or migrate to serverless if usage is intermittent); enable **Spark pool auto-pause + autoscale**; buy **reserved capacity (up to ~65% off)** for steady pools (hand reservation purchase to agent 5 / [`commitment-discounts.md`](commitment-discounts.md)); right-size DWU.

```bash
az synapse sql pool pause --name "$POOL" --workspace-name "$WS" --resource-group "$RG"
```

### 8c) Azure Databricks — `Microsoft.Databricks/workspaces`

**Dual billing:** DBUs (all-purpose ~$0.55, jobs ~$0.30, jobs-light ~$0.22, serverless SQL ~$0.70, SQL pro ~$0.55 per DBU-hr; Premium tier) **PLUS** the underlying Azure VM/storage. Totals are routinely under-estimated **50–200%** when only DBUs are budgeted.

> ARM only exposes the **workspace** — cluster-level config (auto-termination, node types, Photon, spot) must come from the **Databricks REST API** (`/api/2.x/clusters/list`) or the workspace UI. Note this limitation in the report rather than asserting cluster details from ARM alone.

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.databricks/workspaces'
| project name, sku=tostring(sku.name), location
```

Tactics: aggressive **auto-termination (15–30 min)** on interactive clusters; run scheduled work on **Jobs compute** (~45% cheaper per DBU than all-purpose: $0.30 vs $0.55); enable **Photon** where it lowers total runtime cost; **spot/low-priority** for fault-tolerant jobs (up to ~50%+ off); **pre-purchase DBCU** (up to ~37% off, 1/3-yr).

### 8d) Azure Machine Learning — `Microsoft.MachineLearningServices/workspaces` (computes, onlineEndpoints)

Cost drivers: **compute instances are single VMs billed while running even if idle**, plus ~$0.33/day load balancer each; **compute clusters with `min_nodes > 0` never scale to zero**; managed online-endpoint deployment VMs (**including FAILED deployments**) bill continuously.

```bash
az ml compute list --resource-group "$RG" --workspace-name "$AMLWS" \
  --query "[].{name:name, type:type, state:provisioning_state, minNodes:scale_settings.min_instances, maxNodes:scale_settings.max_instances, idleShutdown:idle_time_before_scale_down}" \
  --output table

az ml online-deployment list --resource-group "$RG" --workspace-name "$AMLWS" --endpoint-name "$EP" --output table
```

```kql
// Compute clusters that never scale to zero
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.machinelearningservices/workspaces/computes'
| extend computeType = tostring(properties.computeType), minNodes = toint(properties.properties.scaleSettings.minNodeCount)
| where computeType =~ 'AmlCompute' and minNodes > 0
| project workspace=tostring(split(id,'/')[8]), compute=name, minNodes,
          note='Set min nodes to 0 to de-allocate when idle'
```

Tactics: set compute-cluster **`min_nodes = 0`** + tune idle scale-down; enable **compute-instance idle shutdown** + scheduled start/stop; **low-priority/spot** VMs for batch/training; **delete failed online deployments**; **Reserved VM Instances (up to 72% off)** for steady compute; set early-termination/timeout on training/HPO jobs.

### 8e) Azure AI Search — `Microsoft.Search/searchServices`

Billed by **search units = replicas x partitions** on the tier (Basic / S1 / S2 / S3, Storage-Optimized L1/L2), **hourly whether queried or not**. Semantic ranker free for first 1,000 requests/mo then charged. Over-provisioned replicas/partitions and idle dev services are common waste.

```bash
az search service list --resource-group "$RG" \
  --query "[].{name:name, sku:sku.name, replicas:replicaCount, partitions:partitionCount}" --output table
```

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.search/searchservices'
| extend replicas = toint(properties.replicaCount), partitions = toint(properties.partitionCount)
| project name, sku=tostring(sku.name), replicas, partitions, searchUnits = replicas * partitions, location
```

Tactics: reduce **replicas** (HA/QPS) and **partitions** (storage/throughput) to actual need (validate with `SearchQueriesPerSecond` / latency / index storage vs tier limit); consolidate small indexes onto fewer services (or S3 HD); downgrade over-tiered services; delete idle dev/test/Free leftovers; cap semantic-ranker usage.

### 8f) Azure SignalR / Web PubSub — `Microsoft.SignalRService/{signalR,webPubSub}`

Standard/Premium billed **per unit/day** (each unit = concurrent-connection + daily-message allotment); Free tier ~20 connections. Over-provisioned units and Premium-where-Standard-suffices drive cost.

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.signalrservice/signalr' or type =~ 'microsoft.signalrservice/webpubsub'
| project name, type, sku=tostring(sku.name), capacityUnits=toint(sku.capacity), location
```

Tactics: reduce units to match **peak concurrent connections** (validate with `ConnectionCount` / `MessageCount`); downgrade **Premium -> Standard** unless AZ / auto-scale / rate-limiting required; move dev/test to **Free**; consolidate instances.

### 8g) Static Web Apps — `Microsoft.Web/staticSites`

Free ($0, no SLA) vs Standard (~$9/app/mo + bandwidth overage, private endpoints, enterprise CDN). Tactics: move non-prod/low-traffic Standard apps to **Free**; disable enterprise-grade CDN if unused; consolidate staging environments.

---

## 9) Retirements & migration risk (flag in report)

| Item | Deadline | Impact |
|---|---|---|
| Classic (non-workspace) Application Insights | Retired **29 Feb 2024**; auto-migration from **Apr 2025** | Cannot use Basic logs / commitment tiers / table retention; migrate to workspace-based |
| Microsoft Sentinel in the Azure portal | **31 Mar 2027** | Moves to Defender portal only; plan migration |
| Legacy Log Analytics pricing tiers (Per Node / Standalone) | n/a (deprecated) | Flag if in use; move to per-GB / commitment tiers |
| Auxiliary Logs table plan | GA **1 Apr 2025** | Now generally available for cheap noisy-table ingestion |

---

## 10) Hand-off to FinOps / completeness agent (agent 5)

For every ARM type enumerated in Section 0, emit one of: **(a)** a quantified optimization with the live-verified $ delta, or **(b)** an explicit "analyzed, no cost lever found." Items that belong to agent 5 (do not purchase/act here — flag and hand off): **PTU reservations, Synapse/AML/VM reserved capacity, Databricks DBCU pre-purchase**, and any Advisor recommendation reconciliation. Cross-link the candidate to [`commitment-discounts.md`](commitment-discounts.md) and [`finops-framework-and-tooling.md`](finops-framework-and-tooling.md).

Report sections this playbook feeds: Observability & Logs Cost Breakdown; Application Insights Telemetry Efficiency; Microsoft Sentinel Security-Data Economics; Alerting & Action Group Cost Audit; Secrets & Cryptography (Key Vault / Managed HSM); Container Registry Hygiene; Integration Platform Right-Sizing; Data & Analytics Platform; AI/ML Spend & Idle-Compute; Domain Completeness Attestation; Retirements & Migration Risk.
