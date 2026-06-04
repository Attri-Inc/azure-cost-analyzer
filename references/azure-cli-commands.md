# Azure CLI Commands Reference

Organized by resource type and FinOps topic. Every command is copy-paste runnable. The
standard placeholders are:

- `$RG` — resource group name
- `$SUB_ID` — subscription ID (`az account show --query id -o tsv`)
- `$REGION` — Azure region in ARM form (e.g. `eastus`)

> Some commands in the original sections of this file use `$SUB`; both `$SUB` and `$SUB_ID`
> refer to the subscription ID. Set both for convenience: `export SUB_ID=$(az account show --query id -o tsv); export SUB=$SUB_ID`.

**Cost methodology is LIVE-first.** Actual and amortized spend come from the Cost Management
Query API; unit rates come from the Azure Retail Prices API. Treat every price you compute as
**approximate** and cite the live API as the source of truth. The offline
[`pricing-reference.md`](pricing-reference.md) is a fallback only — never quote it as
authoritative. Deep playbooks live in
[`commitment-discounts.md`](commitment-discounts.md),
[`networking-cost-analysis.md`](networking-cost-analysis.md),
[`ai-ml-integration-cost-analysis.md`](ai-ml-integration-cost-analysis.md), and
[`finops-framework-and-tooling.md`](finops-framework-and-tooling.md). Completeness is enforced
by the enumerate → coverage-matrix → reconcile engine in
[`resource-coverage-matrix.md`](resource-coverage-matrix.md) and
[`matrix-keys.txt`](matrix-keys.txt).

**Required RBAC (operator).** Grant the read roles below at subscription (or RG) scope:
- **Cost Management Reader** — all Cost Management Query / cost-detail / budget-read calls
  (this is the correct role name; there is no "billing-reader" role).
- **Reader** — resource inventory, SKU/config reads, and `az monitor metrics` utilization.
- **Advisor read** (covered by Reader / Cost Management Reader) — `az advisor recommendation list`.
- **Billing Reader** at the **billing-account/billing-profile** scope — additionally required for
  reservation and savings-plan purchase recommendations and reservation utilization.
- **Carbon Optimization Reader** — only for the carbon-emissions report call.

---

## Date Portability (macOS vs GNU/Linux)

Every command below uses BSD `date` (`date -v`), which is the default on macOS. On
GNU/Linux (and most CI images) use `date -d` instead. Set a helper at the top of any
script so the rest of the commands are portable:

```bash
# Portable "N days/months ago" and "now" in UTC ISO-8601.
# macOS (BSD date):
ago()  { date -u -v-"$1" +%Y-%m-%dT%H:%M:%SZ; }   # e.g. ago 30d, ago 6m
agod() { date -u -v-"$1" +%Y-%m-%d; }             # date-only
now()  { date -u +%Y-%m-%dT%H:%M:%SZ; }
nowd() { date -u +%Y-%m-%d; }

# GNU/Linux (coreutils date) — redefine the same helpers:
# ago()  { date -u -d "-${1/d/ days} ${1/m/ months}" +%Y-%m-%dT%H:%M:%SZ; }  # simplify per-unit
# Practical equivalents:
#   date -u -v-30d +%Y-%m-%dT%H:%M:%SZ   ==   date -u -d '30 days ago' +%Y-%m-%dT%H:%M:%SZ
#   date -u -v-6m  +%Y-%m-%d             ==   date -u -d '6 months ago' +%Y-%m-%d
#   date -u -v-1m  +%Y-%m-%d             ==   date -u -d '1 month ago'  +%Y-%m-%d
#   date -u -v-14d +%Y-%m-%dT%H:%M:%SZ   ==   date -u -d '14 days ago' +%Y-%m-%dT%H:%M:%SZ
```

Throughout this file, wherever you see `date -u -v-30d ...` (macOS), the GNU/Linux form is
`date -u -d '30 days ago' ...`. The same pattern applies to `-v-7d` → `'7 days ago'`,
`-v-6m` → `'6 months ago'`, `-v-1m` → `'1 month ago'`, and `-v-14d` → `'14 days ago'`.

---

## General Resource Discovery

```bash
# List all resources in a resource group
az resource list --resource-group "$RG" --output json

# List resources with specific type
az resource list --resource-group "$RG" --resource-type "Microsoft.Web/sites" --output json

# Get resource count by type
az resource list --resource-group "$RG" --query "[].type" --output json | jq 'group_by(.) | map({type: .[0], count: length}) | sort_by(.count) | reverse'

# Get resource group details (location, tags, provisioning state)
az group show --name "$RG" --output json

# List all tags on a resource group
az tag list --resource-id "/subscriptions/$SUB_ID/resourceGroups/$RG" --output json
```

---

## App Service

### App Service Plans

```bash
# List all App Service Plans
az appservice plan list --resource-group "$RG" --output json

# Get plan details (SKU, worker count, capacity)
az appservice plan show --name "$PLAN_NAME" --resource-group "$RG" --output json

# List apps in a plan
az appservice plan show --name "$PLAN_NAME" --resource-group "$RG" --query "numberOfSites"

# SKU, app density, worker count across all plans (empty-plan & consolidation candidates)
az appservice plan list -g "$RG" --query "[].{name:name,sku:sku.name,tier:sku.tier,workers:numberOfWorkers,apps:numberOfSites}" -o json

# Get plan metrics (CPU, memory, HTTP queue length)
az monitor metrics list --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Web/serverfarms/$PLAN_NAME" \
  --metric CpuPercentage MemoryPercentage \
  --interval PT1H \
  --start-time "$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --output json
```

### Web Apps

```bash
# List all web apps
az webapp list --resource-group "$RG" --output json

# Get web app details
az webapp show --name "$APP_NAME" --resource-group "$RG" --output json

# Get web app configuration (runtime, always-on, etc.)
az webapp config show --name "$APP_NAME" --resource-group "$RG" --output json

# Get app settings
az webapp config appsettings list --name "$APP_NAME" --resource-group "$RG" --output json

# Get connection strings
az webapp config connection-string list --name "$APP_NAME" --resource-group "$RG" --output json

# List deployment slots
az webapp deployment slot list --name "$APP_NAME" --resource-group "$RG" --output json

# Get custom domains
az webapp config hostname list --webapp-name "$APP_NAME" --resource-group "$RG" --output json

# Get SSL bindings
az webapp config ssl list --resource-group "$RG" --output json

# Get outbound IP addresses
az webapp show --name "$APP_NAME" --resource-group "$RG" --query "possibleOutboundIpAddresses" --output tsv

# Get web app metrics (requests, response time, HTTP errors)
az monitor metrics list --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Web/sites/$APP_NAME" \
  --metric Requests AverageResponseTime Http5xx \
  --interval P1D \
  --start-time "$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --output json

# Get VNET integration
az webapp vnet-integration list --name "$APP_NAME" --resource-group "$RG" --output json
```

### Function Apps

```bash
# List all function apps
az functionapp list --resource-group "$RG" --output json

# Get function app details
az functionapp show --name "$FUNC_NAME" --resource-group "$RG" --output json

# Get function app settings
az functionapp config appsettings list --name "$FUNC_NAME" --resource-group "$RG" --output json

# List functions in app
az functionapp function list --name "$FUNC_NAME" --resource-group "$RG" --output json
```

---

## Storage

```bash
# List storage accounts
az storage account list --resource-group "$RG" --output json

# Get storage account details (SKU, replication, access tier, kind)
az storage account show --name "$STORAGE_NAME" --resource-group "$RG" --output json

# Get storage account keys (needed for container/blob operations)
az storage account keys list --account-name "$STORAGE_NAME" --resource-group "$RG" --output json

# List containers
az storage container list --account-name "$STORAGE_NAME" --auth-mode login --output json

# Get blob service properties (CORS, soft delete, versioning)
az storage account blob-service-properties show --account-name "$STORAGE_NAME" --resource-group "$RG" --output json

# Get storage metrics (capacity, transactions, ingress, egress)
az monitor metrics list --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Storage/storageAccounts/$STORAGE_NAME" \
  --metric UsedCapacity \
  --interval P1D \
  --start-time "$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --output json

# Get blob service metrics (transactions by API)
az monitor metrics list --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Storage/storageAccounts/$STORAGE_NAME/blobServices/default" \
  --metric Transactions \
  --interval P1D \
  --start-time "$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --output json

# Get lifecycle management policy
az storage account management-policy show --account-name "$STORAGE_NAME" --resource-group "$RG" --output json 2>/dev/null

# Get CORS rules
az storage cors list --account-name "$STORAGE_NAME" --services b --auth-mode login --output json 2>/dev/null

# Check network rules
az storage account network-rule list --account-name "$STORAGE_NAME" --resource-group "$RG" --output json
```

---

## Redis Cache

```bash
# List Redis caches
az redis list --resource-group "$RG" --output json

# Get Redis details (SKU, port, SSL, clustering)
az redis show --name "$REDIS_NAME" --resource-group "$RG" --output json

# Get Redis metrics (memory, CPU, connections, cache hits/misses)
az monitor metrics list --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Cache/redis/$REDIS_NAME" \
  --metric usedmemory serverLoad connectedclients cachehits cachemisses totalcommandsprocessed evictedkeys \
  --interval PT1H \
  --start-time "$(date -u -v-7d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --output json

# List Redis databases (if non-clustered)
az redis list-keys --name "$REDIS_NAME" --resource-group "$RG" --output json

# Get Redis firewall rules
az redis firewall-rules list --name "$REDIS_NAME" --resource-group "$RG" --output json

# Get Redis patching schedule
az redis patch-schedule show --name "$REDIS_NAME" --resource-group "$RG" --output json 2>/dev/null
```

### Redis Enterprise

```bash
# List Redis Enterprise clusters
az redisenterprise list --resource-group "$RG" --output json 2>/dev/null

# Get Redis Enterprise details
az redisenterprise show --name "$REDIS_ENT_NAME" --resource-group "$RG" --output json 2>/dev/null

# List databases in enterprise cluster
az redisenterprise database list --cluster-name "$REDIS_ENT_NAME" --resource-group "$RG" --output json 2>/dev/null
```

> Retirement note: the classic **Azure Cache for Redis (Basic/Standard/Premium)** continues, but
> Microsoft now steers new workloads to **Azure Managed Redis** (Redis Enterprise-based). The
> legacy `Microsoft.Cache/Redis` SKUs are not deprecated yet — verify current status against the
> Retail Prices API rather than assuming a price.

---

## SQL Database

```bash
# List SQL servers
az sql server list --resource-group "$RG" --output json

# Get SQL server details
az sql server show --name "$SQL_SERVER" --resource-group "$RG" --output json

# List databases on server
az sql db list --server "$SQL_SERVER" --resource-group "$RG" --output json

# Get database details (SKU, size, DTU/vCore)
az sql db show --name "$DB_NAME" --server "$SQL_SERVER" --resource-group "$RG" --output json

# Get database usage metrics
az sql db list-usages --name "$DB_NAME" --server "$SQL_SERVER" --resource-group "$RG" --output json

# Get firewall rules
az sql server firewall-rule list --server "$SQL_SERVER" --resource-group "$RG" --output json

# Get threat detection policy
az sql db threat-policy show --name "$DB_NAME" --server "$SQL_SERVER" --resource-group "$RG" --output json 2>/dev/null

# Get auditing policy
az sql db audit-policy show --name "$DB_NAME" --server "$SQL_SERVER" --resource-group "$RG" --output json 2>/dev/null

# Get database metrics (DTU, CPU, storage, connections)
az monitor metrics list --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Sql/servers/$SQL_SERVER/databases/$DB_NAME" \
  --metric dtu_consumption_percent cpu_percent storage_percent connection_successful \
  --interval PT1H \
  --start-time "$(date -u -v-7d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --output json
```

---

## PostgreSQL Flexible Server

```bash
# List PostgreSQL flexible servers
az postgres flexible-server list --resource-group "$RG" --output json

# Get server details
az postgres flexible-server show --name "$PG_SERVER" --resource-group "$RG" --output json

# List databases
az postgres flexible-server db list --server-name "$PG_SERVER" --resource-group "$RG" --output json

# Get firewall rules
az postgres flexible-server firewall-rule list --name "$PG_SERVER" --resource-group "$RG" --output json

# Get server parameters
az postgres flexible-server parameter list --server-name "$PG_SERVER" --resource-group "$RG" --output json

# Get backup configuration
az postgres flexible-server show --name "$PG_SERVER" --resource-group "$RG" --query "backup" --output json
```

---

## Monitoring

### Log Analytics Workspace

```bash
# List Log Analytics workspaces
az monitor log-analytics workspace list --resource-group "$RG" --output json

# Get workspace details (SKU, retention, daily cap)
az monitor log-analytics workspace show --workspace-name "$WORKSPACE_NAME" --resource-group "$RG" --output json

# Get workspace usage (ingestion volume)
az monitor log-analytics workspace show --workspace-name "$WORKSPACE_NAME" --resource-group "$RG" --query "workspaceCapping" --output json

# List connected data sources
az monitor log-analytics workspace data-export list --workspace-name "$WORKSPACE_NAME" --resource-group "$RG" --output json 2>/dev/null

# Get workspace linked services
az monitor log-analytics workspace linked-service list --workspace-name "$WORKSPACE_NAME" --resource-group "$RG" --output json 2>/dev/null
```

### Application Insights

```bash
# List App Insights components
az monitor app-insights component show --resource-group "$RG" --output json 2>/dev/null
# or list:
az resource list --resource-group "$RG" --resource-type "Microsoft.Insights/components" --output json

# Get App Insights details
az monitor app-insights component show --app "$AI_NAME" --resource-group "$RG" --output json

# Get App Insights billing info (daily cap, current usage)
az monitor app-insights component billing show --app "$AI_NAME" --resource-group "$RG" --output json 2>/dev/null
```

### Alert Rules

```bash
# List metric alert rules
az monitor metrics alert list --resource-group "$RG" --output json

# List activity log alerts
az monitor activity-log alert list --resource-group "$RG" --output json 2>/dev/null

# List action groups
az monitor action-group list --resource-group "$RG" --output json
```

---

## Networking

```bash
# List virtual networks
az network vnet list --resource-group "$RG" --output json

# List subnets in a VNet
az network vnet subnet list --vnet-name "$VNET_NAME" --resource-group "$RG" --output json

# List NSGs
az network nsg list --resource-group "$RG" --output json

# List NSG rules
az network nsg rule list --nsg-name "$NSG_NAME" --resource-group "$RG" --output json

# List public IPs
az network public-ip list --resource-group "$RG" --output json

# List load balancers
az network lb list --resource-group "$RG" --output json

# List application gateways
az network application-gateway list --resource-group "$RG" --output json

# List private endpoints
az network private-endpoint list --resource-group "$RG" --output json

# List private DNS zones
az network private-dns zone list --resource-group "$RG" --output json

# List NAT gateways
az network nat gateway list --resource-group "$RG" --output json

# List network interfaces
az network nic list --resource-group "$RG" --output json

# List route tables
az network route-table list --resource-group "$RG" --output json
```

> For the full SKU-aware + utilization-metric networking workflow (App Gateway, Firewall, VPN,
> Bastion, LB, NAT, PE, DNS, DDoS, Traffic Manager, Front Door, CDN, VNet-peering, and the
> bandwidth-meter Cost Management query) see the dedicated
> **[Full Networking — SKU + Utilization + Data Transfer](#full-networking--sku--utilization--data-transfer)**
> section below and the playbook [`networking-cost-analysis.md`](networking-cost-analysis.md).

---

## Compute

```bash
# List VMs
az vm list --resource-group "$RG" --output json --show-details

# Get VM details (size, OS, disks)
az vm show --name "$VM_NAME" --resource-group "$RG" --output json

# Get VM metrics (CPU, memory, disk IOPS)
az monitor metrics list --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Compute/virtualMachines/$VM_NAME" \
  --metric "Percentage CPU" "Available Memory Bytes" "Disk Read Bytes" "Disk Write Bytes" \
  --interval PT1H \
  --start-time "$(date -u -v-7d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --output json

# List disks
az disk list --resource-group "$RG" --output json

# Get disk details
az disk show --name "$DISK_NAME" --resource-group "$RG" --output json

# List VMSS
az vmss list --resource-group "$RG" --output json

# List availability sets
az vm availability-set list --resource-group "$RG" --output json
```

> The expanded compute workflow — power state, license type, ephemeral OS disk, VMSS Spot /
> autoscale, AKS tier + node pools, Container Apps scale rules, Functions plan/always-ready,
> Batch low-priority, Service Fabric — is in
> **[Expanded Compute — State, SKU, Scale & Idle Detection](#expanded-compute--state-sku-scale--idle-detection)**.
> Commitment-discount commands (Reserved Instances, Savings Plans, Azure Hybrid Benefit) are in
> **[Compute Commitment & Rate Optimization](#compute-commitment--rate-optimization)** and the
> playbook [`commitment-discounts.md`](commitment-discounts.md).

---

## Key Vault

```bash
# List Key Vaults
az keyvault list --resource-group "$RG" --output json

# Get Key Vault details
az keyvault show --name "$KV_NAME" --resource-group "$RG" --output json

# List secrets (names only)
az keyvault secret list --vault-name "$KV_NAME" --output json --query "[].{name:name, enabled:attributes.enabled, expires:attributes.expires}"

# List keys
az keyvault key list --vault-name "$KV_NAME" --output json --query "[].{name:name, enabled:attributes.enabled, expires:attributes.expires}"

# List certificates
az keyvault certificate list --vault-name "$KV_NAME" --output json --query "[].{name:name, enabled:attributes.enabled, expires:attributes.expires}"
```

---

## App Service Certificates & Domains

```bash
# List App Service certificates
az webapp config ssl list --resource-group "$RG" --output json

# List custom domains across all web apps
for app in $(az webapp list --resource-group "$RG" --query "[].name" --output tsv); do
  echo "=== $app ==="
  az webapp config hostname list --webapp-name "$app" --resource-group "$RG" --output json
done
```

---

## Cost Management

> **Primary cost command is `az rest`.** The `az costmanagement` extension's `query`
> subcommand was **removed** (only `az costmanagement export` remains), so do not use
> `az costmanagement query` / `az cost management query` — call the Cost Management Query
> API directly with `az rest` against api-version `2025-03-01`. The two body `"type"` values
> are `ActualCost` and `AmortizedCost`.

```bash
# Cost for the resource group, grouped by ResourceId (last 6 months, monthly granularity).
# This is the PRIMARY form — the extension's query subcommand no longer exists.
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --body '{
    "type": "ActualCost",
    "timeframe": "Custom",
    "timePeriod": {
      "from": "'"$(date -u -v-6m +%Y-%m-%d)"'",
      "to": "'"$(date -u +%Y-%m-%d)"'"
    },
    "dataset": {
      "granularity": "Monthly",
      "aggregation": {
        "totalCost": { "name": "Cost", "function": "Sum" }
      },
      "grouping": [
        { "type": "Dimension", "name": "ResourceId" }
      ]
    }
  }' --output json

# Get cost by service name
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --body '{
    "type": "ActualCost",
    "timeframe": "Custom",
    "timePeriod": {
      "from": "'"$(date -u -v-6m +%Y-%m-%d)"'",
      "to": "'"$(date -u +%Y-%m-%d)"'"
    },
    "dataset": {
      "granularity": "Monthly",
      "aggregation": {
        "totalCost": { "name": "Cost", "function": "Sum" }
      },
      "grouping": [
        { "type": "Dimension", "name": "ServiceName" }
      ]
    }
  }' --output json
```

> The richer Cost Management surface — ActualCost + AmortizedCost grouped by ResourceId /
> ServiceName / TagKey on the **2025-03-01** API, `generateCostDetailsReport`, live Retail
> Prices `curl` recipes, Advisor score, carbon report, budgets/exports/anomaly scheduled
> actions, and untagged audit — is consolidated in
> **[FinOps Tooling — Cost Truth, Live Pricing & Governance](#finops-tooling--cost-truth-live-pricing--governance)**.

---

## Azure Advisor

```bash
# List all advisor recommendations for the resource group
az advisor recommendation list --resource-group "$RG" --output json

# Filter by category
az advisor recommendation list --resource-group "$RG" --category Cost --output json
az advisor recommendation list --resource-group "$RG" --category Security --output json
az advisor recommendation list --resource-group "$RG" --category HighAvailability --output json
az advisor recommendation list --resource-group "$RG" --category Performance --output json
az advisor recommendation list --resource-group "$RG" --category OperationalExcellence --output json
```

---

## Activity Log

```bash
# Activity log for last 6 months (resource group scope)
az monitor activity-log list --resource-group "$RG" \
  --start-time "$(date -u -v-6m +%Y-%m-%dT%H:%M:%SZ)" \
  --output json --query "[].{time:eventTimestamp, operation:operationName.value, status:status.value, caller:caller, resource:resourceId}"

# Activity log for last 3 months (summarized)
az monitor activity-log list --resource-group "$RG" \
  --start-time "$(date -u -v-3m +%Y-%m-%dT%H:%M:%SZ)" \
  --output json --query "[?status.value=='Succeeded'].{operation:operationName.value, time:eventTimestamp}"

# Filter for write/delete operations only
az monitor activity-log list --resource-group "$RG" \
  --start-time "$(date -u -v-6m +%Y-%m-%dT%H:%M:%SZ)" \
  --output json --query "[?contains(operationName.value, '/write') || contains(operationName.value, '/delete')]"
```

---

## Resource Locks

```bash
# List all locks on the resource group
az lock list --resource-group "$RG" --output json

# List locks on specific resource
az lock list --resource-group "$RG" --resource-name "$RESOURCE_NAME" --resource-type "$RESOURCE_TYPE" --output json
```

---

## Resource Graph (Cross-Resource Queries)

```bash
# Query resources in a specific resource group
az graph query -q "Resources | where resourceGroup =~ '$RG' | summarize count() by type | order by count_ desc" --output json

# Requires: az extension add --name resource-graph
```

See [`resource-graph-queries.md`](resource-graph-queries.md) for comprehensive KQL queries.

---

## Container Apps

```bash
# List Container Apps
az containerapp list --resource-group "$RG" --output json

# Get Container App details
az containerapp show --name "$CA_NAME" --resource-group "$RG" --output json

# Get Container App environment
az containerapp env list --resource-group "$RG" --output json

# Get revision list
az containerapp revision list --name "$CA_NAME" --resource-group "$RG" --output json
```

---

## Cosmos DB

```bash
# List Cosmos DB accounts
az cosmosdb list --resource-group "$RG" --output json

# Get account details
az cosmosdb show --name "$COSMOS_NAME" --resource-group "$RG" --output json

# List databases (SQL API)
az cosmosdb sql database list --account-name "$COSMOS_NAME" --resource-group "$RG" --output json

# List containers in a database
az cosmosdb sql container list --account-name "$COSMOS_NAME" --resource-group "$RG" --database-name "$DB_NAME" --output json

# Get throughput settings
az cosmosdb sql database throughput show --account-name "$COSMOS_NAME" --resource-group "$RG" --name "$DB_NAME" --output json
```

---

# Deep FinOps Command Sets

The sections below map 1:1 to the skill's five analysis agents. Each is exhaustive,
copy-paste runnable, and uses `$RG` / `$SUB_ID` placeholders. Pair them with the coverage
matrix in [`resource-coverage-matrix.md`](resource-coverage-matrix.md) so no resource type is
missed.

---

## Compute Commitment & Rate Optimization

Agent 1 (Compute, Containers & Commitment Discounts). Surfaces every rate-reduction lever:
Reserved Instances, Savings Plans, and Azure Hybrid Benefit (AHB). Full decision logic and
break-even math live in [`commitment-discounts.md`](commitment-discounts.md).

### Reserved Instance & Savings Plan recommendations

```bash
# Reserved Instance purchase recommendations — Shared scope, 30-day look-back
az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Consumption/reservationRecommendations?api-version=2024-08-01&\$filter=properties/scope eq 'Shared'" \
  -o json

# Reserved Instance recommendations — Single (subscription) scope, 30-day look-back
az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Consumption/reservationRecommendations?api-version=2024-08-01&\$filter=properties/scope eq 'Single' and properties/lookBackPeriod eq 'Last30Days'" \
  -o json

# Savings Plan (compute) benefit recommendations — 3-year term, 30-day look-back
az rest --method get \
  --url "https://management.azure.com/providers/Microsoft.CostManagement/benefitRecommendations?api-version=2024-08-01&\$filter=properties/term eq 'P3Y' and properties/lookBackPeriod eq 'Last30Days'" \
  -o json
```

### Existing commitments & utilization (flag waste)

```bash
# List reservation orders, then daily utilization summary for one order (last 30 days)
az reservations reservation-order list -o json
az consumption reservation summary list \
  --reservation-order-id "$ORDER_ID" \
  --grain daily \
  --start-date "$(date -u -v-30d +%Y-%m-%d)" \
  --end-date "$(date -u +%Y-%m-%d)" \
  -o json
# GNU/Linux: --start-date "$(date -u -d '30 days ago' +%Y-%m-%d)"

# Subscription-wide reservation utilization summary (flag any reservation < 90% used)
az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Consumption/reservationSummaries?grain=monthly&api-version=2024-08-01" \
  -o json
```

### Amortized view — surface unused reservation charges

```bash
# Month-to-date amortized cost split by ChargeType + ReservationName.
# UnusedReservation rows = paid-for-but-idle commitment capacity.
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.CostManagement/query?api-version=2023-11-01" \
  --body '{"type":"AmortizedCost","timeframe":"MonthToDate","dataset":{"granularity":"Daily","aggregation":{"totalCost":{"name":"Cost","function":"Sum"}},"grouping":[{"type":"Dimension","name":"ChargeType"},{"type":"Dimension","name":"ReservationName"}]}}' \
  -o json
```

### Azure Hybrid Benefit (AHB) — detect & apply

```bash
# Detect AHB state per VM (licenseType: Windows_Server / RHEL_BYOS / SLES_BYOS / null = pay-as-you-go)
az vm list -g "$RG" --show-details \
  --query "[].{name:name,os:storageProfile.osDisk.osType,size:hardwareProfile.vmSize,licenseType:licenseType}" -o json

# Apply Windows Server AHB to a single VM
az vm update -g "$RG" -n "$VM_NAME" --set licenseType=Windows_Server

# Apply AHB across every VM in the RG from an ID list (example: RHEL BYOS)
az vm update -g "$RG" --license-type RHEL_BYOS --ids $(az vm list -g "$RG" --query "[].id" -o tsv)

# SQL Server AHB on Azure SQL is applied at the DB/elastic-pool level via licenseType
az sql db update -g "$RG" -s "$SQL_SERVER" -n "$DB_NAME" --set licenseType=BasePrice   # BasePrice = AHB; LicenseIncluded = pay-as-you-go

# SQL VM AHB (license type on the SQL VM resource)
az sql vm update -n "$SQL_VM" -g "$RG" --license-type AHUB
```

> AHB caveat: applying `licenseType` asserts you own eligible licenses with Software Assurance.
> This is a compliance assertion, not a technical toggle — flag it for owner confirmation, never
> auto-apply in a report.

### Ephemeral OS disk eligibility

```bash
# diffDiskSettings == null  -> persistent managed OS disk (you are paying for OS disk storage).
# diffDiskSettings.option == 'Local' -> already ephemeral (OS disk is free, on local/cache disk).
az vm show -g "$RG" -n "$VM_NAME" --query "storageProfile.osDisk.diffDiskSettings" -o json
```

### Live retail price lookup (rate truth for commitment modeling)

```bash
# One call returns Consumption + Reservation + Spot + Savings Plan rates for a SKU/region.
curl -s "https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&\$filter=serviceName eq 'Virtual Machines' and armRegionName eq '$REGION' and armSkuName eq 'Standard_D4s_v5'" \
  | jq '.Items[] | {sku:.armSkuName, type:.type, term:.reservationTerm, price:.retailPrice, savingsPlan:.savingsPlan}'
```

> Never hardcode commitment savings percentages. Compute break-even from the live rates above
> and label the result approximate. See [`commitment-discounts.md`](commitment-discounts.md).

---

## Expanded Compute — State, SKU, Scale & Idle Detection

Agent 1. Inventory + state + scale config + Advisor-aligned utilization for every compute and
container surface.

### Single-pass compute inventory

```bash
# Every compute / container / serverless / batch / Service Fabric resource with SKU + location
az resource list -g "$RG" \
  --query "[?starts_with(type,'Microsoft.Compute') || starts_with(type,'Microsoft.ContainerService') || starts_with(type,'Microsoft.App') || starts_with(type,'Microsoft.ContainerInstance') || starts_with(type,'Microsoft.Web') || starts_with(type,'Microsoft.Batch') || starts_with(type,'Microsoft.ServiceFabric')].{name:name,type:type,sku:sku.name,location:location}" \
  -o json
```

### Virtual Machines — power state, size, OS, license

```bash
# powerState + licenseType in one shot (deallocate-vs-stopped + AHB gap detection)
az vm list -g "$RG" --show-details \
  --query "[].{name:name,size:hardwareProfile.vmSize,os:storageProfile.osDisk.osType,powerState:powerState,licenseType:licenseType}" -o json

# Advisor-aligned rightsizing/idle metrics (CPU, memory, network) over 7 days
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Compute/virtualMachines/$VM_NAME" \
  --metric "Percentage CPU" "Available Memory Bytes" "Network Out Total" \
  --interval PT1H \
  --start-time "$(date -u -v-7d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --aggregation Average Maximum -o json
# GNU/Linux: --start-time "$(date -u -d '7 days ago' +%Y-%m-%dT%H:%M:%SZ)"
```

> `powerState` of `VM deallocated` = no compute charge but disks still billed; `VM stopped`
> (not deallocated) = still incurring full compute charge. Flag any "stopped but not
> deallocated" VM as immediate waste.

### Virtual Machine Scale Sets — Spot, autoscale, ephemeral

```bash
# Capacity + Spot priority + eviction policy + maxPrice + ephemeral OS disk
az vmss show -g "$RG" -n "$VMSS_NAME" \
  --query "{capacity:sku.capacity,priority:virtualMachineProfile.priority,eviction:virtualMachineProfile.evictionPolicy,maxPrice:virtualMachineProfile.billingProfile.maxPrice,ephemeral:virtualMachineProfile.storageProfile.osDisk.diffDiskSettings}" \
  -o json

# Autoscale rules bound to the VMSS (fixed capacity = no elasticity = potential waste)
az monitor autoscale list -g "$RG" \
  --query "[?contains(targetResourceUri,'virtualMachineScaleSets/$VMSS_NAME')].{name:name,min:profiles[0].capacity.minimum,max:profiles[0].capacity.maximum,default:profiles[0].capacity.default}" -o json
```

### AKS — control-plane tier, support plan, node pools

```bash
# sku.tier (Free / Standard / Premium) + supportPlan (KubernetesOfficial / AKSLongTermSupport)
az aks show -g "$RG" -n "$AKS_NAME" --query "{tier:sku.tier,supportPlan:supportPlan}" -o json

# Node pools: mode, VM size, Spot priority, autoscale bounds, ephemeral OS disk type
az aks nodepool list -g "$RG" --cluster-name "$AKS_NAME" \
  --query "[].{name:name,mode:mode,vmSize:vmSize,priority:scaleSetPriority,autoscale:enableAutoScaling,min:minCount,max:maxCount,count:count,osDiskType:osDiskType}" -o json
```

> AKS `sku.tier=Premium` implies the paid Long-Term Support plan (LTS) — confirm it is needed.
> `Standard` adds the uptime SLA fee per cluster; `Free` has no control-plane charge but no SLA.

### Container Apps — scale rules & minReplicas

```bash
# minReplicas > 0 = always-on billing floor; scale rules show what drives replica count
az containerapp show -g "$RG" -n "$CA_NAME" \
  --query "{minReplicas:properties.template.scale.minReplicas,maxReplicas:properties.template.scale.maxReplicas,rules:properties.template.scale.rules,cpu:properties.template.containers[0].resources.cpu,memory:properties.template.containers[0].resources.memory}" \
  -o json
```

### Functions — hosting plan & always-on / always-ready

```bash
# Identify hosting kind (Consumption / Elastic Premium / Dedicated / Flex Consumption) per app
az functionapp list -g "$RG" \
  --query "[].{name:name,kind:kind,plan:appServicePlanId,state:state}" -o json

# alwaysOn (Dedicated/Premium) — a paid keep-warm setting
az functionapp config show -g "$RG" -n "$FUNC_NAME" --query "{alwaysOn:alwaysOn}" -o json

# Flex Consumption "always ready" instances (per-instance standing cost) — read site config
az functionapp show -g "$RG" -n "$FUNC_NAME" \
  --query "{sku:sku, alwaysReady:siteConfig.functionAppScaleLimit}" -o json 2>/dev/null
```

### Batch — low-priority vs Spot pools

```bash
# targetLowPriorityNodes is the retired low-priority model; migrate to Spot.
az batch pool list --account-name "$BATCH_ACCT" \
  --query "[].{id:id,vmSize:vmSize,dedicated:targetDedicatedNodes,lowPriority:targetLowPriorityNodes,autoscale:enableAutoScale}" -o json 2>/dev/null
```

> Retirement note: Batch **low-priority VMs** are deprecated in favor of **Spot VMs** for
> user subscription-mode pools. Any non-zero `targetLowPriorityNodes` is a migration flag.

### Service Fabric

```bash
# Managed clusters (Microsoft.ServiceFabric/managedClusters)
az sf cluster list -g "$RG" -o json 2>/dev/null

# Classic clusters with node-type VM sizes
az sf managed-cluster list -g "$RG" -o json 2>/dev/null
```

---

## Full Networking — SKU + Utilization + Data Transfer

Agent 3 (Networking & Data Transfer). For every networking resource: SKU-aware inventory, the
utilization metric that proves over/under-provisioning, and the Cost Management bandwidth query.
Full tactics in [`networking-cost-analysis.md`](networking-cost-analysis.md).

### Domain inventory (completeness seed)

```bash
# All Microsoft.Network/* and Microsoft.Cdn/* resources with SKU + location
az resource list --resource-group "$RG" \
  --query "[?starts_with(type,'Microsoft.Network/') || starts_with(type,'Microsoft.Cdn/')].{name:name,type:type,sku:sku.name,location:location}" -o json
```

### Public IPs

```bash
# SKU (Basic retiring → Standard), allocation, association, idle (no ipConfiguration & no nat = orphan)
az network public-ip list -g "$RG" \
  --query "[].{name:name,sku:sku.name,alloc:publicIPAllocationMethod,ip:ipAddress,assoc:ipConfiguration.id,nat:natGateway.id}" -o json
```

> Retirement: **Basic SKU public IPs retire on 30 September 2025**. Flag every `sku.name == Basic`
> public IP for migration to Standard. Confirm the exact date/price against the live API.

### Load Balancers

```bash
# Empty Standard LB (0 rules / 0 backends) = candidate for removal
az network lb list -g "$RG" \
  --query "[].{name:name,sku:sku.name,rules:length(loadBalancingRules),backends:length(backendAddressPools)}" -o json
```

### Application Gateway (SKU + billed capacity units)

```bash
# Detect v1 (retired), read autoscale bounds and backend count
az network application-gateway list -g "$RG" \
  --query "[].{name:name,tier:sku.tier,sku:sku.name,cap:sku.capacity,min:autoscaleConfiguration.minCapacity,max:autoscaleConfiguration.maxCapacity,backends:length(backendAddressPools)}" -o json

# Billed capacity-unit metrics over 30 days (right-size min/max)
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Network/applicationGateways/$AGW_NAME" \
  --metric EstimatedBilledCapacityUnits CurrentCapacityUnits ComputeUnits Throughput \
  --interval PT1H \
  --start-time "$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" -o json
# GNU/Linux: --start-time "$(date -u -d '30 days ago' +%Y-%m-%dT%H:%M:%SZ)"
```

> Retirement: **Application Gateway v1** is retired. Any `sku.tier` of `Standard`/`WAF` (v1, no
> autoscale) must migrate to v2 (`Standard_v2`/`WAF_v2`).

### Azure Firewall (SKU + throughput + SNAT)

```bash
# Tier (Standard / Premium / Basic) + attached policy + number of public IPs
az network firewall list -g "$RG" \
  --query "[].{name:name,tier:sku.tier,sku:sku.name,policy:firewallPolicy.id,pips:length(ipConfigurations)}" -o json

# Throughput + SNAT port utilization + health (idle Premium = downgrade candidate)
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Network/azureFirewalls/$FW_NAME" \
  --metric Throughput SNATPortUtilization FirewallHealth \
  --interval PT1H \
  --start-time "$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" -o json
```

### VPN / ExpressRoute Gateways

```bash
# Gateway type + SKU + active-active state
az network vnet-gateway list -g "$RG" \
  --query "[].{name:name,type:gatewayType,sku:sku.name,tier:sku.tier,active:activeActive}" -o json

# Tunnel/P2S bandwidth (idle gateway detection)
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Network/virtualNetworkGateways/$GW_NAME" \
  --metric TunnelAverageBandwidth P2SConnectionCount ExpressRouteGatewayBitsPerSecond \
  --interval PT1H \
  --start-time "$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" -o json

# ExpressRoute circuits (SKU/family + provisioned bandwidth)
az network express-route list -g "$RG" \
  --query "[].{name:name,tier:sku.tier,family:sku.family,bw:serviceProviderProperties.bandwidthInMbps,state:circuitProvisioningState}" -o json
```

### NAT Gateway, Bastion, Private Endpoint, DNS, DDoS, Traffic Manager, Front Door, CDN

```bash
# NAT gateways — attached to subnets? (unattached = wasted standing cost)
az network nat gateway list -g "$RG" \
  --query "[].{name:name,sku:sku.name,subnets:length(subnets),pips:length(publicIpAddresses)}" -o json

# Bastion — SKU (Basic/Standard/Premium) + scale units (each unit is billed)
az network bastion list -g "$RG" \
  --query "[].{name:name,sku:sku.name,scaleUnits:scaleUnits}" -o json

# Private endpoints (per-endpoint hourly + per-GB processing) and private DNS zones (per-zone + per-record)
az network private-endpoint list -g "$RG" -o json
az network private-dns zone list -g "$RG" \
  --query "[].{name:name,records:numberOfRecordSets,links:numberOfVirtualNetworkLinks}" -o json

# DDoS protection plans (flat monthly) and Traffic Manager profiles (per-million queries)
az network ddos-protection list -g "$RG" -o json 2>/dev/null
az network traffic-manager profile list -g "$RG" \
  --query "[].{name:name,status:profileStatus,endpoints:length(endpoints)}" -o json 2>/dev/null

# Front Door (Standard/Premium) and CDN profiles (detect classic CDN + count base fees)
az afd profile list -g "$RG" -o json 2>/dev/null
az cdn profile list -g "$RG" --query "[].{name:name,sku:sku.name}" -o json 2>/dev/null
```

> Retirements to flag: **Azure CDN from Edgio** (Standard Microsoft (classic) and Verizon
> profiles) and **Azure DNS Private Resolver / classic CDN** migrations. Microsoft is steering
> all CDN to **Azure Front Door**. Confirm current deadlines against Azure Updates.

### VNet peering enumeration (cross-region data-transfer driver)

```bash
# Loop every VNet, list its peerings; flag global (cross-region) peering — it bills both directions.
for v in $(az network vnet list -g "$RG" --query "[].name" -o tsv); do
  az network vnet peering list -g "$RG" --vnet-name "$v" \
    --query "[].{vnet:'$v',peer:name,state:peeringState,remote:remoteVirtualNetwork.id}" -o json
done
```

### Networking data-transfer spend (Cost Management bandwidth-meter query)

```bash
# Actual cost for the last month grouped by Meter, filtered to bandwidth-related MeterCategories
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2023-11-01" \
  --body '{"type":"ActualCost","timeframe":"Custom","timePeriod":{"from":"'"$(date -u -v-1m +%Y-%m-%d)"'","to":"'"$(date -u +%Y-%m-%d)"'"},"dataset":{"granularity":"None","aggregation":{"totalCost":{"name":"Cost","function":"Sum"}},"grouping":[{"type":"Dimension","name":"Meter"}],"filter":{"dimensions":{"name":"MeterCategory","operator":"In","values":["Bandwidth","Virtual Network","Azure Front Door Service","Content Delivery Network"]}}}}' \
  -o json
# GNU/Linux: replace $(date -u -v-1m +%Y-%m-%d) with $(date -u -d '1 month ago' +%Y-%m-%d)
```

### Live retail networking prices

```bash
curl -s "https://prices.azure.com/api/retail/prices?\$filter=serviceName%20eq%20'Virtual%20Network'%20and%20armRegionName%20eq%20'$REGION'" \
  | jq '.Items[] | {meter:.meterName, sku:.skuName, price:.retailPrice, unit:.unitOfMeasure}'
```

---

## Expanded Data — Storage, Disks, Databases & Backup

Agent 2 (Data, Storage & Backup). Inventory + cost-flag features + utilization for every data
surface.

### Storage accounts — redundancy, tier, and cost-flag features

```bash
# SFTP / NFSv3 / HNS / HTTPS-only flags drive both cost and capability
az storage account list -g "$RG" \
  --query "[].{name:name, sku:sku.name, tier:accessTier, kind:kind, sftp:enableSftp, nfs:enableNfsV3, hns:isHnsEnabled, https:enableHttpsTrafficOnly}" -o json

# Missing blob lifecycle policy = no auto-tiering/expiry (error/empty = opportunity)
az storage account management-policy show --account-name "$STORAGE_NAME" -g "$RG" -o json 2>/dev/null || echo 'NO_LIFECYCLE_POLICY'

# Blob service settings that inflate capacity: versioning, soft-delete (blob + container), last-access tracking
az storage account blob-service-properties show --account-name "$STORAGE_NAME" -g "$RG" \
  --query "{versioning:isVersioningEnabled, blobSoftDelete:deleteRetentionPolicy.enabled, blobSoftDeleteDays:deleteRetentionPolicy.days, containerSoftDelete:containerDeleteRetentionPolicy.enabled, lastAccessTracking:lastAccessTimeTrackingPolicy.enable}" -o json

# Per-tier blob capacity (find cold data stuck in Hot)
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Storage/storageAccounts/$STORAGE_NAME/blobServices/default" \
  --metric BlobCapacity --dimension BlobType,Tier --interval P1D \
  --start-time "$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" -o json
# GNU/Linux: --start-time "$(date -u -d '30 days ago' +%Y-%m-%dT%H:%M:%SZ)"

# Enable last-access-time tracking so lifecycle rules can tier by real access
az storage account blob-service-properties update --enable-last-access-tracking true --account-name "$STORAGE_NAME" -g "$RG"
```

### Managed disks & snapshots

```bash
# State + SKU + size + perf-tier override + bursting; managedBy null = ORPHANED disk
az disk list -g "$RG" \
  --query "[].{name:name, state:diskState, sku:sku.name, sizeGB:diskSizeGB, tier:tier, iops:diskIopsReadWrite, mbps:diskMBpsReadWrite, bursting:burstingEnabled, attachedTo:managedBy}" -o json

# Snapshots — age + incremental flag (full snapshots of large disks are expensive)
az snapshot list -g "$RG" \
  --query "[].{name:name, created:timeCreated, incremental:incremental, sizeGB:diskSizeGB, sourceDisk:creationData.sourceResourceId}" -o json
```

> Premium SSD v2 (`PremiumV2_LRS`) bills provisioned capacity, IOPS, and throughput on three
> independent axes — read `iops`/`mbps` above to detect over-provisioning. A `tier` override
> on a Premium SSD v1 disk means you are paying for a higher performance tier than the size
> implies. `burstingEnabled` adds cost on some SKUs.

### Azure SQL — serverless, pools, retention

```bash
# Serverless auto-pause, elastic-pool membership, backup redundancy in one query
az sql db list -s "$SQL_SERVER" -g "$RG" \
  --query "[].{name:name, tier:sku.tier, family:sku.family, capacity:sku.capacity, slo:currentServiceObjectiveName, computeModel:currentSku.name, autoPause:autoPauseDelay, minCap:minCapacity, pool:elasticPoolId, backupRedundancy:currentBackupStorageRedundancy}" -o json

# Short-term (PITR) and long-term retention policies (over-retention = backup storage cost)
az sql db str-policy show -g "$RG" -s "$SQL_SERVER" -n "$DB_NAME" -o json
az sql db ltr-policy show -g "$RG" -s "$SQL_SERVER" -n "$DB_NAME" -o json
```

> `autoPauseDelay == -1` means serverless auto-pause is **disabled** (billing never pauses).
> `backupRedundancy == Geo` on a dev/test DB is usually downgradable to `Local` or `Zone`.

### PostgreSQL & MySQL Flexible Servers

```bash
# State (Stopped servers still bill storage), HA mode, storage size, autogrow, IOPS, storage tier
az postgres flexible-server list -g "$RG" \
  --query "[].{name:name, sku:sku.name, tier:sku.tier, state:state, ha:highAvailability.mode, storageGB:storage.storageSizeGb, autogrow:storage.autoGrow, iops:storage.iops, tierType:storage.tier}" -o json

az mysql flexible-server list -g "$RG" \
  --query "[].{name:name, sku:sku.name, tier:sku.tier, state:state, ha:highAvailability.mode, storageGB:storage.storageSizeGb, autogrow:storage.autoGrow, iops:storage.iops}" -o json
```

> `highAvailability.mode == ZoneRedundant` roughly doubles compute cost (standby replica) —
> confirm it is required for the environment. A `Stopped` Flexible Server auto-restarts after
> a period and still bills provisioned storage while stopped.

### Cosmos DB

```bash
# Throughput model, regions, multi-write, backup policy/tier, free tier
az cosmosdb show -n "$COSMOS_NAME" -g "$RG" \
  --query "{capabilities:capabilities[].name, multiWrite:enableMultipleWriteLocations, regions:locations[].locationName, backupType:backupPolicy.type, backupTier:backupPolicy.continuousModeProperties.tier, freeTier:enableFreeTier}" -o json

# Container throughput — fixed RU/s vs autoscale max (over-provisioned manual throughput is common waste)
az cosmosdb sql container throughput show -a "$COSMOS_NAME" -g "$RG" -d "$DB_NAME" -n "$CONTAINER_NAME" \
  --query "{provisioned:resource.throughput, autoscaleMax:resource.autoscaleSettings.maxThroughput}" -o json
```

> Multiple `regions` with `multiWrite=true` multiplies RU cost per region. `backupTier ==
> Continuous30Days` costs more than the default 7-day continuous tier. `freeTier=true` waives
> the first 1000 RU/s + 25 GB on one account per subscription — confirm it is being used.

### Redis utilization

```bash
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Cache/redis/$REDIS_NAME" \
  --metric usedmemorypercentage connectedclients cachehits cachemisses evictedkeys \
  --interval PT1H \
  --start-time "$(date -u -v-14d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" -o json
# GNU/Linux: --start-time "$(date -u -d '14 days ago' +%Y-%m-%dT%H:%M:%SZ)"
```

### Backup — Recovery Services & Data Protection vaults

```bash
# Recovery Services vaults + their backup-storage redundancy (GRS default is often over-spec)
az backup vault list -g "$RG" -o json
az backup vault backup-properties show -n "$VAULT_NAME" -g "$RG" \
  --query "{redundancy:storageModelType, crossRegionRestore:crossRegionRestoreFlag, softDelete:softDeleteFeatureState}" -o json

# Protected items — last backup time + health + orphaned/soft-deleted detection
az backup item list -v "$VAULT_NAME" -g "$RG" \
  --query "[].{name:properties.friendlyName, type:properties.workloadType, lastBackup:properties.lastBackupTime, health:properties.healthStatus, source:properties.sourceResourceId}" -o json

# Data Protection vaults (disk / blob / PostgreSQL Flexible backup) + instances
az dataprotection backup-vault list -g "$RG" -o json
az dataprotection backup-instance list --vault-name "$VAULT_NAME" -g "$RG" -o json
```

> `storageModelType == GeoRedundant` on a Recovery Services vault is the default; for non-critical
> workloads `LocallyRedundant` or `ZoneRedundant` is cheaper. Soft-deleted items continue to bill
> for 14 days (or the configured retention) after deletion.

### Azure NetApp Files & Azure Files (provisioned v2)

```bash
# ANF capacity pools — provisioned size vs service level vs utilized throughput = headroom waste
az netappfiles pool list -g "$RG" -a "$ANF_ACCOUNT" \
  --query "[].{name:name, sizeTiB:size, serviceLevel:serviceLevel, coolAccess:coolAccess, utilized:utilizedThroughputMibps}" -o json

# Azure Files shares — provisioned v2 axes (quota / IOPS / throughput over-provisioning)
az storage share-rm list --storage-account "$STORAGE_NAME" -g "$RG" \
  --query "[].{name:name, quotaGiB:quota, provIops:provisionedIops, provMibps:provisionedBandwidthMibps, accessTier:accessTier}" -o json
```

### Live retail/reservation prices for data services

```bash
# Consumption price for a storage tier
curl -s "https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&\$filter=serviceName eq 'Storage' and armRegionName eq '$REGION' and skuName eq 'Hot LRS'" \
  | jq '.Items[] | {meterName, retailPrice, unitOfMeasure, type, reservationTerm}'

# Reserved-capacity pricing for databases (model RI savings on SQL/Cosmos/PostgreSQL)
curl -s "https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&\$filter=serviceFamily eq 'Databases' and armRegionName eq '$REGION' and priceType eq 'Reservation'" \
  | jq '.Items[] | {productName, skuName, retailPrice, reservationTerm}'
```

---

## Observability, Security, Integration & AI/ML

Agent 4. Log Analytics / App Insights / alerts / Sentinel / Key Vault / ACR / Cognitive
Services / Synapse / ADF / AML / messaging / AI Search / SignalR. Deep playbook:
[`ai-ml-integration-cost-analysis.md`](ai-ml-integration-cost-analysis.md).

### Domain inventory (feeds completeness check)

```bash
az graph query -q "Resources | where resourceGroup =~ '$RG' | where type in~ ('microsoft.operationalinsights/workspaces','microsoft.insights/components','microsoft.insights/scheduledqueryrules','microsoft.insights/metricalerts','microsoft.insights/actiongroups','microsoft.keyvault/vaults','microsoft.keyvault/managedhsms','microsoft.containerregistry/registries','microsoft.apimanagement/service','microsoft.servicebus/namespaces','microsoft.eventhub/namespaces','microsoft.eventgrid/topics','microsoft.eventgrid/systemtopics','microsoft.eventgrid/namespaces','microsoft.logic/workflows','microsoft.datafactory/factories','microsoft.synapse/workspaces','microsoft.databricks/workspaces','microsoft.machinelearningservices/workspaces','microsoft.cognitiveservices/accounts','microsoft.search/searchservices','microsoft.signalrservice/signalr','microsoft.web/staticsites') | extend skuName=tostring(sku.name), skuTier=tostring(sku.tier) | project name, type, skuName, skuTier, location, tags | order by type asc" --output json
```

### Log Analytics — top tables, table plans, daily cap

```bash
# Core ingestion-reduction query: top billable tables by GB over 30 days
az monitor log-analytics query --workspace "$WS_GUID" \
  --analytics-query "Usage | where TimeGenerated > ago(30d) | where IsBillable == true | summarize BillableGB = sum(Quantity)/1000 by DataType | sort by BillableGB desc" \
  --output table

# SKU, retention, daily cap + per-table plans (Analytics vs Basic/Auxiliary Logs)
az monitor log-analytics workspace show --resource-group "$RG" --workspace-name "$WORKSPACE_NAME" \
  --query "{sku:sku.name, retentionDays:retentionInDays, dailyCapGb:workspaceCapping.dailyQuotaGb, capState:workspaceCapping.dataIngestionStatus}" --output json
az monitor log-analytics workspace table list --resource-group "$RG" --workspace-name "$WORKSPACE_NAME" \
  --query "[].{table:name, plan:plan, retention:retentionInDays, totalRetention:totalRetentionInDays}" --output table
```

The KQL feeding the above lives inline; the same query is duplicated for direct use in the
Resource Graph / Log Analytics reference:

```kql
Usage
| where TimeGenerated > ago(30d)
| where IsBillable == true
| summarize BillableGB = sum(Quantity) / 1000 by DataType
| sort by BillableGB desc
```

> Switching high-volume, rarely-queried tables to the **Basic** or **Auxiliary Logs** plan cuts
> ingestion cost sharply (with reduced query features). The `plan` column above tells you which
> tables are still on the (expensive) **Analytics** plan.

### Microsoft Sentinel detection

```bash
# Sentinel is billed on top of the workspace when the SecurityInsights solution is present.
az monitor log-analytics solution list -g "$RG" \
  --query "[?contains(name,'SecurityInsights')].{name:name,workspace:workspaceResourceId}" -o json 2>/dev/null
# Confirm via the onboarding state:
az sentinel onboarding-state show --resource-group "$RG" --workspace-name "$WORKSPACE_NAME" -o json 2>/dev/null || echo 'SENTINEL_NOT_ONBOARDED'
```

### Application Insights — ingestion mode & sampling

```bash
# ingestionMode != LogAnalytics = retired classic AI (migrate); sampling < 100 reduces ingest cost
az monitor app-insights component show --app "$AI_NAME" --resource-group "$RG" \
  --query "{ingestionMode:ingestionMode, workspace:workspaceResourceId, sampling:samplingPercentage, retentionDays:retentionInDays}" --output json
```

> Retirement: **classic (non-workspace-based) Application Insights retired in February 2024**.
> An `ingestionMode` other than `LogAnalytics` flags a resource that should already be migrated.

### Azure Monitor alerts (paid rules)

```bash
# Metric alerts — count, enabled state, severity (disabled rules still may incur no cost; high-freq do)
az monitor metrics alert list --resource-group "$RG" \
  --query "[].{name:name, enabled:enabled, scopes:length(scopes), severity:severity}" --output table

# Log (scheduled query) alerts — evaluation frequency drives cost
az monitor scheduled-query list --resource-group "$RG" \
  --query "[].{name:name, enabled:enabled, freq:evaluationFrequency}" --output table
```

### Key Vault & Managed HSM

```bash
# Vault SKU (Standard/Premium) — Premium = HSM-backed keys, per-operation + per-key cost
az keyvault list --resource-group "$RG" --query "[].{name:name, sku:properties.sku.name}" --output table

# Managed HSM — a flat per-hour pool charge; an idle Managed HSM is significant standing cost
az graph query -q "resources | where resourceGroup =~ '$RG' and type =~ 'microsoft.keyvault/managedhsms' | project name, sku=sku.name" --output json
```

### Azure Container Registry — usage, untagged manifests, purge

```bash
# Storage used vs included quota for the SKU tier
az acr show-usage --name "$ACR_NAME" --output table

# Untagged (dangling) manifests in a repo — pure storage waste
az acr manifest list-metadata --registry "$ACR_NAME" --name "$REPO_NAME" \
  --query "[?tags==null].[digest, lastUpdateTime]" --output table

# Dry-run purge of untagged manifests older than 30 days, keeping the 5 most recent
az acr run --registry "$ACR_NAME" \
  --cmd "acr purge --filter '$REPO_NAME:.*' --untagged --ago 30d --keep 5 --dry-run" /dev/null
```

> Remove `--dry-run` only after owner confirmation. ACR Basic/Standard/Premium each include a
> storage quota; `show-usage` over the quota means overage charges per GB.

### Cognitive Services / Azure OpenAI — accounts, deployments, token metrics

```bash
# Accounts (flag kind=OpenAI and PTU/provisioned SKUs)
az cognitiveservices account list --resource-group "$RG" \
  --query "[].{name:name, kind:kind, sku:sku.name}" --output table

# Per-account deployments with model + SKU + provisioned capacity (PTU)
for a in $(az cognitiveservices account list -g "$RG" --query "[].name" -o tsv); do
  echo "== $a =="
  az cognitiveservices account deployment list --name "$a" --resource-group "$RG" \
    --query "[].{deployment:name, model:properties.model.name, sku:sku.name, capacity:sku.capacity}" --output table
done

# Token throughput metrics — zero traffic = idle deployment (especially expensive for PTU/Provisioned)
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CognitiveServices/accounts/$AOAI_NAME" \
  --metric ProcessedPromptTokens GeneratedTokens --interval P1D \
  --start-time "$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --output json
# GNU/Linux: --start-time "$(date -u -d '30 days ago' +%Y-%m-%dT%H:%M:%SZ)"
```

> A `sku.name` of `ProvisionedManaged` / `DataZoneProvisioned` (PTU) is a fixed hourly charge
> regardless of traffic — an idle PTU deployment (zero `ProcessedPromptTokens`) is high-priority
> waste. Standard/`GlobalStandard` deployments are pay-per-token.

### Synapse dedicated SQL pools & Data Factory IR

```bash
# Synapse dedicated SQL pool pause-state (Paused = compute not billed, storage is)
az synapse sql pool list --workspace-name "$WORKSPACE_NAME" --resource-group "$RG" \
  --query "[].{name:name, status:status, sku:sku.name}" --output table

# ADF integration runtimes (Azure-SSIS IR running = idle compute waste if no pipelines)
az datafactory integration-runtime list --factory-name "$ADF_NAME" --resource-group "$RG" --output table
```

### Azure Machine Learning compute

```bash
# Compute instances/clusters: min/max nodes + idle-shutdown (no idle shutdown on an instance = always-billed)
az ml compute list --resource-group "$RG" --workspace-name "$AMLWS_NAME" \
  --query "[].{name:name, type:type, state:provisioning_state, minNodes:scale_settings.min_instances, maxNodes:scale_settings.max_instances, idleShutdown:idle_time_before_scale_down}" --output table
```

### Messaging — Service Bus & Event Hubs

```bash
# Service Bus namespaces: SKU + capacity (Premium messaging units are billed per MU)
az servicebus namespace list --resource-group "$RG" \
  --query "[].{name:name, sku:sku.name, capacity:sku.capacity}" --output table

# Event Hubs namespaces: SKU + throughput units + auto-inflate (auto-inflate can silently raise cost)
az eventhubs namespace list --resource-group "$RG" \
  --query "[].{name:name, sku:sku.name, tu:sku.capacity, autoInflate:isAutoInflateEnabled, maxTu:maximumThroughputUnits}" --output table
```

### AI Search & SignalR units

```bash
# AI Search: billed units = replicas x partitions
az search service list --resource-group "$RG" \
  --query "[].{name:name, sku:sku.name, replicas:replicaCount, partitions:partitionCount}" --output table

# SignalR: SKU + capacity (units)
az graph query -q "resources | where resourceGroup =~ '$RG' and type =~ 'microsoft.signalrservice/signalr' | project name, sku=sku.name, capacity=sku.capacity" --output json
```

---

## FinOps Tooling — Cost Truth, Live Pricing & Governance

Agent 5 (FinOps, Cost Truth & Completeness). Runs LAST. Owns reconciliation, Advisor,
governance, and guardrails. Full framework: [`finops-framework-and-tooling.md`](finops-framework-and-tooling.md).

### Completeness seed — enumerate every type & full inventory

```bash
# Distinct ARM type counts (completeness seed; feeds resource-coverage-matrix.md)
az graph query -q "Resources | where resourceGroup =~ '$RG' | summarize Count=count() by type | order by Count desc" --first 1000 -o table

# Full inventory with SKU/kind/tags/id for the coverage matrix
az graph query -q "Resources | where resourceGroup =~ '$RG' | project name, type, kind, sku=sku.name, tier=sku.tier, location, tags, id | order by type asc" --first 1000 -o json
```

### Cost truth — ActualCost + AmortizedCost (api-version 2025-03-01)

```bash
# Actual billed cost per ResourceId (ground truth; substitute live dates with the date helpers)
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --body '{"type":"ActualCost","timeframe":"Custom","timePeriod":{"from":"'"$(date -u -v-6m +%Y-%m-%d)"'","to":"'"$(date -u +%Y-%m-%d)"'"},"dataset":{"granularity":"Monthly","aggregation":{"totalCost":{"name":"Cost","function":"Sum"}},"grouping":[{"type":"Dimension","name":"ResourceId"}]}}'
# GNU/Linux: from "$(date -u -d '6 months ago' +%Y-%m-%d)"

# Amortized cost per ServiceName (spreads reservation/savings-plan upfront across the term)
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --body '{"type":"AmortizedCost","timeframe":"Custom","timePeriod":{"from":"'"$(date -u -v-6m +%Y-%m-%d)"'","to":"'"$(date -u +%Y-%m-%d)"'"},"dataset":{"granularity":"Monthly","aggregation":{"totalCost":{"name":"Cost","function":"Sum"}},"grouping":[{"type":"Dimension","name":"ServiceName"}]}}'

# Cost grouped by a tag key (cost allocation / showback)
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --body '{"type":"ActualCost","timeframe":"MonthToDate","dataset":{"granularity":"None","aggregation":{"totalCost":{"name":"Cost","function":"Sum"}},"grouping":[{"type":"TagKey","name":"CostCenter"}]}}'
```

> ActualCost vs AmortizedCost: **ActualCost** shows the cash billed in the period (including a
> reservation's upfront purchase as a lump sum); **AmortizedCost** spreads that purchase evenly
> across the commitment term. Reconcile your bottom-up per-resource estimates against the
> AmortizedCost ResourceId total — that is the single source of truth for the report.

### On-demand Cost Details report (EA/MCA, unaggregated rows)

```bash
# Generates a downloadable, row-level cost detail file (poll the returned operation URL for the blob)
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.CostManagement/generateCostDetailsReport?api-version=2025-03-01" \
  --body '{"metric":"AmortizedCost","timePeriod":{"start":"'"$(date -u -v-1m +%Y-%m-01)"'","end":"'"$(date -u +%Y-%m-%d)"'"}}'
```

### Live Retail Prices API — Consumption, Reservation, Savings Plan

```bash
# Consumption rate (incl. embedded savingsPlan rates) for a specific SKU/region
curl -s "https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&\$filter=armRegionName%20eq%20'$REGION'%20and%20armSkuName%20eq%20'Standard_D4s_v5'%20and%20priceType%20eq%20'Consumption'" \
  | jq '.Items[] | {meterName, retailPrice, unitOfMeasure, savingsPlan}'

# Reservation rates for a service (1yr / 3yr terms)
curl -s "https://prices.azure.com/api/retail/prices?\$filter=serviceName%20eq%20'Virtual%20Machines'%20and%20armRegionName%20eq%20'$REGION'%20and%20priceType%20eq%20'Reservation'" \
  | jq '.Items[] | {armSkuName, reservationTerm, retailPrice}'

# Savings Plan rates only (priceType Consumption rows carry a savingsPlan array)
curl -s "https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&\$filter=armRegionName%20eq%20'$REGION'%20and%20armSkuName%20eq%20'Standard_D4s_v5'" \
  | jq '.Items[] | select(.savingsPlan != null) | {armSkuName, savingsPlan}'
```

> The Retail Prices API is unauthenticated and global. It is the price source of truth — never
> quote [`pricing-reference.md`](pricing-reference.md) as authoritative; use it only when the API
> is unreachable, and always label the number approximate.

### Advisor — recommendations & cost score

```bash
# All cost recommendations for the RG
az advisor recommendation list --resource-group "$RG" --category Cost -o json

# Advisor Score for the Cost category (FinOps maturity KPI)
az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Advisor/advisorScore/Cost?api-version=2025-01-01"
```

### Carbon emissions (free; ties cost to CO2)

> Prerequisite: the caller needs the **Carbon Optimization Reader** role
> (`Microsoft.Carbon/carbonEmissionReports/read` + `/action`). The endpoint is **tenant-root**
> (`/providers/Microsoft.Carbon/...`) — the subscription is passed in the body's
> `subscriptionList`, not in the URL. A subscription-prefixed URL returns 404.

```bash
az rest --method post \
  --url "https://management.azure.com/providers/Microsoft.Carbon/carbonEmissionReports?api-version=2025-04-01" \
  --body '{"reportType":"ItemDetailsReport","subscriptionList":["'"$SUB_ID"'"],"carbonScopeList":["Scope1","Scope2","Scope3"],"dateRange":{"start":"'"$(date -u -v-2m +%Y-%m-01)"'","end":"'"$(date -u -v-1m +%Y-%m-01)"'"},"categoryType":"ResourceGroup"}'
# GNU/Linux dates: start "$(date -u -d '2 months ago' +%Y-%m-01)", end "$(date -u -d '1 month ago' +%Y-%m-01)"
```

### Governance — budgets, exports, anomaly alerts

```bash
# Monthly budget with 80% actual + 100% forecast alerts (set notifications via portal/ARM for thresholds)
az consumption budget create \
  --budget-name "$RG-monthly" --amount 1000 --category Cost --time-grain Monthly \
  --start-date "$(date -u +%Y-%m-01)" --end-date "$(date -u -v+1y +%Y-%m-01)" \
  --resource-group "$RG"
# GNU/Linux end-date: --end-date "$(date -u -d '1 year' +%Y-%m-01)"

# Scheduled FOCUS-format cost export to a storage account (Operate-phase data pipeline)
az costmanagement export create \
  --name "$RG-focus-daily" --type FocusCost --scope "/subscriptions/$SUB_ID" \
  --storage-account-id "$SA_ID" --storage-container "exports" --storage-directory "focus/$RG" \
  --timeframe MonthToDate --recurrence Daily \
  --recurrence-period-from "$(date -u +%Y-%m-%dT00:00:00Z)" --recurrence-period-to "$(date -u -v+1y +%Y-%m-%dT00:00:00Z)" \
  --schedule-status Active

# ML-based cost anomaly alert (scheduledActions, kind InsightAlert)
az rest --method put \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.CostManagement/scheduledActions/anomaly-$RG?api-version=2025-03-01" \
  --body '{"kind":"InsightAlert","properties":{"displayName":"Daily anomaly","status":"Enabled","viewId":"/providers/Microsoft.CostManagement/views/ms:DailyAnomalyByResourceGroup","schedule":{"frequency":"Daily","startDate":"'"$(date -u +%Y-%m-%dT00:00:00Z)"'","endDate":"'"$(date -u -v+1y +%Y-%m-%dT00:00:00Z)"'"},"notification":{"subject":"Cost anomaly detected","to":["finops@contoso.com"]}}}'
```

### Generic idle-check fallback & change/governance audit

```bash
# List available metric names for ANY resource (use when a service-specific idle metric is unknown)
az monitor metrics list-definitions --resource "$RESOURCE_ID" --query '[].name.value' -o tsv

# Recent control-plane changes to RG resources (resourcechanges)
az graph query -q "resourcechanges | where resourceGroup =~ '$RG' | extend changeTime=todatetime(properties.changeAttributes.timestamp), changeType=tostring(properties.changeType), target=tostring(properties.targetResourceId) | project changeTime, changeType, target | order by changeTime desc" --first 100 -o table 2>/dev/null

# Untagged resources (cost-allocation gap — feeds governance findings)
az graph query -q "Resources | where resourceGroup =~ '$RG' | where isnull(tags) or array_length(tags) == 0 | summarize Count=count() by type | order by Count desc" --first 1000 -o table
```

---

## Notes

- Replace `$SUB_ID` with the subscription ID from `az account show --query id --output tsv`.
  Both `$SUB` and `$SUB_ID` are used in this file and mean the same value.
- On macOS, `date -v-30d` syntax is used. On Linux, use `date -d "30 days ago"` instead — see
  the **Date Portability** section at the top for the full mapping.
- Commands marked `2>/dev/null` may fail if the resource type is not present; this is expected
  and lets the analysis continue.
- Always use `--output json` for machine-parseable output in analysis pipelines.
- The Cost Management Query API + Retail Prices API are the source of truth for spend and rates.
  Treat any computed price as **approximate** and never quote the offline
  [`pricing-reference.md`](pricing-reference.md) as authoritative.
- Reconciliation is mandatory: bottom-up per-resource estimates must be checked against the
  AmortizedCost ResourceId total (Agent 5). See
  [`resource-coverage-matrix.md`](resource-coverage-matrix.md) and
  [`finops-framework-and-tooling.md`](finops-framework-and-tooling.md).
