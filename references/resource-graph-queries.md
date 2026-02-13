# Azure Resource Graph Queries

KQL queries for detecting orphaned, zombie, and underutilized resources. Execute via:

```bash
az graph query -q "<QUERY>" --output json
```

Requires the `resource-graph` extension:
```bash
az extension add --name resource-graph
```

To scope queries to a specific resource group, add:
```kql
| where resourceGroup =~ 'YOUR_RESOURCE_GROUP'
```

---

## Orphaned Disks (Unattached)

```kql
Resources
| where type =~ 'microsoft.compute/disks'
| where resourceGroup =~ '$RG'
| where properties.diskState == 'Unattached'
| project name, resourceGroup, location, sku.name, properties.diskSizeGB, properties.timeCreated, tags
| order by tostring(properties_diskSizeGB) desc
```

**Cost impact**: Unattached disks are billed at full rate regardless of usage.

---

## Orphaned Network Interfaces

```kql
Resources
| where type =~ 'microsoft.network/networkinterfaces'
| where resourceGroup =~ '$RG'
| where isnull(properties.virtualMachine)
| project name, resourceGroup, location, properties.ipConfigurations[0].properties.privateIPAddress, tags
```

**Cost impact**: NICs themselves are free, but they may hold associated Public IPs that cost money.

---

## Orphaned Public IP Addresses

```kql
Resources
| where type =~ 'microsoft.network/publicipaddresses'
| where resourceGroup =~ '$RG'
| where isnull(properties.ipConfiguration) and isnull(properties.natGateway)
| project name, resourceGroup, location, sku.name, properties.ipAddress, properties.publicIPAllocationMethod, tags
```

**Cost impact**: Static Public IPs are billed even when unassociated (~$3.65/month each).

---

## Orphaned Network Security Groups

```kql
Resources
| where type =~ 'microsoft.network/networksecuritygroups'
| where resourceGroup =~ '$RG'
| where isnull(properties.networkInterfaces) and isnull(properties.subnets)
| project name, resourceGroup, location, tags
```

**Cost impact**: NSGs are free, but orphaned NSGs indicate cleanup debt and governance risk.

---

## Empty App Service Plans (No Apps)

```kql
Resources
| where type =~ 'microsoft.web/serverfarms'
| where resourceGroup =~ '$RG'
| where properties.numberOfSites == 0
| project name, resourceGroup, location, sku.name, sku.tier, sku.size, tags
```

**Cost impact**: Empty App Service Plans are billed at full rate. B1 plan ~$13/month, S1 ~$73/month, P1v3 ~$138/month.

---

## Empty Load Balancers

```kql
Resources
| where type =~ 'microsoft.network/loadbalancers'
| where resourceGroup =~ '$RG'
| where properties.backendAddressPools == '[]' or isnull(properties.backendAddressPools)
| project name, resourceGroup, location, sku.name, tags
```

**Cost impact**: Standard Load Balancers cost ~$18/month even with no backends.

---

## Empty Application Gateways

```kql
Resources
| where type =~ 'microsoft.network/applicationgateways'
| where resourceGroup =~ '$RG'
| where properties.backendAddressPools == '[]' or array_length(properties.backendAddressPools) == 0
| project name, resourceGroup, location, sku.name, sku.tier, sku.capacity, tags
```

**Cost impact**: Application Gateways cost $175-350+/month depending on tier and capacity.

---

## Orphaned NAT Gateways

```kql
Resources
| where type =~ 'microsoft.network/natgateways'
| where resourceGroup =~ '$RG'
| where isnull(properties.subnets) or array_length(properties.subnets) == 0
| project name, resourceGroup, location, sku.name, tags
```

**Cost impact**: NAT Gateways cost ~$32/month + data processing charges.

---

## Orphaned VNet Gateways

```kql
Resources
| where type =~ 'microsoft.network/virtualnetworkgateways'
| where resourceGroup =~ '$RG'
| project name, resourceGroup, location, properties.gatewayType, properties.sku.name, properties.sku.tier, tags
```

**Note**: VNet Gateways are expensive ($27-1000+/month). Always verify if VPN/ExpressRoute connections are still needed.

---

## Orphaned Route Tables (No Subnet Associations)

```kql
Resources
| where type =~ 'microsoft.network/routetables'
| where resourceGroup =~ '$RG'
| where isnull(properties.subnets) or array_length(properties.subnets) == 0
| project name, resourceGroup, location, tags
```

---

## Stopped/Deallocated VMs

```kql
Resources
| where type =~ 'microsoft.compute/virtualmachines'
| where resourceGroup =~ '$RG'
| where properties.extended.instanceView.powerState.code == 'PowerState/deallocated'
| project name, resourceGroup, location, properties.hardwareProfile.vmSize, tags
```

**Note**: Deallocated VMs don't incur compute charges, but their disks and IPs still cost money.

---

## Resources With No Tags

```kql
Resources
| where resourceGroup =~ '$RG'
| where isnull(tags) or tags == '{}'
| project name, type, resourceGroup, location
| order by type asc
```

**Governance impact**: Untagged resources cannot be properly attributed for cost allocation.

---

## Resources by Type Summary

```kql
Resources
| where resourceGroup =~ '$RG'
| summarize Count=count() by Type=type
| order by Count desc
```

---

## Cross-Resource Dependency Map

### App Service to Storage Connections

```kql
Resources
| where type =~ 'microsoft.web/sites'
| where resourceGroup =~ '$RG'
| mv-expand setting = properties.siteConfig.appSettings
| where setting.value contains 'blob.core.windows.net' or setting.value contains 'table.core.windows.net' or setting.value contains 'queue.core.windows.net'
| project appName=name, settingName=tostring(setting.name), endpoint=tostring(setting.value)
```

### App Service to Redis Connections

```kql
Resources
| where type =~ 'microsoft.web/sites'
| where resourceGroup =~ '$RG'
| mv-expand setting = properties.siteConfig.appSettings
| where setting.value contains '.redis.cache.windows.net'
| project appName=name, settingName=tostring(setting.name), redisEndpoint=tostring(setting.value)
```

### App Service to SQL Connections

```kql
Resources
| where type =~ 'microsoft.web/sites'
| where resourceGroup =~ '$RG'
| mv-expand cs = properties.siteConfig.connectionStrings
| where cs.value contains '.database.windows.net'
| project appName=name, connectionName=tostring(cs.name), connectionType=tostring(cs.type)
```

---

## Expiring Certificates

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

## Underprovisioned Resources (Large SKUs)

```kql
Resources
| where resourceGroup =~ '$RG'
| where type in~ ('microsoft.web/serverfarms', 'microsoft.cache/redis', 'microsoft.sql/servers/databases', 'microsoft.dbforpostgresql/flexibleservers')
| project name, type, sku=sku.name, tier=sku.tier, resourceGroup, location
| order by type asc
```

---

## All Resources with SKU Details

```kql
Resources
| where resourceGroup =~ '$RG'
| where isnotnull(sku)
| project name, type, skuName=sku.name, skuTier=sku.tier, skuSize=sku.size, skuCapacity=sku.capacity, location
| order by type asc
```

---

## Notes

- Resource Graph queries execute across all subscriptions by default; scope with `--subscriptions` flag if needed
- Some properties (like `siteConfig.appSettings`) may require resource-specific API calls for full details
- Resource Graph data can be up to 10 minutes behind actual state
- Maximum query result size is 1000 rows; use `| top 1000` or pagination for large resource groups
