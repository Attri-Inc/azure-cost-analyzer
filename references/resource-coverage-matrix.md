# Resource Coverage Matrix

The **never-miss-anything backbone** of the skill. Every billable Azure ARM resource type maps to exactly **one owning analysis agent**, plus what to analyze and the optimization levers. The completeness engine (see `SKILL.md` Phase 5 and the *Completeness Mechanism* below) diffs the resource types actually discovered in the target resource group against this matrix; anything not matched is routed to the **generic fallback** so it still appears in the report with its real cost.

## How the matrix is used

1. **Enumerate** (Phase 2): list the distinct ARM types in the RG (`summarize count() by type`), lowercased, into `~/azure-cost-analysis/$RG-discovered-types.txt`.
2. **Analyze** (Phase 3): each domain agent analyzes every discovered type whose matrix key falls in its lane.
3. **Reconcile** (Phase 5): `comm -23 <(sort discovered-types.txt) <(sort references/matrix-keys.txt)` yields any **unmatched** types; each is sent to the generic-fallback path. The run is **COMPLETE** only when the residual gap set is empty.

- Keys are matched **case-insensitively** (lowercased ARM type, e.g. `microsoft.compute/virtualmachines`).
- The flat key list lives in [`matrix-keys.txt`](./matrix-keys.txt) — keep it in sync with this file.
- Column legend: **ARM type** (provider/type) · **Resource** (display name) · **What to analyze** (cost-driving properties + metrics) · **Optimization levers** (actions; detection commands/KQL live in the linked reference files).

## Agent ownership at a glance

| Agent | Lane | Output file |
|---|---|---|
| **1. Compute, Containers & Commitment Discounts** | All compute/container hosting + the rate layer (RI, Savings Plans, AHB, Spot, ephemeral disks); owns subscription-scoped reservation/savings-plan pulls; ACR | `$RG-compute-analysis.md` |
| **2. Data, Storage & Backup** | Storage, disks perf-tier, databases, cache, backup/recovery, NetApp, ADX | `$RG-data-analysis.md` |
| **3. Networking & Data Transfer** | Every `Microsoft.Network/*` and `Microsoft.Cdn/*` + egress/peering | `$RG-networking-analysis.md` |
| **4. Observability, Security, Integration & AI/ML** | Monitor/logs, Key Vault/HSM, integration platforms, data-engineering, all AI/ML | `$RG-observability-ai-integration-analysis.md` |
| **5. FinOps, Cost Truth & Completeness** | Reconciliation engine, Cost Management ground truth, Advisor, governance, guardrails, generic fallback | `$RG-finops-completeness-analysis.md` |

> Detailed detection commands and KQL: [`azure-cli-commands.md`](./azure-cli-commands.md), [`resource-graph-queries.md`](./resource-graph-queries.md), [`commitment-discounts.md`](./commitment-discounts.md), [`networking-cost-analysis.md`](./networking-cost-analysis.md), [`ai-ml-integration-cost-analysis.md`](./ai-ml-integration-cost-analysis.md), [`finops-framework-and-tooling.md`](./finops-framework-and-tooling.md).

---

## Agent 1 — Compute, Containers & Commitment Discounts

| ARM type | Resource | What to analyze | Optimization levers |
|---|---|---|---|
| `Microsoft.Compute/virtualMachines` | Virtual Machines | vmSize/family, powerState (running vs deallocated still bills disks), OS, licenseType (AHB), attached disks, ephemeral-OS-disk eligibility, CPU/mem/network metrics vs Advisor thresholds | Advisor shutdown (P95 maxCPU<3% & avgCPU3d<=2% & net<2%) / resize (P95 CPU<=40%) / B-series burstable; AHB; Spot; 1yr/3yr RVI or Compute Savings Plan; ephemeral OS disk; auto-shutdown |
| `Microsoft.Compute/virtualMachines/extensions` | VM Extension | child of a VM (agents/scripts e.g. enableVMAccess, monitoring); **free** ($0) | Usually $0; remove obsolete/failed extensions (hygiene) |
| `Microsoft.Compute/sshPublicKeys` | SSH Public Key | stored SSH key resource; **free** ($0) | Usually $0; delete orphaned keys for VMs that no longer exist |
| `Microsoft.ContainerRegistry/registries/webhooks` | ACR Webhook | child of a container registry; **free** ($0) | Usually $0; remove webhooks pointing at deleted apps |
| `Microsoft.Insights/autoscaleSettings` | Autoscale Setting | autoscale rules for VMSS/App Service/Container Apps; **free** ($0) — affects cost of the scaled target | Usually $0; tune min/max to avoid over-scaling the target resource |
| `Microsoft.Web/sites/slots` | App Service Deployment Slot | child of a web app; runs on the **same App Service Plan** (no extra plan fee on Standard+; Basic does not support slots) | No direct charge; delete stale slots; consolidate; ensure not on an oversized plan just for slots |
| `Microsoft.Compute/virtualMachineScaleSets` | VM Scale Sets | sku.capacity, orchestration mode, priority/eviction, billingProfile.maxPrice, autoscale, ephemeral diffDiskSettings, overprovisioning | Autoscale scale-in; Spot priority mix + eviction policy; ephemeral OS disks; RI/SP + AHB on baseline; right-size base SKU; lower off-hours min |
| `Microsoft.Compute/disks` | Managed Disks | diskState (Unattached=orphan), sku.name, sizeGB, perf-tier override, burstingEnabled, PSSDv1-vs-v2, LRS-vs-ZRS | Delete/snapshot unattached; PSSDv1->v2 (~15-30%); downgrade over-tier (P->E->S); disable unneeded bursting; LRS for non-HA; ephemeral OS disk for stateless |
| `Microsoft.Compute/snapshots` | Disk Snapshots | timeCreated/age, incremental flag, used size, source disk existence | Delete stale (>90/180d); convert full->incremental; archive long-term; remove snapshots of deleted disks |
| `Microsoft.Compute/availabilitySets` | Availability Sets | properties.virtualMachines empty = orphan/cleanup debt | Delete empty (non-ASR) availability sets |
| `Microsoft.ContainerService/managedClusters` | Azure Kubernetes Service | sku.tier (Free/Standard/Premium), supportPlan (LTS surcharge), node-pool mode/vmSize/Spot/autoscale/min-max/osDiskType, Container Insights vs managed Prometheus | Free tier for dev (<10 nodes); drop Premium if no LTS; Spot user pools; cluster autoscaler/NAP; ephemeral node OS disks; Arm64; start/stop dev; RI/SP/AHB on node VMs; Insights->Prometheus; AKS Cost Analysis add-on |
| `Microsoft.App/containerApps + managedEnvironments` | Azure Container Apps | scale.minReplicas/maxReplicas/rules, container cpu/memory, environment plan type (Consumption vs Dedicated), private-endpoint-triggered mgmt fee; bill at idle vCPU rate ($3e-6/s) when measured CPU <0.01 vCPU vs active ($2.4e-5/s) | minReplicas=0 scale-to-zero (esp. dev/idle apps); right-size cpu/mem; prefer Consumption; consolidate into one environment; avoid unneeded private endpoints |
| `Microsoft.App/managedEnvironments/managedCertificates` | Container Apps Managed Certificate | child of the managed environment; Azure-managed TLS cert is **free** ($0) | Usually $0; flag orphaned certs left by deleted container apps |
| `Microsoft.App/jobs` | Container Apps Job | trigger type (Schedule/Event/Manual), cpu/memory, replica/parallelism; **consumption — billed per execution** (vCPU-s + GiB-s while running, idle when not), no base fee | Right-size cpu/mem; reduce schedule frequency; ensure not stuck/looping; delete obsolete jobs |
| `Microsoft.ContainerInstance/containerGroups` | Container Instances (ACI) | cpu/memoryInGB/GPU, restartPolicy, instanceView state, long-running Always/OnFailure groups | ACI only for short-lived; migrate long-running to Container Apps/AKS; right-size; stop/delete idle; Spot where supported |
| `Microsoft.Web/serverfarms` | App Service Plans | sku/tier, numberOfSites (empty=billed), numberOfWorkers, app density, slots, autoscale, Windows-vs-Linux | Delete empty plans; consolidate app density; right-size tier; move to Premium v3 for RI/SP eligibility (~55%); prefer Linux; reduce slots/autoscale max |
| `Microsoft.Web/sites (functionapp)` | Azure Functions | kind, hosting plan (Consumption/Flex/Premium/Dedicated), alwaysReady/always-allocated instances, alwaysOn | Move sporadic Premium/Dedicated -> Flex Consumption (scale-to-zero); minimize always-ready instances; consolidate; keep Premium only for VNet/no-cold-start |
| `Microsoft.Web/staticSites` | Static Web Apps | sku Free vs Standard, custom-domain/env count, enterprise CDN, traffic | Move non-prod/low-traffic to Free; disable enterprise CDN if unused; consolidate staging environments |
| `Microsoft.Batch/batchAccounts` | Azure Batch | pool vmSize, targetDedicatedNodes, targetLowPriorityNodes>0 (RETIRED 30 Sep 2025), enableAutoScale, idle pools | CRITICAL migrate low-priority->Spot; autoscale pools to zero; right-size SKU; ephemeral OS disks; RI/AHB on dedicated nodes |
| `Microsoft.ServiceFabric/clusters` | Service Fabric | backing VMSS sku/capacity/priority, durability/reliability tier | Right-size node-type SKU/count; lower reliability for non-prod; Spot for stateless node types; RI/SP/AHB on node VMs; consolidate node types |
| `Microsoft.Capacity/reservationOrders + Microsoft.BillingBenefits/savingsPlans` | Reservations & Savings Plans | reservationRecommendations (buy signals), benefitRecommendations, reservationSummaries utilization (<90% waste), expiring/auto-renew, scope (Shared vs Single) | Buy RI for steady single-SKU baseline; Compute Savings Plan for variable spend; fix waste via Shared scope + instance-size-flexibility/exchange; set utilization alerts |
| `Microsoft.ContainerRegistry/registries` | Azure Container Registry | sku tier + included GiB vs StorageUsed (show-usage), untagged/old manifests, geo-replica count vs real multi-region pulls | acr purge --untagged (ACR Tasks); enable retention policy (Premium); right-size SKU; remove unjustified geo-replicas; Premium->Standard/Basic where features unneeded |

## Agent 2 — Data, Storage & Backup

| ARM type | Resource | What to analyze | Optimization levers |
|---|---|---|---|
| `Microsoft.Storage/storageAccounts` | Storage Account | sku redundancy (GRS/GZRS/RA-GRS), accessTier, kind, lifecycle policy presence, versioning/soft-delete/snapshot bloat, last-access tracking, SFTP/NFS flags, per-tier capacity metrics | Downgrade redundancy on non-prod (GRS->LRS, free); apply lifecycle Hot->Cool->Cold->Archive (~90%); enable last-access tracking; reserved capacity (~34%); disable idle SFTP; prune versions; delete empty accounts |
| `Microsoft.Storage/storageAccounts/fileServices` | Azure Files (provisioned v2) | provisionedStorageGib/provisionedIops/provisionedBandwidthMibps vs actual usage, snapshots, soft-delete, legacy PAYG shares | Right-size each provisioned axis (decrease 24h after increase); HDD for cold shares; prune snapshots; migrate to provisioned v2 |
| `Microsoft.Sql/servers/databases + elasticPools` | Azure SQL Database | sku tier/family/capacity, serverless/autoPauseDelay/minCapacity, elasticPoolId, backupStorageRedundancy, str/ltr retention, dtu/cpu/connection metrics | Idle provisioned -> serverless + 15min auto-pause; pool small DBs; reserved capacity (~35/55%) + AHB (up to ~80%); BC->GP where SLA allows; LRS backup for non-prod; trim LTR |
| `Microsoft.Sql/managedInstances` | SQL Managed Instance | sku.tier, vCores, storageSizeInGB, licenseType, backupStorageRedundancy, CPU/IO metrics, instance pools | Reserved capacity + AHB (up to ~80%); right-size vCores/storage; BC->GP; Next-gen GP; LRS backup non-prod; MI pools |
| `Microsoft.DBforPostgreSQL/flexibleServers` | PostgreSQL Flexible Server | sku/tier, highAvailability.mode (ZoneRedundant doubles cost), storage size/autoGrow/tier/iops, state (Stopped?), cpu/mem/connection metrics | Stop non-prod when idle (storage-only billing); Burstable for dev/test; reserved capacity (~47/64%); disable HA non-prod (halves cost); right-size; PSSDv2 storage; cap autogrow |
| `Microsoft.DBforMySQL/flexibleServers` | MySQL Flexible Server | sku, highAvailability, storage, state, cpu/mem/connection metrics | Stop/start non-prod; Burstable for low load; reserved capacity (~47/64%); disable HA non-prod; right-size compute + provisioned IOPS |
| `Microsoft.DocumentDB/databaseAccounts` | Azure Cosmos DB | capabilities (Serverless), enableMultipleWriteLocations, locations, backupPolicy type/tier (30d vs 7d), enableFreeTier, per-container provisioned RU/s vs Normalized RU Consumption | Low/spiky -> serverless or autoscale; enable free tier (400 RU/s+5GB); drop unused regions/multi-write; continuous 30d->7d (free); reduce fixed RU/s; reserved capacity for steady RU/s |
| `Microsoft.Cache/Redis + redisEnterprise` | Azure Cache for Redis | sku/family/capacity/shardCount, usedmemorypercentage, hit ratio, connectedclients, evictedkeys over 7-14d | Downsize oversized (<40% mem); Basic for dev/test; reserved capacity on Premium/Enterprise; delete idle; avoid Enterprise unless modules needed (no scale-down) |
| `Microsoft.RecoveryServices/vaults` | Recovery Services Vault | storageModelType redundancy (GRS default), crossRegionRestore, instant-restore snapshot retention, protected/soft-deleted/orphaned items, retention durations | LRS for non-prod; reduce instant-restore retention; trim retention by archetype; purge stale/soft-deleted/orphaned items; backup-storage reserved capacity; archive old points |
| `Microsoft.DataProtection/backupVaults` | Backup Vault (vaulted) | redundancy (LRS/ZRS/GRS), backup instances, retention, operational snapshot RG storage | LRS non-prod; right-size retention; reserved capacity; prefer operational tier where RPO allows; clean orphaned instances |
| `Microsoft.NetApp/netAppAccounts/capacityPools` | Azure NetApp Files | provisioned pool size vs volume usage (headroom waste), serviceLevel (Std/Premium/Ultra), coolAccess, throughput utilization | Shrink over-provisioned pools; right-size service level; enable cool access (~60% lower on >50% inactive); ANF reservations (100 TiB/1 PiB) |
| `Microsoft.Kusto/clusters` | Azure Data Explorer | sku/capacity, Optimized Autoscale, hot-cache period, idle clusters | Enable Optimized Autoscale; right-size SKU; reduce hot-cache; reservations for steady; stop dev clusters (Advisor ADX recs) |

## Agent 3 — Networking & Data Transfer

| ARM type | Resource | What to analyze | Optimization levers |
|---|---|---|---|
| `Microsoft.Network/publicIPAddresses` | Public IP Address | sku (Basic RETIRED 30 Sep 2025), allocation, ipConfiguration/natGateway/publicIPPrefix association (orphan) | Delete orphaned Standard IPs; migrate Basic->Standard; consolidate behind NAT GW; dynamic where possible |
| `Microsoft.Network/publicIPPrefixes` | Public IP Prefix | prefixLength, IPs used vs allocated (per-IP hourly charge) | Right-size/delete over-allocated prefixes; release unused IPs |
| `Microsoft.Network/loadBalancers` | Load Balancer | sku (Basic RETIRED 30 Sep 2025), empty backendAddressPools, rule count, data processed metrics | Delete empty Standard LBs (~$18/mo); migrate Basic->Standard; consolidate rules |
| `Microsoft.Network/applicationGateways` | Application Gateway (+WAF) | sku.tier (v1 RETIRED 28 Apr 2026), autoscale minCapacity (reserves 10 CU/instance), empty backends, EstimatedBilledCapacityUnits/Throughput metrics | Migrate v1->v2; autoscale min=0; right-size max; consolidate; DDoS Network plan drops WAF_v2 to Standard rate |
| `Microsoft.Network/azureFirewalls + firewallPolicies` | Azure Firewall | sku.tier (Premium ~$1822/mo), Throughput/SNATPortUtilization metrics (idle), Premium w/o TLS/IDPS, multiple firewalls | Consolidate to hub firewall + shared policy; Premium->Standard if IDPS/TLS unused; deallocate dev firewalls off-hours |
| `Microsoft.Network/virtualNetworkGateways` | VPN / ExpressRoute Gateway | gatewayType, sku (non-AZ no-create 1 Nov 2025/retire Sep 2026), TunnelAverageBandwidth/P2SConnectionCount/ER bits metrics (idle) | Delete idle gateways; downsize oversized VpnGw; migrate non-AZ->AZ (cheaper); delete ER circuit AND its gateway |
| `Microsoft.Network/expressRouteCircuits` | ExpressRoute Circuit | sku.tier/family, bandwidth, Metered vs Unlimited, Premium add-on, BitsIn/Out metrics | Metered for low util / Unlimited for high; drop Premium add-on if unused; downsize speed; delete unused circuits + gateways |
| `Microsoft.Network/natGateways` | NAT Gateway | subnet attachment (unattached=orphan), ByteCount/SNATConnectionCount | Delete unattached (~$32/mo); consolidate per-subnet; plan adds before default-outbound retirement (31 Mar 2026) |
| `Microsoft.Network/privateEndpoints` | Private Endpoint | privateLinkServiceConnections status (Disconnected/dangling), target existence, data processing | Remove PEs for decommissioned resources; consolidate multi-subresource; weigh vs free service endpoints |
| `Microsoft.Network/privateDnsZones + dnsZones` | Private/Public DNS Zones | numberOfVirtualNetworkLinks==0 (orphan), recordset count, dangling public zones | Delete orphaned zones left by deleted PEs; consolidate duplicates; remove dangling public zones (takeover risk) |
| `Microsoft.Network/privateDnsZones/virtualNetworkLinks` | Private DNS Zone VNet Link | child of a private DNS zone; VNet links are **free** ($0); registrationEnabled, linked VNet present | Usually $0; flag links to deleted/empty VNets and orphaned links left by removed PEs |
| `Microsoft.Network/networkWatchers` | Network Watcher | regional diagnostics service, **auto-created per region** in `NetworkWatcherRG`; the watcher itself is **free** ($0) — cost only from features: NSG/VNet flow logs (storage + processing), connection monitor (per-test), packet capture (GB) | Usually $0; audit flow-log retention/storage and connection-monitor tests if enabled; the watchers themselves are safe to keep |
| `Microsoft.Network/bastionHosts` | Azure Bastion | sku (Developer free/Basic/Standard/Premium), scaleUnits, sessions metric (idle), multiple Bastions across peered VNets | Developer SKU for dev/test; downgrade Premium/Standard->Basic if features unused; one hub Bastion over spokes; right-size scale units |
| `Microsoft.Network/ddosProtectionPlans` | DDoS Protection Plan | protected public-IP count, Network (~$2944/mo) vs IP Protection break-even (~15 IPs), multiple plans in tenant | IP Protection if <15 IPs; share one tenant-wide Network plan; remove if no protected resources |
| `Microsoft.Network/trafficManagerProfiles` | Traffic Manager | profileStatus, endpoint count, fast health-check add-on, dead endpoints | Delete unused/disabled profiles (still bill health checks); disable fast checks; remove dead endpoints |
| `Microsoft.Cdn/profiles + Microsoft.Network/frontDoors` | Front Door / CDN | sku (Standard/Premium base fee per profile; classic detection), classic Front Door (retire 31 Mar 2027) / classic CDN (retire 30 Sep 2027), profile count | Migrate classic->Std/Premium; consolidate many profiles into few Premium (~27% saving); Standard unless managed WAF/Private Link needed (**Private Link origins REQUIRE Premium**); remove dev/test |
| `Microsoft.Cdn/profiles/afdendpoints` | Front Door Endpoint | child of an AFD profile; **free** ($0) — billing is on the parent profile (base fee + routing rules + data transfer) | Usually $0; delete unused endpoints; cost lever is the parent profile SKU/usage |
| `Microsoft.Network/networkInterfaces` | Network Interface | no virtualMachine attachment (orphan), held public IP | Delete unattached NICs after releasing held public IP |
| `Microsoft.Network/networkSecurityGroups` | Network Security Group | no NIC/subnet association (orphan), flow-log destination cost | Delete unassociated NSGs; review flow-log retention/destination cost |
| `Microsoft.Network/routeTables` | Route Table (UDR) | no subnet associations (orphan) | Delete orphaned route tables |
| `Microsoft.Network/virtualNetworks (peerings)` | VNet Peering | global (cross-region) peerings (higher rate), peering data volume both ends | Co-locate chatty workloads same VNet/region; justify global peering; review high cross-region volume |

## Agent 4 — Observability, Security, Integration & AI/ML

| ARM type | Resource | What to analyze | Optimization levers |
|---|---|---|---|
| `Microsoft.OperationalInsights/workspaces` | Log Analytics Workspace | sku, retention, dailyQuota, top tables by billed GB (Usage KQL), table plans (Analytics/Basic/Auxiliary), per-table retention, dedicated cluster, Sentinel co-location | Commitment tier >100GB/day (~30%); noisy tables->Basic/Auxiliary; low interactive + long-term retention; DCR transforms; separate Sentinel from operational data; daily cap guardrail |
| `Microsoft.Insights/components` | Application Insights | ingestionMode (workspace-based vs retired classic), samplingPercentage, dominant telemetry tables, daily cap | Ensure workspace-based; enable/raise sampling (primary lever); disable unneeded Ajax/custom-metric dimensions; per-table retention |
| `Microsoft.Insights/scheduledQueryRules + metricAlerts + activityLogAlerts + actionGroups` | Azure Monitor Alerts | metric ($0.10/series, 10 free) vs log ($0.50+$0.05/dim) rule counts, dimensions, frequency, disabled/duplicate/never-fired, free-alert substitutes | Delete disabled/duplicate; reduce log-alert frequency; narrow scope; replace with free Activity/Service/Resource-Health alerts; consolidate action groups |
| `Microsoft.AlertsManagement/smartDetectorAlertRules` | Smart Detector Alert Rule (Failure Anomalies) | auto-created by Application Insights for failure-anomaly/smart detection; **free** ($0) | Usually $0 — leave enabled; flag orphaned rules left by deleted App Insights components |
| `Microsoft.ManagedIdentity/userAssignedIdentities` | User-Assigned Managed Identity | identity principal attached to compute; **free** ($0) | Usually $0; flag orphaned identities not assigned to any resource (hygiene) |
| `Microsoft.Portal/dashboards` | Azure Portal Dashboard | shared portal dashboard JSON; **free** ($0) | Usually $0; delete stale/unused dashboards (hygiene only) |
| `Microsoft.Web/certificates` | App Service Certificate | App Service-managed/uploaded TLS cert (**free**) vs purchased App Service Certificate (billed, e.g. ~$70-300/yr) | Free if managed/uploaded; if purchased, confirm still needed; flag orphaned certs not bound to any app |
| `Microsoft.OperationsManagement/solutions (SecurityInsights)` | Microsoft Sentinel | Sentinel enabled on workspace (surcharge on ALL data), pricing model (PAYG/simplified/commitment), free vs paid connectors, operational-data co-location | Move operational tables out; Sentinel commitment tier; secondary tables to Lake/Auxiliary; use free data sources; plan Defender-portal migration (31 Mar 2027) |
| `Microsoft.KeyVault/vaults + managedHSMs` | Key Vault & Managed HSM | sku Standard vs Premium, HSM key count/usage (billed if used in 30d), cert renewal churn, idle Managed HSM cluster (~$3500/mo) | Downgrade Premium->Standard if no HSM keys; delete unused HSM keys; consolidate vaults; decommission idle Managed HSM |
| `Microsoft.ApiManagement/service` | API Management | sku.name (Developer-in-prod no SLA; Premium ~$2800), sku.capacity units, API/operation count (empty), region/gateway count | Delete empty instances; non-prod off Developer->Consumption; Premium->Standard v2 unless VNet/multi-region; reduce units |
| `Microsoft.ServiceBus/namespaces` | Service Bus | sku (Premium ~$670/MU), capacity (MU), IncomingMessages/connections (idle Premium/empty) | Downgrade idle Premium->Standard; reduce MUs; consolidate near-empty; compare Standard per-op vs Premium MU at high volume |
| `Microsoft.EventHub/namespaces` | Event Hubs | sku, capacity (TU), isAutoInflateEnabled, IncomingBytes/ThrottledRequests, Capture enabled | Enable Auto-Inflate (free) vs static high TU; lower baseline TUs; disable unused Capture; consolidate idle namespaces |
| `Microsoft.EventGrid/topics + systemTopics + namespaces` | Event Grid | tier (Basic vs namespace), provisioned throughput units vs traffic, PublishedEvents/DeliveryAttempts, retries/dead-letter | Basic unless MQTT/pull needed; right-size namespace TUs; reduce retries; batch events to fewer 64KB units |
| `Microsoft.Logic/workflows + Microsoft.Web/sites (kind=workflowapp)` | Logic Apps | Consumption (per-action) vs Standard (always-on WS plan 24/7), run history volume, WS plan size/utilization, connector types | Low-volume Standard->Consumption (break-even ~1.5-2M actions/mo); consolidate Standard onto one WS plan; built-in over enterprise connectors; reduce polling |
| `Microsoft.DataFactory/factories` | Azure Data Factory | Azure-SSIS IR run-state (Started vs Stopped) + node size/count, data-flow cluster size/TTL, pipeline/trigger run volume, chatty monitoring/read-write ops | Stop/schedule SSIS IR when idle; right-size data-flow (TTL/size); reserved capacity for steady SSIS; reduce monitoring ops; self-hosted IR where on-prem compute exists |
| `Microsoft.Synapse/workspaces (sqlPools/bigDataPools)` | Azure Synapse Analytics | dedicated SQL pool status (Online=billing; DW100c ~$1100/mo) and DWU, Spark pool autoPause/autoscale, serverless usage | Pause dedicated pools off-hours (or serverless if intermittent); Spark auto-pause + autoscale; reserved capacity (~65%); right-size DWU |
| `Microsoft.Databricks/workspaces` | Azure Databricks | (ARM sees workspace only; cluster config via Databricks API) auto-termination, Jobs vs all-purpose ($0.30 vs $0.55 DBU), Photon, spot usage, DBU+VM total | Aggressive auto-termination (15-30min); Jobs compute for scheduled work; Photon; spot for fault-tolerant; DBCU pre-purchase (~37%) |
| `Microsoft.MachineLearningServices/workspaces (computes/onlineEndpoints)` | Azure Machine Learning | compute instances running-while-idle (+$0.33/day LB each), AmlCompute min_nodes>0 (never scale to zero), failed online deployments still billing VMs | min_nodes=0 + idle scale-down; compute-instance idle shutdown + schedule; low-priority/spot for batch; delete failed deployments; Reserved VM Instances; job timeouts |
| `Microsoft.CognitiveServices/accounts (+ /deployments)` | Azure OpenAI / Cognitive Services / AI Services | kind/sku, deployment sku-name Standard vs ProvisionedManaged (hourly PTU ~$260/PTU/mo), capacity=PTU, ProcessedPromptTokens (zero-traffic), Speech/Vision/Translator commitment tiers | Delete idle/stale PTU deployments; low/spiky->GlobalStandard PAYG; PTU reservation (1yr ~70%); right-size/drop over-committed commitment tiers; remove obsolete model versions |
| `Microsoft.CognitiveServices/accounts/projects` | Azure AI Foundry Project | child of an AI Services account; ProcessedPromptTokens per project; no separate base fee (billing rolls up to the parent account's model deployments) | Usually $0 direct; flag idle/orphaned projects (0 traffic) for cleanup; cost lives on the parent account's deployments |
| `Microsoft.Search/searchServices` | Azure AI Search | sku, replicaCount x partitionCount = search units (hourly), QPS/latency metrics, index storage vs tier, Free-tier leftovers, idle services | Reduce replicas/partitions to need; consolidate small indexes; downgrade over-tier; delete idle dev/test; cap semantic ranker |
| `Microsoft.SignalRService/signalR + webPubSub` | Azure SignalR / Web PubSub | sku.name + capacity (units), ConnectionCount/MessageCount metrics, Premium-where-Standard-suffices | Reduce units to peak concurrent connections; Premium->Standard unless AZ/auto-scale/rate-limit needed; Free for dev/test; consolidate |
| `Microsoft.Communication/communicationservices` | Azure Communication Services | **consumption-only, NO base fee** — cost = usage (SMS, PSTN call minutes, chat, email). Pull usage via Cost Management ServiceName='Azure Communication Services'; idle if zero sends/minutes | Remove if unused (idle = $0 but clutter); right-size SMS/PSTN volume; prefer email over SMS where possible; data-location/redundancy review |
| `Microsoft.Communication/emailservices` | ACS Email Service | consumption-only, no base fee — cost = $/email + data volume; check EmailMessagesSent | Delete if zero sends; batch/optimize email volume; verify no orphaned email service |
| `Microsoft.Communication/emailservices/domains` | ACS Email Domain | child of email service; Azure-managed subdomain and custom-domain verification are **free** ($0) | Usually $0; flag orphaned domains left by deleted email services |

## Agent 5 — FinOps, Cost Truth & Completeness

| ARM type | Resource | What to analyze | Optimization levers |
|---|---|---|---|
| `<all-arm-types-reconciliation-target>` | ALL ARM types (completeness target) | Enumerate every distinct type in the RG via ARG; diff against this matrix's keys; route unmatched types to generic fallback | Generic fallback: pull EffectiveCost (Cost Management by ResourceId) + live price (Retail Prices API by ServiceName/region) + generic idle check (az monitor metrics list-definitions) + tag/lock check; emit a 'generic analysis' row so nothing is silently dropped |
| `Microsoft.Advisor/recommendations + advisorScore` | Azure Advisor | Full cost-recommendation catalog per resource + Advisor Score (Cost) maturity KPI | Ingest every cost rec (idle/resize, autoscale, commitment-tier, reservation, Basic-logs, Front Door consolidation, OpenAI PTU); track Advisor Score over time |
| `Microsoft.Resources/subscriptions/resourceGroups + Microsoft.Authorization/locks` | Governance (tags, locks, changes, guardrails) | Untagged resources, tag-inheritance/required-tag gaps, resource locks, resourcechanges (14d) cost-driving changes, budgets/anomaly-alerts/FOCUS-export presence | Enforce required tags (Policy) + tag inheritance; place protective locks before deletion; create budgets, ML anomaly alerts (scheduledActions InsightAlert), scheduled FOCUS export |

---

## Generic fallback rule

Any discovered ARM type **not present as a key above** (and therefore absent from [`matrix-keys.txt`](./matrix-keys.txt)) is routed to the **FinOps & Completeness agent's generic path**:

1. Pull actual `EffectiveCost`/`AmortizedCost` for all resources of that type from the Cost Management Query API grouped by `ResourceId` (api-version `2025-03-01`).
2. **Apply the Cost Resolution Chain so cost is never null** (see also `SKILL.md` Core Principle #2):
   - **billed** if step 1 returned a real non-zero amount;
   - else **list-price (Retail API)** — `usage quantity × current unit rate` from the Azure Retail Prices API by `serviceName` + `armRegionName`, priced as of the run date (this is the path that matters on **credit/sponsorship subscriptions**, where billed shows `$0`);
   - else **list-price (web)** — WebSearch today's price for the service/SKU/region, compute, and cite the URL + date;
   - else **manual** — flag `price unavailable — manual review` (never a silent `$0`).
3. Attempt a generic idle heuristic: `az monitor metrics list-definitions --resource <id>`, then sample the most cost-relevant metric over 30 days.
4. Read tags + locks.
5. Emit a report row marked **"Analyzed (generic fallback) — no specialized rule"** with its cost **and basis** (`billed` / `list (Retail API)` / `list (web)` / `manual`). Never drop a resource, and never leave it at an unexplained `$0`.

**Invariant:** every discovered type appears in the analysis output. This is **enforced by code** in [`../scripts/reconcile.sh`](../scripts/reconcile.sh) (Phase 5), which exits non-zero unless the run can attest `N of N resource types analyzed, 0 gaps` — it is no longer a prose promise.

## Kind-discriminated types (an important subtlety)

A few cost-critical resources share ONE ARM `type` but behave differently by `kind`, so type-level reconciliation alone is not enough:

- `microsoft.web/sites` = **Web App** (`kind=app`), **Function App** (`kind=functionapp`), or **Logic App Standard** (`kind=workflowapp`). Web/Function are owned by Agent 1; Logic App Standard by Agent 4.

These are tracked in [`matrix-kind-keys.txt`](./matrix-kind-keys.txt). The preflight seeds `$RG-discriminated-kinds.txt`, and `reconcile.sh` warns if any discovered kind was not individually addressed — closing the false-completeness gap where a Logic App could be silently analyzed as a generic web app while the engine still reported "0 gaps".

## Child / proxy resources (analyzed via parent, not reconciled as types)

Some billable behaviors live on **child resources** that Azure Resource Graph does **not** return from `Resources | distinct type` (e.g. `storageAccounts/blobServices`, `storageAccounts/fileServices`, `cognitiveServices/accounts/deployments`, `managedClusters/agentPools`, `netAppAccounts/capacityPools`, `reservationOrders/reservations`). These are intentionally **kept out of `matrix-keys.txt`** (they would be dead keys that can never enter the gap set). They are analyzed by their owning agent **through the parent** (e.g. Azure Files provisioned-v2 via the storage account; PTU deployments via the Cognitive account). By contrast, `sql/servers/databases`, `sql/servers/elasticPools`, and `cognitiveServices/accounts/projects` (Azure AI Foundry projects) **DO** surface as first-class ARG rows and therefore **remain keys** with their own matrix rows. Rule of thumb: add a child type as a key only if `Resources | distinct type` actually returns it.

## Maintenance & self-check

- When you add a **specialized analyzer rule**, add the matching row here **and** a key in [`matrix-keys.txt`](./matrix-keys.txt) — but only if ARG returns that type from `distinct type` (do not add dead child keys).
- For a new kind-discriminator, add a line to [`matrix-kind-keys.txt`](./matrix-kind-keys.txt) and have the preflight capture its `kind`.
- `matrix-keys.txt` must have **no duplicate keys**, and every key must map to exactly one of the five agents.
- Quick self-check:

```bash
# No duplicate keys
sort references/matrix-keys.txt | uniq -d           # expect no output
# Every key is a well-formed lowercased ARM type
grep -vE '^[a-z0-9.]+/[a-z0-9/_-]+$' references/matrix-keys.txt   # expect no output
# Count keys
wc -l < references/matrix-keys.txt
# End-to-end gate (after analysis files exist)
bash scripts/reconcile.sh <resource-group>          # exit 0 = 0 gaps
```
