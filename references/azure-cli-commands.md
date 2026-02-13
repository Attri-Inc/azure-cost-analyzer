# Azure CLI Commands Reference

Organized by resource type. All commands assume the resource group is passed as a variable.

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

# Get plan metrics (CPU, memory, HTTP queue length)
az monitor metrics list --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Web/serverfarms/$PLAN_NAME" \
  --metric "CpuPercentage,MemoryPercentage" \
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
  --metric "Requests,AverageResponseTime,Http5xx" \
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
  --metric "UsedCapacity" \
  --interval P1D \
  --start-time "$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ)" \
  --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --output json

# Get blob service metrics (transactions by API)
az monitor metrics list --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Storage/storageAccounts/$STORAGE_NAME/blobServices/default" \
  --metric "Transactions" \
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
  --metric "usedmemory,serverLoad,connectedclients,cachehits,cachemisses,totalcommandsprocessed,evictedkeys" \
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
  --metric "dtu_consumption_percent,cpu_percent,storage_percent,connection_successful" \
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

---

## Compute

```bash
# List VMs
az vm list --resource-group "$RG" --output json --show-details

# Get VM details (size, OS, disks)
az vm show --name "$VM_NAME" --resource-group "$RG" --output json

# Get VM metrics (CPU, memory, disk IOPS)
az monitor metrics list --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Compute/virtualMachines/$VM_NAME" \
  --metric "Percentage CPU,Available Memory Bytes,Disk Read Bytes,Disk Write Bytes" \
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

```bash
# Get cost for resource group (last 30 days)
az cost management query --type ActualCost --timeframe MonthToDate \
  --scope "/subscriptions/$SUB_ID/resourceGroups/$RG" \
  --output json 2>/dev/null

# Alternative: Use REST API via az rest for cost data
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2023-11-01" \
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
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2023-11-01" \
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

See `resource-graph-queries.md` for comprehensive KQL queries.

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

## Notes

- Replace `$SUB_ID` with the subscription ID from `az account show --query id --output tsv`
- On macOS, `date -v-30d` syntax is used. On Linux, use `date -d "30 days ago"` instead
- Commands marked `2>/dev/null` may fail if the resource type is not present; this is expected
- Always use `--output json` for machine-parseable output in analysis pipelines
