# Azure Resource Graph Queries

KQL queries for enumerating a resource group and detecting orphaned, zombie, idle, oversized, and retiring resources. This file is the **query backbone** for the completeness engine: `enumerate -> coverage-matrix -> reconcile`. Every analysis agent runs the COMPLETENESS SEED first, then its domain pack, then its per-domain COMPLETENESS-GUARD so no ARM type is silently dropped.

Sibling references:
- [`resource-coverage-matrix.md`](./resource-coverage-matrix.md) and [`matrix-keys.txt`](./matrix-keys.txt) — the enumerate/reconcile backbone.
- [`commitment-discounts.md`](./commitment-discounts.md) — RI / Savings Plan / AHB deep playbook.
- [`networking-cost-analysis.md`](./networking-cost-analysis.md) — networking & data-transfer playbook.
- [`ai-ml-integration-cost-analysis.md`](./ai-ml-integration-cost-analysis.md) — AI/ML & integration playbook.
- [`finops-framework-and-tooling.md`](./finops-framework-and-tooling.md) — FinOps framework, Cost Management & live pricing.
- [`pricing-reference.md`](./pricing-reference.md) — **offline fallback only**. All cost numbers below are **approximate** — the source of truth is the live **Cost Management Query API** (ActualCost + AmortizedCost) for spend and the **Azure Retail Prices API** (`https://prices.azure.com/api/retail/prices`) for unit rates.

## How to run

Resource Graph queries are read-only and run against the ARM control plane (data can lag actual state by up to ~10 minutes).

```bash
# One-time: install the Resource Graph CLI extension
az extension add --name resource-graph 2>/dev/null || az extension update --name resource-graph

# Standard placeholders used throughout this file
RG="<your-resource-group>"
SUB_ID="<your-subscription-id>"

# Run a query scoped to one subscription (recommended — avoids cross-sub noise)
az graph query \
  -q "Resources | where resourceGroup =~ '$RG' | summarize count() by type" \
  --subscriptions "$SUB_ID" \
  --output json
```

Notes:
- **Emit row counts for orphan/idle queries.** For every orphan/idle/empty-resource query, agents should also run the `summarize count()` (or `countif(...)`) variant shown alongside it. An empty `project` result and a result emptied by a typo'd property path look identical — a row count makes a true zero distinguishable from a silent filter failure.
- **Array emptiness:** test dynamic array properties with `array_length(x) == 0` (guard with `isnull(x) or ...`), never by comparing the property to the string `'[]'` — a dynamic array never equals that string, so the filter silently matches nothing. Scalar string fields (e.g. disk `managedBy`) use `isempty(x)` / `== ''` instead.
- **`mv-expand` is hyphenated** — `mvexpand` (no hyphen) is not valid in Resource Graph KQL.
- `=~` is case-insensitive equality; `!~` is case-insensitive inequality. ARM `type` values are lowercased in Resource Graph, so always compare case-insensitively.
- Resource Graph queries run across **all** accessible subscriptions by default — pass `--subscriptions "$SUB_ID"` to scope.
- `resourceGroup` matching is case-insensitive but the value must match exactly; this is a string filter, not a scope flag.
- Some properties (e.g. `siteConfig.appSettings`, live metrics) are not in Resource Graph — confirm with a resource-specific `az` call or a Cost Management / Monitor query.

### Pagination — resource groups exceeding 1000 rows

A single Resource Graph response returns at most **1000 rows**. For large RGs, page with `--first` and `--skip-token`:

```bash
# Page 1 (first 1000 rows). Capture the skip token from the response envelope.
az graph query \
  -q "Resources | where resourceGroup =~ '$RG' | project name, type, id" \
  --subscriptions "$SUB_ID" --first 1000 --output json > page1.json

# Extract the skip token (null when there are no more pages)
TOKEN=$(jq -r '.skip_token // .skipToken // empty' page1.json)

# Page 2+: repeat until the skip token is empty
while [ -n "$TOKEN" ]; do
  az graph query \
    -q "Resources | where resourceGroup =~ '$RG' | project name, type, id" \
    --subscriptions "$SUB_ID" --first 1000 --skip-token "$TOKEN" --output json > next.json
  TOKEN=$(jq -r '.skip_token // .skipToken // empty' next.json)
done
```

For aggregation queries that exceed 1000 result rows, prefer `summarize` (which collapses to a small result) over raw `project`. The reconciliation engine should always paginate the full inventory projection rather than trusting a single page.

---

# 1. COMPLETENESS SEED (run FIRST, in every analysis)

These two queries are the foundation of the enumerate -> coverage-matrix -> reconcile engine. Run them **before any domain pack**. The first gives the authoritative type census; the second is the full inventory that every agent reconciles its findings against. No resource may appear in the inventory without being explained in the final report.

### 1.1 Distinct-type enumeration (completeness seed)

```kql
Resources
| where resourceGroup =~ '$RG'
| distinct type
```

```bash
az graph query -q "Resources | where resourceGroup =~ '$RG' | distinct type" \
  --subscriptions "$SUB_ID" --output table
```

### 1.2 Type census — count() by type scoped to the RG

```kql
Resources
| where resourceGroup =~ '$RG'
| summarize Count=count() by type
| order by Count desc
```

### 1.3 Full inventory projection (name, type, kind, sku, tags, id)

This is the row set the reconciliation engine consumes. Page it (see pagination note) for RGs over 1000 resources.

```kql
Resources
| where resourceGroup =~ '$RG'
| project name, type, kind, skuName=tostring(sku.name), skuTier=tostring(sku.tier), location, tags, id
| order by type asc
```

> Reconcile rule: `count of inventory rows` must equal `sum of rows explained across all 5 domain reports`. Any `type` in 1.1 not claimed by a domain pack below is an **uncovered type** — escalate to the FinOps/Completeness agent.

---

# 2. Compute, Containers, Serverless & Commitment Discounts

Covers `microsoft.compute/*`, `microsoft.containerservice/*`, `microsoft.app/*`, `microsoft.web/*` (App Service & Functions), `microsoft.batch/*`, `microsoft.servicefabric/*`, plus RI / Savings Plan / AHB signals. See [`commitment-discounts.md`](./commitment-discounts.md) for the RI/SP/AHB economics.

### 2.1 Deallocated VMs still billing for disks/IPs (stopped != deallocated)

```kql
Resources
| where type =~ 'microsoft.compute/virtualmachines'
| where resourceGroup =~ '$RG'
| extend powerState = tostring(properties.extended.instanceView.powerState.code)
| where powerState in ('PowerState/stopped','PowerState/deallocated')
| project name, powerState, vmSize=tostring(properties.hardwareProfile.vmSize), location, tags
```

**Cost note (approximate):** Deallocated VMs incur **no compute** charge, but their managed OS/data disks, static public IPs, and reservations keep billing. Stopped-not-deallocated VMs (see 2.2) still bill **full compute**.

### 2.2 Stopped-but-not-deallocated VMs (still billed for compute)

```kql
Resources
| where type =~ 'microsoft.compute/virtualmachines'
| where resourceGroup =~ '$RG'
| extend power = tostring(properties.extended.instanceView.powerState.code)
| where power == 'PowerState/stopped'
| project name, vmSize=tostring(properties.hardwareProfile.vmSize), power, location, tags
```

**Action:** `az vm deallocate` (not `az vm stop`) to stop compute billing. A guest-OS shutdown leaves the VM in `PowerState/stopped` and fully billed.

### 2.3 Windows VMs NOT using Azure Hybrid Benefit (`licenseType` not set)

```kql
Resources
| where type =~ 'microsoft.compute/virtualmachines'
| where resourceGroup =~ '$RG'
| where properties.storageProfile.osDisk.osType =~ 'Windows'
| extend lic = tostring(properties.licenseType)
| where isempty(lic) or lic !~ 'Windows_Server'
| project name, vmSize=tostring(properties.hardwareProfile.vmSize), licenseType=lic, location
```

**Cost note (approximate):** AHB removes the Windows Server license premium (commonly ~40% of the on-demand rate) when you own Software Assurance licenses. See [`commitment-discounts.md`](./commitment-discounts.md).

### 2.4 RHEL/SLES VMs on PAYG software (BYOS / AHB-for-Linux candidates)

```kql
Resources
| where type =~ 'microsoft.compute/virtualmachines'
| where resourceGroup =~ '$RG'
| extend lic = tostring(properties.licenseType)
| where lic in ('RHEL_BASE','RHEL_EUS','RHEL_SAPAPPS','RHEL_SAPHA','RHEL_BASESAPAPPS','RHEL_BASESAPHA','SLES','SLES_SAP','SLES_HPC')
| project name, licenseType=lic, vmSize=tostring(properties.hardwareProfile.vmSize), location
```

**Action:** Convert eligible RHEL/SLES PAYG VMs to BYOS or AHB-for-Linux to drop the per-hour software fee. Confirm subscription eligibility before converting.

### 2.5 Stateless-eligible VMs NOT using ephemeral OS disk

```kql
Resources
| where type =~ 'microsoft.compute/virtualmachines'
| where resourceGroup =~ '$RG'
| where isnull(properties.storageProfile.osDisk.diffDiskSettings)
| project name, vmSize=tostring(properties.hardwareProfile.vmSize), osDiskType=tostring(properties.storageProfile.osDisk.managedDisk.storageAccountType), location, tags
```

**Cost note (approximate):** Ephemeral OS disks use local VM cache/temp storage and are **free** (no managed-disk charge). Only suitable for stateless/reimageable workloads.

### 2.6 VMSS running standard (non-Spot) priority — Spot candidates

```kql
Resources
| where type =~ 'microsoft.compute/virtualmachinescalesets'
| where resourceGroup =~ '$RG'
| extend priority = tostring(properties.virtualMachineProfile.priority)
| where isempty(priority) or priority !~ 'Spot'
| project name, capacity=toint(sku.capacity), sku=tostring(sku.name), priority, location
```

**Cost note (approximate):** Spot VMs/VMSS can save up to ~90% vs pay-as-you-go but are evictable. Validate live Spot price and eviction rate per SKU/region (2.11–2.12) before recommending.

### 2.7 AKS clusters and their pricing tier / support plan

```kql
Resources
| where type =~ 'microsoft.containerservice/managedclusters'
| where resourceGroup =~ '$RG'
| project name, tier=tostring(sku.tier), supportPlan=tostring(properties.supportPlan), k8sVersion=tostring(properties.kubernetesVersion), nodePools=array_length(properties.agentPoolProfiles), location
```

**Cost note (approximate):** The AKS **Standard** tier adds a per-cluster control-plane fee (~$0.10/hr ≈ $73/mo); **Free** tier has no SLA. **Premium** (`LongTermSupport`) adds a higher fee for extended K8s support — verify it is actually needed.

### 2.8 AKS node pools: system vs user, Spot, autoscale, ephemeral disk (`mv-expand`)

```kql
Resources
| where type =~ 'microsoft.containerservice/managedclusters'
| where resourceGroup =~ '$RG'
| mv-expand pool = properties.agentPoolProfiles
| project cluster=name, poolName=tostring(pool.name), mode=tostring(pool.mode), vmSize=tostring(pool.vmSize), priority=tostring(pool.scaleSetPriority), autoscale=tostring(pool.enableAutoScaling), min=toint(pool.minCount), max=toint(pool.maxCount), count=toint(pool.count), osDiskType=tostring(pool.osDiskType)
```

**Action:** Enable cluster autoscaler (`autoscale=true`, sensible `min`), use Spot for fault-tolerant user pools, and prefer `osDiskType=Ephemeral` where the node VM size has sufficient cache.

### 2.9 Container Apps with `minReplicas > 0` (cannot scale to zero — idle cost)

```kql
Resources
| where type =~ 'microsoft.app/containerapps'
| where resourceGroup =~ '$RG'
| extend minR = toint(properties.template.scale.minReplicas)
| where minR > 0
| project name, minReplicas=minR, maxReplicas=toint(properties.template.scale.maxReplicas), location
```

**Cost note (approximate):** With `minReplicas=0`, idle Container Apps stop billing active usage (Consumption plan). Any `minReplicas>0` keeps at least one replica warm and billed continuously.

### 2.10 Empty App Service Plans (billed with zero apps)

```kql
Resources
| where type =~ 'microsoft.web/serverfarms'
| where resourceGroup =~ '$RG'
| where toint(properties.numberOfSites) == 0
| project name, sku=tostring(sku.name), tier=tostring(sku.tier), workers=toint(sku.capacity), location, tags
```

**Cost note (approximate):** Empty plans bill at full rate. Approx tiers: B1 ~$13/mo, S1 ~$73/mo, P1v3 ~$138/mo (confirm via Retail Prices API).

### 2.11 Function Apps on Premium/Dedicated plans (Flex Consumption candidates)

```kql
Resources
| where type =~ 'microsoft.web/sites'
| where resourceGroup =~ '$RG'
| where kind contains 'functionapp'
| extend plan = tostring(properties.serverFarmId)
| project name, kind, planId=plan, location
```

**Action:** For spiky/low-baseline workloads, evaluate **Flex Consumption** (per-execution + scale-to-zero) vs an always-on Premium/Dedicated plan. Join `planId` back to 2.10 to see the plan SKU.

### 2.12 Live Spot price + 28-day rate (pick cheaper SKU/region) — `SpotResources` table

```kql
SpotResources
| where type =~ 'microsoft.compute/skuspotpricehistory/ostype/location'
| where sku.name in~ ('standard_d4s_v5','standard_d8s_v5')
| where properties.osType =~ 'linux'
| where location in~ ('eastus','westus2')
| project skuName=tostring(sku.name), location, latestSpotPriceUSD=todouble(properties.spotPrices[0].priceUSD)
| order by latestSpotPriceUSD asc
```

### 2.13 Spot eviction rates per SKU/region (pair with 2.12)

```kql
SpotResources
| where type =~ 'microsoft.compute/skuspotevictionrate/location'
| where sku.name in~ ('standard_d4s_v5','standard_d8s_v5')
| where location in~ ('eastus','westus2')
| project skuName=tostring(sku.name), location, evictionRate=tostring(properties.evictionRate)
```

> `SpotResources` is a separate Resource Graph table — query it on its own, not joined to `Resources`. Replace the SKU and region `in~ (...)` lists with the candidates surfaced in 2.6/2.8.

### 2.14 COMPLETENESS-GUARD — Compute/Containers/Serverless types in the RG

```kql
Resources
| where resourceGroup =~ '$RG'
| where type startswith 'microsoft.compute/'
   or type startswith 'microsoft.containerservice/'
   or type startswith 'microsoft.containerinstance/'
   or type startswith 'microsoft.app/'
   or type startswith 'microsoft.web/'
   or type startswith 'microsoft.batch/'
   or type startswith 'microsoft.servicefabric/'
| summarize Count=count() by type
| order by Count desc
```

---

# 3. Data, Storage & Backup

Covers `microsoft.storage/*`, `microsoft.compute/disks`, `microsoft.compute/snapshots`, `microsoft.sql/*`, `microsoft.dbforpostgresql/*`, `microsoft.dbformysql/*`, `microsoft.documentdb/*`, `microsoft.cache/*`, `microsoft.recoveryservices/*`, `microsoft.dataprotection/*`, `microsoft.netapp/*`.

### 3.1 Orphaned/unattached managed disks (ASR / AKS-PVC / RSV-backup aware)

```kql
Resources
| where type =~ 'microsoft.compute/disks'
| where resourceGroup =~ '$RG'
| extend diskState = tostring(properties.diskState)
| where (managedBy == '' or diskState == 'Unattached') and diskState != 'ActiveSAS'
| where not(name endswith '-ASRReplica' or name startswith 'ms-asr-' or name startswith 'asrseeddisk-')
| where tostring(tags) !contains 'kubernetes.io-created-for-pvc' and tostring(tags) !contains 'RSVaultBackup'
| project name, resourceGroup, location, diskType=tostring(sku.name), diskSizeGB=toint(properties.diskSizeGB), perfTier=tostring(properties.tier), created=properties.timeCreated, tags
| order by diskSizeGB desc
```

**Cost note (approximate):** Unattached disks bill at full provisioned rate. The exclusions prevent false positives from ASR replica disks, AKS persistent-volume disks, and Recovery Services restore-point disks.

> `managedBy == ''` is the correct empty test here: `managedBy` is a **scalar string** (the owning VM's resourceId, blank when detached), not an array — so this is an empty-string compare, not the `array_length(...) == 0` idiom used for array properties elsewhere in this file. `diskState` is likewise a string. Row-count variant to prove an empty result is a real zero (not a typo'd property path):
>
> ```kql
> Resources
> | where type =~ 'microsoft.compute/disks'
> | where resourceGroup =~ '$RG'
> | extend diskState = tostring(properties.diskState)
> | summarize total=count(), orphaned=countif((managedBy == '' or diskState == 'Unattached') and diskState != 'ActiveSAS')
> ```

### 3.2 Premium SSD (v1) data disks — Premium SSD v2 migration candidates

```kql
Resources
| where type =~ 'microsoft.compute/disks'
| where resourceGroup =~ '$RG'
| where tostring(sku.name) startswith 'Premium_' and tostring(sku.name) !startswith 'PremiumV2'
| extend isOsDisk = tostring(properties.osType) != ''
| where isOsDisk == false
| project name, sku=tostring(sku.name), sizeGB=toint(properties.diskSizeGB), tier=tostring(properties.tier), bursting=tostring(properties.burstingEnabled), location
```

**Cost note (approximate):** Premium SSD v2 decouples capacity/IOPS/throughput and is often cheaper at the same performance. v2 is **data-disk only** (cannot be an OS disk) and has region/zone constraints — verify support before migrating.

### 3.3 Storage accounts using geo/zone redundancy (downgrade candidates on non-prod)

```kql
Resources
| where type =~ 'microsoft.storage/storageaccounts'
| where resourceGroup =~ '$RG'
| extend sku = tostring(sku.name)
| where sku in ('Standard_GRS','Standard_RAGRS','Standard_GZRS','Standard_RAGZRS')
| project name, sku, accessTier=tostring(properties.accessTier), kind, location, tags
| order by name asc
```

**Cost note (approximate):** GRS/RA-GRS/GZRS/RA-GZRS roughly double (or more) the per-GB storage cost vs LRS. On non-prod, downgrading to LRS/ZRS can halve storage spend. RA-* tiers also add read-endpoint cost.

### 3.4 Storage accounts with SFTP enabled (passive flat charge)

```kql
Resources
| where type =~ 'microsoft.storage/storageaccounts'
| where resourceGroup =~ '$RG'
| where properties.isSftpEnabled == true
| project name, resourceGroup, sku=tostring(sku.name), location, tags
```

**Cost note (approximate):** Enabling SFTP on a storage account adds a flat hourly surcharge (~$0.30/hr ≈ ~$216/mo) **whether or not** any SFTP transfer occurs. Disable when not in active use.

### 3.5 Stale disk snapshots older than 90 days (full vs incremental)

```kql
Resources
| where type =~ 'microsoft.compute/snapshots'
| where resourceGroup =~ '$RG'
| extend created = todatetime(properties.timeCreated)
| where created < ago(90d)
| project name, resourceGroup, ageDays=datetime_diff('day', now(), created), incremental=tostring(properties.incremental), sizeGB=toint(properties.diskSizeGB), sourceDisk=tostring(properties.creationData.sourceResourceId)
| order by ageDays desc
```

**Cost note (approximate):** Full snapshots bill on provisioned size; incremental snapshots bill only on changed data and are usually far cheaper. Old full snapshots are a common cleanup win.

### 3.6 Idle SQL databases on provisioned tiers (serverless / elastic-pool candidates)

```kql
Resources
| where type =~ 'microsoft.sql/servers/databases'
| where resourceGroup =~ '$RG'
| where name != 'master'
| extend tier = tostring(sku.tier), slo = tostring(properties.currentServiceObjectiveName)
| where tier in ('GeneralPurpose','Standard','Premium','BusinessCritical')
| project name, server=split(id,'/')[8], tier, slo, capacity=toint(sku.capacity), elasticPool=tostring(properties.elasticPoolId), backupRedundancy=tostring(properties.currentBackupStorageRedundancy)
```

**Action:** For intermittent workloads, evaluate **General Purpose serverless** (auto-pause) or consolidate several small DBs into an **elastic pool**. Confirm DTU/vCore utilization in Monitor before recommending.

### 3.7 PostgreSQL/MySQL Flexible Servers: zone-redundant HA + running state

```kql
Resources
| where type in~ ('microsoft.dbforpostgresql/flexibleservers','microsoft.dbformysql/flexibleservers')
| where resourceGroup =~ '$RG'
| project name, type, tier=tostring(sku.tier), sku=tostring(sku.name), state=tostring(properties.state), ha=tostring(properties.highAvailability.mode), storageGB=toint(properties.storage.storageSizeGB), autogrow=tostring(properties.storage.autoGrow)
```

**Cost note (approximate):** Zone-redundant HA roughly **doubles** compute cost (standby replica). On non-prod, disabling HA halves that. A `Stopped` server still bills storage.

### 3.8 Cosmos DB: throughput model, multi-region write, backup tier, free tier

```kql
Resources
| where type =~ 'microsoft.documentdb/databaseaccounts'
| where resourceGroup =~ '$RG'
| extend serverless = iff(properties.capabilities has 'EnableServerless','Serverless','Provisioned')
| project name, serverless, multiWrite=tostring(properties.enableMultipleWriteLocations), regionCount=array_length(properties.locations), backupType=tostring(properties.backupPolicy.type), continuousTier=tostring(properties.backupPolicy.continuousModeProperties.tier), freeTier=tostring(properties.enableFreeTier)
```

**Action:** For low/spiky throughput evaluate **Serverless** or **autoscale** RU/s. Multi-region write and extra regions multiply RU cost. Continuous backup `Continuous30Days` costs more than `Continuous7Days`; periodic backup beyond two copies adds charges.

### 3.9 Recovery Services vaults with geo-redundant backup storage (non-prod downgrade)

```kql
Resources
| where type =~ 'microsoft.recoveryservices/vaults'
| where resourceGroup =~ '$RG'
| project name, resourceGroup, location, sku=tostring(sku.name), redundancy=tostring(properties.redundancySettings.standardTierStorageRedundancy), crossRegionRestore=tostring(properties.redundancySettings.crossRegionRestore), tags
```

**Cost note (approximate):** GRS backup storage costs more per GB than LRS. Redundancy can only be changed **before** the first backup item is protected — verify the vault is empty before recommending a downgrade.

### 3.10 Azure NetApp Files capacity pools: provisioned size & service level

```kql
Resources
| where type =~ 'microsoft.netapp/netappaccounts/capacitypools'
| where resourceGroup =~ '$RG'
| project name, sizeBytes=tolong(properties.size), serviceLevel=tostring(properties.serviceLevel), coolAccess=tostring(properties.coolAccess), qosType=tostring(properties.qosType), location
```

**Cost note (approximate):** ANF bills on **provisioned pool size × service level** (Standard/Premium/Ultra), not consumed capacity. Right-size the pool to actual headroom and drop the service level if throughput allows; consider cool access for cold data.

### 3.11 COMPLETENESS-GUARD — Storage/Data/Backup types in the RG

```kql
Resources
| where resourceGroup =~ '$RG'
| where type startswith 'microsoft.storage/'
   or type startswith 'microsoft.compute/disks'
   or type startswith 'microsoft.compute/snapshots'
   or type startswith 'microsoft.sql/'
   or type startswith 'microsoft.dbforpostgresql/'
   or type startswith 'microsoft.dbformysql/'
   or type startswith 'microsoft.dbformariadb/'
   or type startswith 'microsoft.documentdb/'
   or type startswith 'microsoft.cache/'
   or type startswith 'microsoft.recoveryservices/'
   or type startswith 'microsoft.dataprotection/'
   or type startswith 'microsoft.netapp/'
| summarize Count=count() by type
| order by Count desc
```

---

# 4. Networking & Data Transfer

Covers `microsoft.network/*` and `microsoft.cdn/*`. See [`networking-cost-analysis.md`](./networking-cost-analysis.md) for data-transfer/egress economics and migration paths. Retirement deadlines are flagged inline — **verify against the official Azure Updates / retirement notices** as dates can shift.

### 4.1 Orphaned/idle public IPs (NAT + prefix aware) with Basic-retirement flag

```kql
Resources
| where type =~ 'microsoft.network/publicipaddresses'
| where resourceGroup =~ '$RG'
| extend assoc = properties.ipConfiguration, nat = properties.natGateway, prefix = properties.publicIPPrefix
| where isnull(assoc) and isnull(nat) and isnull(prefix)
| project name, sku=tostring(sku.name), alloc=tostring(properties.publicIPAllocationMethod), ip=tostring(properties.ipAddress), retirementRisk = iif(tostring(sku.name)=='Basic','Basic SKU retired 30 Sep 2025','-'), tags
| order by name asc
```

**Cost note (approximate):** A Standard public IP bills even when unassociated (~$3.65/mo). The NAT-gateway/prefix awareness avoids flagging IPs that are legitimately attached to a NAT GW or prefix.

### 4.2 All public IPs by SKU (count Basic-retirement vs Standard-cost exposure)

```kql
Resources
| where type =~ 'microsoft.network/publicipaddresses'
| where resourceGroup =~ '$RG'
| summarize count() by tostring(sku.name)
```

> **Retirement:** Basic SKU public IPs are retired (no new Basic IPs; migrate to Standard). Use this to size remaining Basic exposure.

### 4.3 Standard Load Balancers with empty backend pools (+ Basic LB retirement flag)

```kql
Resources
| where type =~ 'microsoft.network/loadbalancers'
| where resourceGroup =~ '$RG'
| extend backends = properties.backendAddressPools
| project name, sku=tostring(sku.name), backendCount = array_length(backends), rules = array_length(properties.loadBalancingRules), retirementRisk = iif(tostring(sku.name)=='Basic','Basic LB retired 30 Sep 2025','-')
| where backendCount == 0 or sku == 'Basic'
| order by name asc
```

**Cost note (approximate):** Standard LB has an hourly base + rule charge (~$18/mo+) even with empty backends. Basic LB is being retired — migrate to Standard.

### 4.4 Empty load balancers (no backends AND no inbound NAT rules)

```kql
Resources
| where type =~ 'microsoft.network/loadbalancers'
| where resourceGroup =~ '$RG'
| where (isnull(properties.backendAddressPools) or array_length(properties.backendAddressPools) == 0)
   and (isnull(properties.inboundNatRules) or array_length(properties.inboundNatRules) == 0)
| project name, resourceGroup, location, sku=tostring(sku.name)
```

> Stricter than 4.3: catches LBs with neither backends nor NAT rules — almost certainly orphaned. `array_length(...) == 0` (with the `isnull` guard) is the correct empty-array test — never compare a dynamic array property to the string `'[]'`, which silently never matches.
>
> Row-count variant — confirm an empty result is a true zero, not a typo'd property path that filtered everything out:
>
> ```kql
> Resources
> | where type =~ 'microsoft.network/loadbalancers'
> | where resourceGroup =~ '$RG'
> | summarize total=count(), empty=countif((isnull(properties.backendAddressPools) or array_length(properties.backendAddressPools) == 0) and (isnull(properties.inboundNatRules) or array_length(properties.inboundNatRules) == 0))
> ```

### 4.5 Application Gateways: v1 SKU retirement, empty backends, autoscale floor

```kql
Resources
| where type =~ 'microsoft.network/applicationgateways'
| where resourceGroup =~ '$RG'
| extend tier = tostring(properties.sku.tier), minCap = toint(properties.autoscaleConfiguration.minCapacity), backends = array_length(properties.backendAddressPools)
| project name, tier, skuName=tostring(properties.sku.name), capacity=toint(properties.sku.capacity), minAutoscale=minCap, emptyBackend = (backends==0), v1Retirement = iif(tier in ('Standard','WAF'),'v1 retires 28 Apr 2026 - migrate to v2','-')
| order by name asc
```

**Cost note (approximate):** App Gateway runs ~$175–350+/mo depending on tier/capacity unit count. **v1 (`Standard`/`WAF`) is retiring — migrate to v2 (`Standard_v2`/`WAF_v2`).** Lower the autoscale floor (`minAutoscale`) where load allows.

### 4.6 Application Gateways with zero backend targets (join on backend address pools)

```kql
resources
| where type =~ 'microsoft.network/applicationgateways'
| where resourceGroup =~ '$RG'
| extend SKUName=tostring(properties.sku.name), AppGwId=tostring(id)
| project AppGwId, name, location, SKUName
| join (
    resources
    | where type =~ 'microsoft.network/applicationgateways'
    | mv-expand bp=properties.backendAddressPools
    | extend ipc=array_length(bp.properties.backendIPConfigurations), ac=array_length(bp.properties.backendAddresses), AppGwId=tostring(id)
    | summarize ipc=sum(ipc), ac=sum(ac) by AppGwId
  ) on AppGwId
| where (ipc==0 or isempty(ipc)) and (ac==0 or isempty(ac))
| project name, location, SKUName
```

> Use this when 4.5's `emptyBackend` flag needs confirmation: it sums both IP-config and FQDN/IP backend addresses across all pools, so an App Gateway with declared-but-empty pools is correctly identified as having zero real targets.

### 4.7 Azure Firewalls: tier (flag Premium) + IP-config count for consolidation review

```kql
Resources
| where type =~ 'microsoft.network/azurefirewalls'
| where resourceGroup =~ '$RG'
| project name, tier=tostring(properties.sku.tier), skuName=tostring(properties.sku.name), policy=tostring(properties.firewallPolicy.id), publicIpCount = array_length(properties.ipConfigurations), reviewPremium = iif(tostring(properties.sku.tier)=='Premium','Confirm IDPS/TLS inspection in use, else downgrade to Standard','-')
```

**Cost note (approximate):** Azure Firewall has a high fixed hourly cost plus data-processing charges; **Premium** costs more than **Standard** and is only justified if IDPS/TLS inspection is actually used. Consolidating multiple firewalls behind one policy can cut fixed cost.

### 4.8 VPN/ExpressRoute gateways: SKU + non-AZ retirement flag

```kql
Resources
| where type =~ 'microsoft.network/virtualnetworkgateways'
| where resourceGroup =~ '$RG'
| extend skuName = tostring(properties.sku.name)
| project name, gatewayType=tostring(properties.gatewayType), skuName, tier=tostring(properties.sku.tier), nonAZretirement = iif(skuName has_any ('VpnGw1','VpnGw2','VpnGw3','VpnGw4','VpnGw5') and skuName !has 'AZ','Non-AZ VPN SKU: no new create after 1 Nov 2025, retires Sep 2026','-'), tags
```

**Cost note (approximate):** VNet gateways range from ~$27/mo (VpnGw1) to $1000+/mo (high-perf/ER). **Non-AZ VPN gateway SKUs are deprecating** — migrate to the AZ variants (e.g. `VpnGw1AZ`). Always confirm the connection is still needed.

### 4.9 Unattached NAT gateways (billed with no subnet)

```kql
Resources
| where type =~ 'microsoft.network/natgateways'
| where resourceGroup =~ '$RG'
| where isnull(properties.subnets) or array_length(properties.subnets) == 0
| project name, sku=tostring(sku.name), location, tags
```

**Cost note (approximate):** NAT Gateway ~$32/mo base + data-processing per GB even when not attached to a subnet.

### 4.10 Private endpoints: provisioning state & target (find dangling)

```kql
Resources
| where type =~ 'microsoft.network/privateendpoints'
| where resourceGroup =~ '$RG'
| mv-expand conn = properties.privateLinkServiceConnections
| project name, target = tostring(conn.properties.privateLinkServiceId), state = tostring(conn.properties.privateLinkServiceConnectionState.status), subnet = tostring(properties.subnet.id)
```

### 4.11 Disconnected private endpoints (billed, no live connection)

```kql
resources
| where type =~ 'microsoft.network/privateendpoints'
| where resourceGroup =~ '$RG'
| extend conn = iff(array_length(properties.manualPrivateLinkServiceConnections) > 0, properties.manualPrivateLinkServiceConnections[0], properties.privateLinkServiceConnections[0])
| extend status = tostring(conn.properties.privateLinkServiceConnectionState.status)
| where status == 'Disconnected'
| project name, resourceGroup, location, status
```

**Cost note (approximate):** Private endpoints bill per hour + data processed. A `Disconnected` PE keeps billing the hourly charge while serving nothing.

### 4.12 Orphaned private DNS zones (no VNet links) left by deleted private endpoints

```kql
Resources
| where type =~ 'microsoft.network/privatednszones'
| where resourceGroup =~ '$RG'
| extend links = toint(properties.numberOfVirtualNetworkLinks), records = toint(properties.numberOfRecordSets)
| where links == 0
| project name, virtualNetworkLinks = links, recordSets = records, tags
```

### 4.13 Unassociated NSGs (governance + flow-log cost hygiene)

```kql
Resources
| where type =~ 'microsoft.network/networksecuritygroups'
| where resourceGroup =~ '$RG'
| where isnull(properties.networkInterfaces) and isnull(properties.subnets)
| project name, resourceGroup, location
| sort by name asc
```

### 4.14 Orphaned route tables (no subnet associations)

```kql
Resources
| where type =~ 'microsoft.network/routetables'
| where resourceGroup =~ '$RG'
| where isnull(properties.subnets) or array_length(properties.subnets) == 0
| project name, location, tags
```

### 4.15 Orphaned NICs and the public IPs they may still hold (real cost)

```kql
Resources
| where type =~ 'microsoft.network/networkinterfaces'
| where resourceGroup =~ '$RG'
| where isnull(properties.virtualMachine)
| mv-expand ipc = properties.ipConfigurations
| project nic=name, privateIp = tostring(ipc.properties.privateIPAddress), publicIpId = tostring(ipc.properties.publicIPAddress.id)
| order by nic asc
```

**Cost note (approximate):** NICs are free, but a detached NIC can still hold a billed Standard public IP. Join `publicIpId` back to 4.1 to confirm cost.

### 4.16 Global (cross-region) VNet peering — higher data-transfer rates

```kql
Resources
| where type =~ 'microsoft.network/virtualnetworks'
| where resourceGroup =~ '$RG'
| mv-expand peer = properties.virtualNetworkPeerings
| extend remoteId = tostring(peer.properties.remoteVirtualNetwork.id)
| project vnet=name, localRegion=location, peerName = tostring(peer.name), peerState = tostring(peer.properties.peeringState), remoteVnet = remoteId
```

**Cost note (approximate):** Global VNet peering charges a higher per-GB inbound+outbound data-transfer rate than regional peering. Confirm whether traffic could stay in-region. See [`networking-cost-analysis.md`](./networking-cost-analysis.md).

### 4.17 Front Door / CDN profiles by SKU (classic detection + base-fee count)

```kql
Resources
| where type in~ ('microsoft.cdn/profiles','microsoft.network/frontdoors')
| where resourceGroup =~ '$RG'
| extend skuName = tostring(sku.name)
| project name, type, skuName, classic = iif(type =~ 'microsoft.network/frontdoors' or skuName has 'Microsoft' and skuName !has 'AzureFrontDoor' or skuName has 'Verizon' or skuName has 'Akamai','Classic - migrate before 2027','Standard/Premium'), tags
| order by type asc
```

> **Retirement:** Classic Azure Front Door and classic CDN (Microsoft/Verizon/Akamai) profiles are retiring — migrate to Front Door **Standard/Premium**. Verizon/Akamai classic CDN is already retired; confirm current dates.

### 4.18 Orphaned Front Door WAF policies (no security-policy links)

```kql
resources
| where type =~ 'microsoft.network/frontdoorwebapplicationfirewallpolicies'
| where resourceGroup =~ '$RG'
| where isnull(properties.securityPolicyLinks) or array_length(properties.securityPolicyLinks) == 0
| project name, resourceGroup, location, sku=tostring(sku.name)
```

> Empty-link test uses `array_length(...) == 0` with an `isnull` guard, not a `'[]'` string compare. Append `| summarize count()` to get the orphan count when the projection returns no rows.

### 4.19 COMPLETENESS-GUARD — Networking/CDN types in the RG

```kql
Resources
| where resourceGroup =~ '$RG'
| where type startswith 'microsoft.network/' or type startswith 'microsoft.cdn/'
| summarize Count=count() by type
| order by Count desc
```

---

# 5. Observability, Security, Integration & AI/ML

Covers `microsoft.operationalinsights/*`, `microsoft.insights/*`, `microsoft.operationsmanagement/*`, `microsoft.securityinsights/*`, `microsoft.keyvault/*`, `microsoft.containerregistry/*`, `microsoft.apimanagement/*`, `microsoft.servicebus/*`, `microsoft.eventhub/*`, `microsoft.eventgrid/*`, `microsoft.logic/*`, `microsoft.datafactory/*`, `microsoft.synapse/*`, `microsoft.databricks/*`, `microsoft.machinelearningservices/*`, `microsoft.cognitiveservices/*`, `microsoft.search/*`, `microsoft.signalrservice/*`, `microsoft.web/staticsites`. See [`ai-ml-integration-cost-analysis.md`](./ai-ml-integration-cost-analysis.md).

### 5.1 DOMAIN COMPLETENESS GUARD (run first within this domain)

```kql
Resources
| where resourceGroup =~ '$RG'
| where type startswith 'microsoft.operationalinsights'
   or type startswith 'microsoft.insights'
   or type startswith 'microsoft.operationsmanagement'
   or type startswith 'microsoft.securityinsights'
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

### 5.2 Log Analytics workspaces with Microsoft Sentinel enabled (Sentinel surcharge)

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.operationsmanagement/solutions'
| where name startswith 'SecurityInsights'
| extend workspace = tostring(properties.workspaceResourceId)
| project name, workspace, resourceGroup
```

**Cost note (approximate):** Sentinel adds an analytics surcharge **on top of** Log Analytics ingestion for the linked workspace. Evaluate commitment tiers and data-collection-rule filtering to cut ingested volume.

### 5.3 Classic (non-workspace-based) Application Insights needing migration

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.insights/components'
| extend mode = tostring(properties.IngestionMode), ws = tostring(properties.WorkspaceResourceId)
| where mode != 'LogAnalytics' or isempty(ws)
| project name, mode, workspace=ws, note='Classic/legacy App Insights - migrate to workspace-based to enable Basic logs & commitment tiers'
```

> **Retirement:** Classic Application Insights is retired — migrate to workspace-based to unlock Basic logs, commitment tiers, and unified retention pricing.

### 5.4 Azure OpenAI / Cognitive Services accounts (kind + SKU)

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.cognitiveservices/accounts'
| project name, kind, sku=tostring(sku.name), customSubDomain=tostring(properties.customSubDomainName), location
```

### 5.5 Cognitive Services deployments — flag Provisioned (PTU) SKUs

```kql
resources
| where type =~ 'microsoft.cognitiveservices/accounts/deployments'
| where resourceGroup =~ '$RG'
| extend skuName = tostring(sku.name), capacity = toint(sku.capacity), model = tostring(properties.model.name)
| project account=split(id,'/')[8], deployment=name, model, skuName, capacityPTU=capacity, isProvisioned = skuName has 'Provisioned'
| order by isProvisioned desc
```

**Cost note (approximate):** **Provisioned (PTU)** deployments bill for reserved throughput **continuously**, regardless of token usage. For low/variable load, Standard pay-as-you-go (per-token) is usually cheaper. Confirm PTU utilization in Monitor before keeping. See [`ai-ml-integration-cost-analysis.md`](./ai-ml-integration-cost-analysis.md).

### 5.6 ACR registries: SKU + geo-replica count

```kql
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

**Cost note (approximate):** Only **Premium** ACR supports geo-replication; each replica region adds the full per-region storage/throughput cost. Drop unused replica regions and right-size the SKU tier.

### 5.7 Synapse dedicated SQL pools NOT paused (off-hours compute waste)

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.synapse/workspaces/sqlpools'
| extend status = tostring(properties.status), dwu = tostring(sku.name)
| where status =~ 'Online'
| project workspace=split(id,'/')[8], pool=name, status, dwu, note='Pause off-hours to stop compute billing'
```

**Action:** Pause dedicated SQL pools when idle (storage still bills, compute stops). Automate pause/resume on a schedule.

### 5.8 AML compute clusters with `min_nodes > 0` (never scale to zero)

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.machinelearningservices/workspaces/computes'
| extend computeType = tostring(properties.computeType), minNodes = toint(properties.properties.scaleSettings.minNodeCount)
| where computeType =~ 'AmlCompute' and minNodes > 0
| project workspace=split(id,'/')[8], compute=name, minNodes, note='Set min nodes to 0 to de-allocate when idle'
```

**Cost note (approximate):** AML compute clusters bill per node-hour while `min_nodes` nodes stay allocated. Setting `min_nodes=0` de-allocates the cluster when idle.

### 5.9 API Management: Developer tier (no SLA) or oversized Premium

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.apimanagement/service'
| extend skuName = tostring(sku.name), capacity = toint(sku.capacity)
| project name, skuName, units=capacity, location, flag = case(skuName =~ 'Developer','Developer tier has no SLA - not for prod', skuName =~ 'Premium','Verify multi-region/VNet need vs Standard v2','')
```

**Cost note (approximate):** Developer tier is cheap but has **no SLA** (flag if used in prod). Premium is expensive — confirm multi-region or classic-VNet injection is actually required, else **Standard v2** may suffice.

### 5.10 Event Hubs namespaces: high static throughput units + Auto-Inflate off

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.eventhub/namespaces'
| extend tu = toint(sku.capacity), autoInflate = tobool(properties.isAutoInflateEnabled)
| where autoInflate == false and tu > 1
| project name, throughputUnits=tu, autoInflate, note='Enable Auto-Inflate (free) to scale TUs with load instead of paying for peak'
```

### 5.11 Service Bus Premium namespaces (verify messaging-unit count)

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.servicebus/namespaces'
| extend skuName = tostring(sku.name), mu = toint(sku.capacity)
| where skuName =~ 'Premium'
| project name, skuName, messagingUnits=mu, note='Downgrade to Standard if low-throughput; reduce MUs to match load'
```

### 5.12 Azure AI Search: search units (replicas × partitions) for right-sizing

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.search/searchservices'
| extend replicas = toint(properties.replicaCount), partitions = toint(properties.partitionCount)
| project name, sku=tostring(sku.name), replicas, partitions, searchUnits = replicas * partitions, location
```

**Cost note (approximate):** AI Search bills per **search unit = replicas × partitions**. Reduce replicas (query throughput/HA) or partitions (index size) to match actual need.

### 5.13 Logic Apps Standard on dedicated WS plans (24/7 compute)

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.web/sites'
| where kind has 'workflowapp'
| extend plan = tostring(properties.serverFarmId)
| project name, kind, appServicePlan=split(plan,'/')[8], note='Standard Logic App = always-on plan cost; compare to Consumption for low volume'
```

### 5.14 Idle Key Vault Managed HSM clusters (flat hourly per cluster)

```kql
resources
| where resourceGroup =~ '$RG'
| where type =~ 'microsoft.keyvault/managedhsms'
| project name, sku=tostring(sku.name), location, note='Managed HSM billed hourly per cluster whether used or not - decommission if idle'
```

**Cost note (approximate):** Managed HSM bills a flat per-cluster hourly rate (~$4.80/hr ≈ ~$3,500/mo) **whether or not** it is used. Decommission idle clusters.

### 5.15 COMPLETENESS-GUARD — re-run 5.1 to confirm every type in this lane was touched

> The DOMAIN COMPLETENESS GUARD in 5.1 doubles as this lane's self-verification: every `type` it returns must be explained by one of 5.2–5.14 or escalated as uncovered.

---

# 6. Governance, Cost Truth & Completeness (FinOps agent — runs LAST)

Owned by the FinOps / Cost-Truth / Completeness agent. This lane owns reconciliation, Advisor cross-checks, governance, and guardrails. See [`finops-framework-and-tooling.md`](./finops-framework-and-tooling.md) and [`resource-coverage-matrix.md`](./resource-coverage-matrix.md).

### 6.1 Azure Hybrid Benefit candidates (Windows VMs paying license premium)

```kql
Resources
| where type =~ 'microsoft.compute/virtualmachines'
| where resourceGroup =~ '$RG'
| extend lic=tostring(properties.licenseType), os=tostring(properties.storageProfile.osDisk.osType)
| where os=='Windows' and (isempty(lic) or lic !in ('Windows_Server','Windows_Client'))
| project name, vmSize=tostring(properties.hardwareProfile.vmSize), lic
```

### 6.2 Deprecated / retiring SKUs (consolidated retirement scan)

```kql
Resources
| where resourceGroup =~ '$RG'
| where (type=~'microsoft.network/publicipaddresses' and tostring(sku.name)=='Basic')
   or (type=~'microsoft.network/applicationgateways' and tostring(sku.tier) in ('Standard','WAF'))
| project name, type, sku=tostring(sku.name), tier=tostring(sku.tier), location
```

**Retirements flagged (verify current dates against Azure Updates):**
- Basic SKU public IP — retired (migrate to Standard).
- Basic SKU Load Balancer — retired (migrate to Standard).
- Application Gateway v1 (`Standard`/`WAF`) — retiring 28 Apr 2026 (migrate to v2).
- Non-AZ VPN gateway SKUs — no new create after 1 Nov 2025, retire Sep 2026.
- Classic Front Door / classic CDN — migrate to Front Door Standard/Premium.
- Classic Application Insights — retired (migrate to workspace-based).

### 6.3 Empty resource group detection (no child resources)

```kql
ResourceContainers
| where type =~ 'microsoft.resources/subscriptions/resourcegroups'
| where resourceGroup =~ '$RG'
| extend rgAndSub = strcat(resourceGroup,'--',subscriptionId)
| join kind=leftouter (
    Resources
    | extend rgAndSub = strcat(resourceGroup,'--',subscriptionId)
    | summarize count() by rgAndSub
  ) on rgAndSub
| where isnull(count_)
| project subscriptionId, resourceGroup, location, tags
```

### 6.4 Untagged resources (blocks cost allocation)

```kql
Resources
| where resourceGroup =~ '$RG'
| where isnull(tags) or tags == '{}'
| project name, type, location
| order by type asc
```

### 6.5 Cost-driving configuration changes in the last 14 days (`resourcechanges`)

```kql
resourcechanges
| where properties.targetResourceId contains '$RG'
| extend t=todatetime(properties.changeAttributes.timestamp), ct=tostring(properties.changeType), who=tostring(properties.changeAttributes.changedBy), rt=tostring(properties.targetResourceType)
| where t > ago(14d)
| project t, ct, who, rt, properties.changes
| order by t desc
```

> `resourcechanges` retains roughly the last 14 days. Use it to correlate a cost spike with a SKU change, scale-up, or new-resource creation, and to attribute it to a principal.

### 6.6 Consolidated multi-orphan scan (one query, all common orphans)

```kql
resources
| where resourceGroup =~ '$RG'
| where (type=~'microsoft.network/routetables' and (isnull(properties.subnets) or array_length(properties.subnets) == 0))
   or (type=~'microsoft.network/networksecuritygroups' and isnull(properties.networkInterfaces) and isnull(properties.subnets))
   or (type=~'microsoft.network/networkinterfaces' and isnull(properties.privateEndpoint) and isnull(properties.privateLinkService) and (isnull(properties.hostedWorkloads) or array_length(properties.hostedWorkloads) == 0) and properties !has 'virtualmachine')
   or (type=~'microsoft.compute/availabilitysets' and (isnull(properties.virtualMachines) or array_length(properties.virtualMachines) == 0) and not(name endswith '-asr'))
   or (type=~'microsoft.network/ipgroups' and (isnull(properties.firewalls) or array_length(properties.firewalls) == 0) and (isnull(properties.firewallPolicies) or array_length(properties.firewallPolicies) == 0))
   or (type=~'microsoft.network/trafficmanagerprofiles' and (isnull(properties.endpoints) or array_length(properties.endpoints) == 0))
   or (type=~'microsoft.network/ddosprotectionplans' and (isnull(properties.virtualNetworks) or array_length(properties.virtualNetworks) == 0))
| project name, type, resourceGroup, location
```

> A fast single-pass sweep across route tables, NSGs, NICs, availability sets, IP groups, Traffic Manager profiles, and DDoS plans. Every empty-collection test uses `array_length(...) == 0` (guarded by `isnull`), never a `'[]'` string compare. Cross-check hits against the per-domain queries (sections 3–5) before recommending deletion.
>
> Row-count variant — emit the orphan count by type so an empty result is provably a true zero rather than a property-path typo:
>
> ```kql
> resources
> | where resourceGroup =~ '$RG'
> | where (type=~'microsoft.network/routetables' and (isnull(properties.subnets) or array_length(properties.subnets) == 0))
>    or (type=~'microsoft.network/networksecuritygroups' and isnull(properties.networkInterfaces) and isnull(properties.subnets))
>    or (type=~'microsoft.network/networkinterfaces' and isnull(properties.privateEndpoint) and isnull(properties.privateLinkService) and (isnull(properties.hostedWorkloads) or array_length(properties.hostedWorkloads) == 0) and properties !has 'virtualmachine')
>    or (type=~'microsoft.compute/availabilitysets' and (isnull(properties.virtualMachines) or array_length(properties.virtualMachines) == 0) and not(name endswith '-asr'))
>    or (type=~'microsoft.network/ipgroups' and (isnull(properties.firewalls) or array_length(properties.firewalls) == 0) and (isnull(properties.firewallPolicies) or array_length(properties.firewallPolicies) == 0))
>    or (type=~'microsoft.network/trafficmanagerprofiles' and (isnull(properties.endpoints) or array_length(properties.endpoints) == 0))
>    or (type=~'microsoft.network/ddosprotectionplans' and (isnull(properties.virtualNetworks) or array_length(properties.virtualNetworks) == 0))
> | summarize orphanCount=count() by type
> ```

### 6.7 FINAL RECONCILE — type census for the whole RG (must match section 1.2)

```kql
Resources
| where resourceGroup =~ '$RG'
| summarize Count=count() by type
| order by Count desc
```

> Reconciliation gate: the type list here must equal the distinct types from 1.1, and every type must be explained by exactly one domain pack (2.14 / 3.11 / 4.19 / 5.1) or by this governance lane. Any unmatched type is a coverage gap — the report is **not complete** until it is resolved.

---

# 7. Cross-resource dependency mapping (supporting queries)

These do not measure cost directly but explain *why* a resource exists, preventing false "orphan" calls and surfacing blast radius before a deletion recommendation.

### 7.1 App Service -> Storage connections

```kql
Resources
| where type =~ 'microsoft.web/sites'
| where resourceGroup =~ '$RG'
| mv-expand setting = properties.siteConfig.appSettings
| where setting.value contains 'blob.core.windows.net' or setting.value contains 'table.core.windows.net' or setting.value contains 'queue.core.windows.net'
| project appName=name, settingName=tostring(setting.name), endpoint=tostring(setting.value)
```

### 7.2 App Service -> Redis connections

```kql
Resources
| where type =~ 'microsoft.web/sites'
| where resourceGroup =~ '$RG'
| mv-expand setting = properties.siteConfig.appSettings
| where setting.value contains '.redis.cache.windows.net'
| project appName=name, settingName=tostring(setting.name), redisEndpoint=tostring(setting.value)
```

### 7.3 App Service -> SQL connections

```kql
Resources
| where type =~ 'microsoft.web/sites'
| where resourceGroup =~ '$RG'
| mv-expand cs = properties.siteConfig.connectionStrings
| where cs.value contains '.database.windows.net'
| project appName=name, connectionName=tostring(cs.name), connectionType=tostring(cs.type)
```

> `siteConfig.appSettings` / `connectionStrings` are not always populated in Resource Graph — if empty, confirm with `az webapp config appsettings list` / `az webapp config connection-string list`.

### 7.4 Expiring certificates (operational risk, not direct cost)

```kql
Resources
| where type =~ 'microsoft.web/certificates'
| where resourceGroup =~ '$RG'
| extend expirationDate = todatetime(properties.expirationDate)
| where expirationDate < now() + 90d
| project name, resourceGroup, expirationDate, properties.subjectName, daysUntilExpiry=datetime_diff('day', expirationDate, now())
| order by expirationDate asc
```

---

# 8. SKU inventory (supporting)

### 8.1 All resources with SKU details

```kql
Resources
| where resourceGroup =~ '$RG'
| where isnotnull(sku)
| project name, type, skuName=tostring(sku.name), skuTier=tostring(sku.tier), skuSize=tostring(sku.size), skuCapacity=toint(sku.capacity), location
| order by type asc
```

### 8.2 Large-SKU spot check (managed services worth right-sizing)

```kql
Resources
| where resourceGroup =~ '$RG'
| where type in~ ('microsoft.web/serverfarms','microsoft.cache/redis','microsoft.sql/servers/databases','microsoft.dbforpostgresql/flexibleservers')
| project name, type, sku=tostring(sku.name), tier=tostring(sku.tier), location
| order by type asc
```

---

# 9. Operational notes

- **Source of truth:** Resource Graph tells you *what exists and how it is configured* — it does **not** report spend. Pair every finding with the **Cost Management Query API** (ActualCost for invoiced cost, AmortizedCost to spread RI/SP) and the **Azure Retail Prices API** for unit rates. All `$/mo` figures in this file are **approximate** and for triage only.
- **Latency:** Resource Graph can lag actual state by ~10 minutes. A just-deleted resource may still appear; a just-created one may not.
- **Scope:** Always pass `--subscriptions "$SUB_ID"`. Cross-tenant queries require Lighthouse/delegated access.
- **Case sensitivity:** Compare `type` and `resourceGroup` with `=~` / `!~`.
- **Date math portability:** Resource Graph KQL uses `ago(90d)` / `now()` internally (no shell date needed). When you compute a cutoff in the shell to feed a query or `az` filter, use the portable forms below:

```bash
# macOS (BSD date): 90 days ago in ISO-8601
CUTOFF=$(date -v-90d -u +%Y-%m-%dT%H:%M:%SZ)

# GNU/Linux (coreutils date): equivalent
CUTOFF=$(date -d '90 days ago' -u +%Y-%m-%dT%H:%M:%SZ)

echo "$CUTOFF"
```

- **Pagination:** Single response cap is 1000 rows — page with `--first 1000` + `--skip-token` (section "Pagination" above) for large RGs; prefer `summarize` for aggregates.
- **Completeness contract:** No report ships until section 6.7 reconciles against section 1 with every type explained.
