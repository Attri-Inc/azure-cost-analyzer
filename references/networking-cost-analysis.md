# Networking & Data Transfer Cost Analysis (Deep Playbook)

Deep FinOps playbook for Azure networking, content delivery, and data-transfer spend. Owned by the **Networking & Data Transfer** analysis agent. Networking gateways, firewalls, and Bastion are frequently the single largest line item in a resource group ($140-$3,000+/mo each) yet bill continuously whether traffic flows or not. This file makes every premium standing-charge service visible, attaches a utilization verdict, and surfaces orphans, retirements, and egress.

**Method is LIVE-first.** Every dollar figure below is an **approximate** illustrative USD snapshot (mostly East US, Pay-As-You-Go, late-2025/2026). They are NOT the source of truth. Pull actual spend from the **Cost Management Query API** (ActualCost + AmortizedCost) and unit rates from the **Azure Retail Prices API** (`https://prices.azure.com/api/retail/prices`). Use [pricing-reference.md](./pricing-reference.md) only as an offline fallback. Never present a hardcoded number as authoritative.

**Placeholders (bash):** `$RG` = resource group name, `$SUB_ID` = subscription ID. Set them once:

```bash
RG="<resource-group>"
SUB_ID="$(az account show --query id -o tsv)"
```

**Cross-links:** completeness backbone is [resource-coverage-matrix.md](./resource-coverage-matrix.md) (keys in [matrix-keys.txt](./matrix-keys.txt)); shared reconciliation, Advisor, and guardrails live in [finops-framework-and-tooling.md](./finops-framework-and-tooling.md); commitment math (gateways are NOT reservable, but ExpressRoute/firewall hosting VMs may be) in [commitment-discounts.md](./commitment-discounts.md). General networking az commands in [azure-cli-commands.md](./azure-cli-commands.md); orphan base queries in [resource-graph-queries.md](./resource-graph-queries.md).

> **`date` portability:** examples use macOS BSD `date -v`. The GNU/Linux equivalent is given inline. macOS: `date -u -v-30d +%Y-%m-%dT%H:%M:%SZ`. Linux: `date -u -d '30 days ago' +%Y-%m-%dT%H:%M:%SZ`. To make a block portable, compute the bounds first:
> ```bash
> # Portable 30-day window (works on macOS and GNU/Linux)
> END="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
> START="$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '30 days ago' +%Y-%m-%dT%H:%M:%SZ)"
> ```

---

## 0. Coverage gate — enumerate every Microsoft.Network / Microsoft.Cdn type first

Run this BEFORE pricing anything. It guarantees no networking resource type in the RG is skipped. Reconcile the returned `type` list against [matrix-keys.txt](./matrix-keys.txt) (rows `microsoft.network/*` and `microsoft.cdn/profiles`). Any type present here but not analyzed below is a coverage miss the FinOps agent must flag.

```kql
Resources
| where resourceGroup =~ '$RG'
| where type startswith 'microsoft.network/' or type startswith 'microsoft.cdn/'
| summarize Count=count() by type
| order by Count desc
```

Inventory with SKU/tier in one shot (drives the premium-service table):

```bash
az resource list --resource-group "$RG" \
  --query "[?starts_with(type,'Microsoft.Network/') || starts_with(type,'Microsoft.Cdn/')].{name:name,type:type,sku:sku.name,location:location}" -o json
```

---

## 1. Premium standing-charge services — fixed cost + utilization verdict

These services bill a fixed hourly fee **regardless of traffic**. A "standing charge" verdict logic decides idle / right-sized / oversized by pairing the fixed fee against an Azure Monitor utilization metric. All prices **approximate** — confirm via Retail Prices API per `armRegionName`.

| Service (ARM type) | SKU / tier | Approx. fixed cost (East US) | Variable add-on | Utilization metric | Verdict logic |
|---|---|---|---|---|---|
| **Azure Firewall** `microsoft.network/azurefirewalls` | Basic | lower fixed, higher per-GB (SMB) | data processed | `Throughput`, `SNATPortUtilization`, `FirewallHealth` | Basic on >250 Mbps sustained = undersized |
| | Standard | ~$1.25/hr (~$912/mo) | ~$0.016/GB | `Throughput` | avg `Throughput` ≈ 0 over 30d → **idle** (delete, or stop via the ip-config-delete + `update` workaround in §7); high `SNATPortUtilization` (>0.95) → add public IPs |
| | Premium | ~$2.496/hr (~$1,822/mo) | ~$0.016/GB | IDPS/TLS usage | Premium with **no** TLS inspection / IDPS configured → **oversized** (downgrade to Standard, save ~$910/mo) |
| **VPN Gateway** `microsoft.network/virtualnetworkgateways` (gatewayType=Vpn) | VpnGw1(AZ)…VpnGw5(AZ) | VpnGw1 ~$0.19/hr (~$139/mo); VpnGw2 ~$0.49/hr (~$358/mo); scales up to Gw5 | +$0.015/hr per S2S tunnel 11-30; ~$0.01/hr per extra P2S conn; outbound data | `TunnelAverageBandwidth`, `P2SConnectionCount` | both ≈ 0 over 30d → **idle** (delete); bandwidth far below SKU ceiling → **oversized** (downsize) |
| **ExpressRoute Gateway** `microsoft.network/virtualnetworkgateways` (gatewayType=ExpressRoute) | Standard/HighPerf/UltraPerf/ErGw1-3AZ | hourly, **separate from circuit** | outbound (per circuit plan) | `ExpressRouteGatewayBitsPerSecond` | ≈ 0 → **idle**; deleting the **circuit** but keeping the gateway still bills — delete both |
| **ExpressRoute Circuit** `microsoft.network/expressroutecircuits` | Local / Standard / Premium add-on | fixed monthly port/circuit fee by SKU/bandwidth | metered egress (0 on Unlimited) | `BitsInPerSecond`, `BitsOutPerSecond` | low utilization + Unlimited plan → switch to Metered; Premium add-on unused → drop |
| **Application Gateway v2** `microsoft.network/applicationgateways` | Standard_v2 | ~$0.246/hr (~$179.58/mo) fixed | +$0.008/CU-hr | `EstimatedBilledCapacityUnits`, `CurrentCapacityUnits`, `ComputeUnits`, `Throughput` | min-instance reserve burning CU at ~0 traffic → **oversized** (lower autoscale min toward true baseline; min=0 only for non-prod — see §7) |
| | WAF_v2 | ~$0.443/hr (~$323.39/mo) fixed | +$0.0144/CU-hr | same | WAF_v2 + DDoS **Network** plan → should bill at Standard_v2 rate; confirm |
| **Application Gateway v1** `microsoft.network/applicationgateways` | Standard / WAF (no `_v2`) | per-instance fixed + data processed | — | — | **RETIRED 28 Apr 2026** — migrate to v2 (see §4) |
| **Front Door** `microsoft.cdn/profiles` | Standard_AzureFrontDoor | ~$35/mo base **per profile** | per-10k req + egress | request/egress meters | many small profiles → consolidate (see §6) |
| | Premium_AzureFrontDoor | ~$330/mo base **per profile** | per-10k req + egress | — | Premium without managed-WAF / Private Link / bot need → **oversized** (Standard suffices) |
| **Front Door (classic)** `microsoft.network/frontdoors` | classic | ~$0.03/hr first 5 routing rules + ~$0.012/hr each extra | data + per-WAF-policy | — | **RETIRES 31 Mar 2027** — migrate to `microsoft.cdn/profiles` |
| **Azure Bastion** `microsoft.network/bastionhosts` | Developer | **free** | — | sessions | dev/test single-VM access → use Developer |
| | Basic | ~$0.19/hr (~$139/mo) | outbound data (5 GB/mo free) | sessions | 0 sessions over 30d → **idle**; multiple across peered VNets → consolidate to hub |
| | Standard | ~$0.29/hr (~$212/mo) + ~$0.14/hr per extra scale instance | outbound data | sessions, scaleUnits | non-prod Standard with no advanced feature → downgrade to Basic (delete+recreate) |
| | Premium | higher | outbound data | sessions | confirm session recording / private-only need, else downgrade |
| **NAT Gateway** `microsoft.network/natgateways` | (single SKU) | ~$0.045/hr (~$32.40/mo) per gateway | ~$0.045/GB processed | `ByteCount`, `SNATConnectionCount` | no subnet attached → **orphan** (delete); recommended explicit-egress path for new VNets once default outbound access defaults off (31 Mar 2026, see §4) |
| **Private Endpoint** `microsoft.network/privateendpoints` | (per endpoint) | ~$0.01/hr (~$7.30/mo) each | tiered ~$0.01/GB in+out | provisioningState | target resource missing/disconnected → **orphan** (delete) |
| **DDoS — Network Protection** `microsoft.network/ddosprotectionplans` | Network | ~$2,944/mo (covers 100 IPs) + ~$29.50/extra IP | — | count protected public IPs | **tenant-wide & shareable** — duplicate plans = pure waste; <~15 IPs → switch to IP Protection |
| **DDoS — IP Protection** | IP | ~$199/IP/mo | — | protected IP count | >~15 IPs → Network plan cheaper (break-even ~15) |
| **Public IP** `microsoft.network/publicipaddresses` | Standard static | ~$0.005/hr (~$3.65/mo); **idle/unassociated billed at a higher hourly rate**; global/anycast ~$0.01/hr | — | association | unassociated → **orphan** (still billed) |
| **Public IP Prefix** `microsoft.network/publicipprefixes` | Standard | ~$0.006 per IP/hr (whole prefix billed) | — | IPs in use | over-allocated prefix → right-size/release |
| **Load Balancer** `microsoft.network/loadbalancers` | Standard | first 5 rules (LB+outbound) $0.025/hr; extra rule $0.01/hr; +$0.005/GB processed; inbound NAT rules **free** | data processed | `ByteCount`, `VipAvailability` | empty backend pool → **orphan** (~$18+/mo); Basic → retired (see §4) |
| **Private DNS Zone** `microsoft.network/privatednszones` | (per zone) | ~$0.50/zone/mo | ~$0.40/M queries | VNet links, record count | 0 VNet links → **orphan** (delete) |
| **Public DNS Zone** `microsoft.network/dnszones` | (per zone) | ~$0.50/zone/mo (first 25) | per-M queries | record sets | dangling zone → subdomain-takeover risk + cost |
| **Traffic Manager** `microsoft.network/trafficmanagerprofiles` | (per profile) | per-M DNS queries + per monitored endpoint/mo | fast health-check +$1 Azure/$2 ext per endpoint/mo | endpoint count, profileStatus | disabled profile still billing endpoint health checks → delete |

> **Reservation note:** None of these network gateways/firewalls/Bastion are covered by Reservations or Savings Plans — the only levers are delete, downsize, deallocate, or consolidate. See [commitment-discounts.md](./commitment-discounts.md) to confirm scope before claiming an RI/SP applies.

---

## 2. Idle / oversized detection — `az monitor metrics` thresholds per service

Pull 30 days of metrics per resource and compare the average against the verdict threshold. Always pair a **near-zero utilization metric with a non-trivial fixed fee** — that pairing, not the metric alone, is the idle signal.

```bash
END="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
START="$(date -u -v-30d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '30 days ago' +%Y-%m-%dT%H:%M:%SZ)"
```

### Azure Firewall — Throughput + SNAT port utilization
Idle if avg `Throughput` ≈ 0; SNAT-constrained if `SNATPortUtilization` > 0.95 (add public IPs, not a downgrade).

```bash
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Network/azureFirewalls/$FW" \
  --metric Throughput SNATPortUtilization FirewallHealth \
  --interval PT1H --start-time "$START" --end-time "$END" \
  --aggregation Average Maximum -o json
```

### Application Gateway v2 — billed capacity units vs reserved floor
`EstimatedBilledCapacityUnits` near the `min`-instance reserve (10 CU/instance) while `Throughput`/`ComputeUnits` ≈ 0 means you are paying for a reserve you never use → lower the autoscale min toward your true baseline (§7). One CU = max(2,500 conns, 1 GB/hr ≈ 2.22 Mbps, 1 compute unit). Set the min to sustained baseline, not peak; min=0 is acceptable for non-prod, but for prod keep a small min (≥1) to absorb the first traffic without a cold-start wait.

```bash
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Network/applicationGateways/$AGW" \
  --metric EstimatedBilledCapacityUnits CurrentCapacityUnits ComputeUnits Throughput CurrentConnections \
  --interval PT1H --start-time "$START" --end-time "$END" \
  --aggregation Average Maximum -o json
```

### VPN / ExpressRoute Gateway — tunnel bandwidth + P2S connections
Idle if `TunnelAverageBandwidth` and `P2SConnectionCount` both ≈ 0 (VPN), or `ExpressRouteGatewayBitsPerSecond` ≈ 0 (ER) over 30 days.

```bash
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Network/virtualNetworkGateways/$GW" \
  --metric TunnelAverageBandwidth P2SConnectionCount ExpressRouteGatewayBitsPerSecond \
  --interval PT1H --start-time "$START" --end-time "$END" \
  --aggregation Average Maximum -o json
```

### Azure Bastion — sessions
Zero sessions over 30 days on a paid (Basic/Standard/Premium) host = idle candidate.

```bash
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Network/bastionHosts/$BAS" \
  --metric "sessions" \
  --interval PT1H --start-time "$START" --end-time "$END" \
  --aggregation Average Total -o json
```

### Load Balancer — ByteCount (+ availability)
Standard LB with near-zero `ByteCount` and an empty backend pool = orphan; pair with the §3 KQL.

```bash
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Network/loadBalancers/$LB" \
  --metric ByteCount PacketCount VipAvailability DipAvailability \
  --interval PT1H --start-time "$START" --end-time "$END" \
  --aggregation Average Total -o json
```

### NAT Gateway — processed bytes
```bash
az monitor metrics list \
  --resource "/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Network/natGateways/$NAT" \
  --metric ByteCount SNATConnectionCount \
  --interval PT1H --start-time "$START" --end-time "$END" \
  --aggregation Total -o json
```

**Verdict table (apply per resource):**

| Service | Metric | Idle threshold (30d avg) | Oversized signal | Action |
|---|---|---|---|---|
| Firewall | `Throughput` | ≈ 0 Mbps | Premium + no IDPS/TLS | delete, or stop (ip-config-delete + `update`, §7); downgrade Premium→Standard |
| App Gateway v2 | `EstimatedBilledCapacityUnits` | = min-reserve, traffic ≈ 0 | min > observed peak CU | lower autoscale min to baseline (min=0 non-prod only; prod ≥1) |
| VPN GW | `TunnelAverageBandwidth` + `P2SConnectionCount` | both ≈ 0 | bandwidth ≪ SKU ceiling | delete; downsize SKU |
| ExpressRoute GW | `ExpressRouteGatewayBitsPerSecond` | ≈ 0 | — | delete gateway + circuit |
| Bastion | `sessions` | 0 sessions | non-prod Standard/Premium | delete; downgrade; Developer SKU |
| Load Balancer | `ByteCount` | ≈ 0 + empty backend | — | delete |
| NAT Gateway | `ByteCount` | ≈ 0 + no subnet | — | delete |

---

## 3. Orphan & idle KQL set (Azure Resource Graph)

Run each in Resource Graph Explorer or `az graph query -q "<kql>"`. Scoped to `$RG`. These are the load-bearing detections — every positive hit is a line item the report must price and remediate.

### 3a. Orphaned / idle public IPs (NAT- and prefix-aware) with Basic-retirement flag
A Standard public IP is still billed when unassociated. Excludes IPs legitimately held by a NAT gateway or a public IP prefix.

```kql
Resources
| where type =~ 'microsoft.network/publicipaddresses'
| where resourceGroup =~ '$RG'
| extend assoc = properties.ipConfiguration, nat = properties.natGateway, prefix = properties.publicIPPrefix
| where isnull(assoc) and isnull(nat) and isnull(prefix)
| project name,
          sku = tostring(sku.name),
          alloc = tostring(properties.publicIPAllocationMethod),
          ip = tostring(properties.ipAddress),
          retirementRisk = iif(tostring(sku.name)=='Basic','Basic SKU retired 30 Sep 2025 - migrate to Standard','-'),
          tags
| order by name asc
```

Public IP SKU census (count Basic = retirement exposure, Standard = cost exposure):

```kql
Resources
| where type =~ 'microsoft.network/publicipaddresses'
| where resourceGroup =~ '$RG'
| summarize count() by tostring(sku.name)
```

### 3b. Empty Load Balancer backends + Basic LB retirement
```kql
Resources
| where type =~ 'microsoft.network/loadbalancers'
| where resourceGroup =~ '$RG'
| extend backends = properties.backendAddressPools
| project name,
          sku = tostring(sku.name),
          backendCount = array_length(backends),
          rules = array_length(properties.loadBalancingRules),
          retirementRisk = iif(tostring(sku.name)=='Basic','Basic LB retired 30 Sep 2025','-')
| where backendCount == 0 or sku == 'Basic'
| order by name asc
```

### 3c. Empty Application Gateway backends + v1 retirement + autoscale floor
```kql
Resources
| where type =~ 'microsoft.network/applicationgateways'
| where resourceGroup =~ '$RG'
| extend tier = tostring(properties.sku.tier),
         minCap = toint(properties.autoscaleConfiguration.minCapacity),
         backends = array_length(properties.backendAddressPools)
| project name, tier,
          skuName = tostring(properties.sku.name),
          capacity = toint(properties.sku.capacity),
          minAutoscale = minCap,
          emptyBackend = (backends == 0),
          v1Retirement = iif(tier in ('Standard','WAF'),'v1 retires 28 Apr 2026 - migrate to v2','-')
| order by name asc
```

### 3d. Unattached NAT gateways (billed with no subnet)
```kql
Resources
| where type =~ 'microsoft.network/natgateways'
| where resourceGroup =~ '$RG'
| where isnull(properties.subnets) or array_length(properties.subnets) == 0
| project name, sku = tostring(sku.name), location, tags
```

### 3e. Disconnected / dangling private endpoints
Flags connections not in `Approved`/`Connected` state or with a missing target.

```kql
Resources
| where type =~ 'microsoft.network/privateendpoints'
| where resourceGroup =~ '$RG'
| mv-expand conn = properties.privateLinkServiceConnections
| project name,
          target = tostring(conn.properties.privateLinkServiceId),
          state = tostring(conn.properties.privateLinkServiceConnectionState.status),
          subnet = tostring(properties.subnet.id)
| extend dangling = iif(state !in ('Approved','Connected') or isempty(target),'review/delete','-')
```

### 3f. Orphaned NICs holding public IPs (real cost surfaced via the held IP)
```kql
Resources
| where type =~ 'microsoft.network/networkinterfaces'
| where resourceGroup =~ '$RG'
| where isnull(properties.virtualMachine)
| mv-expand ipc = properties.ipConfigurations
| project nic = name,
          privateIp = tostring(ipc.properties.privateIPAddress),
          publicIpId = tostring(ipc.properties.publicIPAddress.id)
| order by nic asc
```

### 3g. Unassociated NSGs (governance + flow-log cost hygiene)
```kql
Resources
| where type =~ 'microsoft.network/networksecuritygroups'
| where resourceGroup =~ '$RG'
| where isnull(properties.networkInterfaces) and isnull(properties.subnets)
| project name, resourceGroup, location
| sort by name asc
```

### 3h. Orphaned route tables (no subnet associations)
```kql
Resources
| where type =~ 'microsoft.network/routetables'
| where resourceGroup =~ '$RG'
| where isnull(properties.subnets) or array_length(properties.subnets) == 0
| project name, location, tags
```

### 3i. Idle private DNS zones (no VNet links) left by deleted private endpoints
```kql
Resources
| where type =~ 'microsoft.network/privatednszones'
| where resourceGroup =~ '$RG'
| extend links = toint(properties.numberOfVirtualNetworkLinks),
         records = toint(properties.numberOfRecordSets)
| where links == 0
| project name, virtualNetworkLinks = links, recordSets = records, tags
```

### 3j. Orphaned Azure Front Door WAF policies (no association)
AFD WAF policies (`microsoft.network/frontdoorwebapplicationfirewallpolicies`, see [matrix-keys.txt](./matrix-keys.txt) row 56) keep accumulating after their Front Door endpoint is deleted. A policy with no `securityPolicies`/`frontendEndpointLinks` association is dead config.

```kql
Resources
| where type =~ 'microsoft.network/frontdoorwebapplicationfirewallpolicies'
| where resourceGroup =~ '$RG'
| extend assocEndpoints = array_length(properties.securityPolicies),
         legacyLinks = array_length(properties.frontendEndpointLinks)
| where (isnull(assocEndpoints) or assocEndpoints == 0)
    and (isnull(legacyLinks) or legacyLinks == 0)
| project name, policyState = tostring(properties.policySettings.enabledState), location, tags
```

(Standard/Premium AFD WAF custom rules are free; classic AFD WAF policies bill per policy + per-million WAF requests, so an orphaned classic policy is real spend.)

### 3k. Empty / disabled Traffic Manager profiles still billing endpoint health checks
```kql
Resources
| where type =~ 'microsoft.network/trafficmanagerprofiles'
| where resourceGroup =~ '$RG'
| project name,
          status = tostring(properties.profileStatus),
          endpoints = array_length(properties.endpoints)
| where status =~ 'Disabled' or endpoints == 0
```

---

## 4. Retirement & migration watchlist (with deadlines)

Each is both an **outage risk** and a **cost-migration decision**. The report must list affected resources, the deadline, and the migration action. Confirm a current deadline via WebSearch / the linked FAQ before acting — Microsoft has shifted several of these.

| Item | Deadline | Detection | Migration action / cost impact |
|---|---|---|---|
| **Basic SKU public IP** | **Retired 30 Sep 2025** (no new creates after 31 Mar 2025; no SLA) | §3a flag `sku.name=='Basic'` | Upgrade to Standard; may require disassociation. Slight cost increase but required. |
| **Basic Load Balancer** | **Retired 30 Sep 2025** | §3b flag `sku.name=='Basic'` | Upgrade Basic→Standard (Standard is paid). Use guided upgrade script. |
| **Application Gateway v1** | **Retires 28 Apr 2026** | §3c `tier in ('Standard','WAF')` (no `_v2`) | Migrate to v2 (autoscale + AZ); v2 often cheaper at low load. Use `AzureApplicationGatewayV1ToV2` migration script / portal flow. |
| **Azure Front Door (classic)** | **Retires 31 Mar 2027** (no new onboarding / managed certs after 15 Aug 2025) | §5 KQL `type=~'microsoft.network/frontdoors'` | Migrate to `microsoft.cdn/profiles` Std/Premium — free routing rules, ~45% lower egress. |
| **Azure CDN (classic)** | **Retires 30 Sep 2027** (no new onboarding / managed certs after 15 Aug 2025) | §5 KQL `sku.name` classic families (`Standard_Microsoft`, `*_Verizon`, `*_Akamai`) | Migrate to Front Door Standard/Premium tier. |
| **Non-AZ VPN Gateway SKUs** | **No new create after 1 Nov 2025; retire Sep 2026** | §1 KQL flag `VpnGw1-5` without `AZ` suffix | Migrate to AZ SKU (received price cut 1 Jan 2025 — cheaper now + zone-resilient). |
| **Default (implicit) outbound access for VMs** | **31 Mar 2026** (API versions after this date default `defaultOutboundAccess=false` for subnets in **new** VNets) | subnets with VMs and no NAT GW, no LB outbound rule, no instance-level public IP | Note, not an emergency: **existing** VMs/VNets keep their current outbound connectivity; this affects **new** VNets (and new VMs in subnets where the property is unset). Going forward, configure an explicit outbound method — NAT Gateway (recommended; ~$32/mo + data), Load Balancer outbound rule, or a directly attached public IP. |

Non-AZ VPN Gateway detection KQL:

```kql
Resources
| where type =~ 'microsoft.network/virtualnetworkgateways'
| where resourceGroup =~ '$RG'
| extend skuName = tostring(properties.sku.name)
| project name,
          gatewayType = tostring(properties.gatewayType),
          skuName,
          tier = tostring(properties.sku.tier),
          nonAZretirement = iif(skuName has_any ('VpnGw1','VpnGw2','VpnGw3','VpnGw4','VpnGw5') and skuName !has 'AZ',
                                'Non-AZ VPN SKU: no create after 1 Nov 2025, retires Sep 2026','-'),
          tags
```

Retirement source FAQs: AppGw v1 retirement, Front Door classic-retirement-faq, CDN classic-cdn-retirement-faq, VPN gateway-sku-consolidation, default-outbound-access (all under `learn.microsoft.com`).

---

## 5. Data-transfer & egress cost analysis

Egress, inter-region, cross-AZ, and VNet peering are pure **variable** spend with no resource fee, and the hardest cost to attribute. Estimate it from Cost Management meters, not from resource inventory.

### 5a. Cost Management query by meter (Bandwidth + network meter categories)
ActualCost grouped by `Meter`, filtered to the networking meter categories. This is the authoritative figure for egress/peering — never estimate it from a hardcoded per-GB rate.

```bash
FROM="$(date -u -v-1m +%Y-%m-%d 2>/dev/null || date -u -d '1 month ago' +%Y-%m-%d)"
TO="$(date -u +%Y-%m-%d)"

az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2023-11-01" \
  --body '{
    "type":"ActualCost","timeframe":"Custom",
    "timePeriod":{"from":"'"$FROM"'","to":"'"$TO"'"},
    "dataset":{
      "granularity":"None",
      "aggregation":{"totalCost":{"name":"Cost","function":"Sum"}},
      "grouping":[{"type":"Dimension","name":"Meter"}],
      "filter":{"dimensions":{"name":"MeterCategory","operator":"In",
        "values":["Bandwidth","Virtual Network","Azure Front Door Service","Content Delivery Network"]}}
    }
  }' -o json
```

> Run the same body with `"type":"AmortizedCost"` to reconcile against amortized spend (matters when a circuit/plan straddles a reservation or commitment). Reconciliation rules: [finops-framework-and-tooling.md](./finops-framework-and-tooling.md).

### 5b. What drives the bill (all rates approximate — confirm via Retail Prices API)
- **Internet egress:** first 100 GB/mo free **tenant-wide**; intra-continental ~$0.02/GB, inter-continental ~$0.05/GB (tiered down at volume).
- **Cross-AZ transfer:** same-AZ free; **cross-AZ ~$0.01/GB** — adds up fast for chatty multi-AZ apps.
- **VNet peering:** billed **ingress AND egress at BOTH ends**. Regional peering is cheaper; **global** peering is rated by zone (higher). Two peered VNets each pay for traffic in both directions.
- **Per-GB processing add-ons stack ON TOP of bandwidth:** NAT Gateway ~$0.045/GB, Azure Firewall ~$0.016/GB, Private Endpoint ~$0.01/GB, Load Balancer ~$0.005/GB, Bastion outbound (first 5 GB/mo free). A single packet egressing the internet through a firewall behind a NAT gateway is billed by firewall processing + NAT processing + bandwidth egress.

### 5c. Detect global (cross-region) VNet peering — higher data-transfer rate
```kql
Resources
| where type =~ 'microsoft.network/virtualnetworks'
| where resourceGroup =~ '$RG'
| mv-expand peer = properties.virtualNetworkPeerings
| extend remoteId = tostring(peer.properties.remoteVirtualNetwork.id)
| project vnet = name,
          localRegion = location,
          peerName = tostring(peer.name),
          peerState = tostring(peer.properties.peeringState),
          remoteVnet = remoteId
```

CLI enumeration of peerings across every VNet in the RG:

```bash
for v in $(az network vnet list -g "$RG" --query "[].name" -o tsv); do
  az network vnet peering list -g "$RG" --vnet-name "$v" \
    --query "[].{vnet:'$v',peer:name,state:peeringState,remote:remoteVirtualNetwork.id}" -o json
done
```

### 5d. Attribution method
1. Pull §5a meter totals → that is the RG's **realized** data-transfer spend.
2. Bucket meters into: internet egress (`Bandwidth`), inter/intra-region + peering (`Virtual Network`), Front Door egress, CDN egress.
3. Cross-reference per-resource processed-bytes metrics (§2: NAT `ByteCount`, Firewall `Throughput`, LB `ByteCount`) to attribute a meter to a specific gateway/firewall.
4. For peering, the §5c global-peering hits explain the `Virtual Network` meter spikes.
5. Report the realized figure with its source ("Cost Management meter, last full month"), and use per-GB rates only to project the *savings* of a co-location/caching change — labeled approximate.

### 5e. Front Door / CDN profile census (base-fee exposure + classic detection)
```kql
Resources
| where type in~ ('microsoft.cdn/profiles','microsoft.network/frontdoors')
| where resourceGroup =~ '$RG'
| extend skuName = tostring(sku.name)
| project name, type, skuName,
          classic = iif(type =~ 'microsoft.network/frontdoors'
                        or (skuName has 'Microsoft' and skuName !has 'AzureFrontDoor')
                        or skuName has 'Verizon' or skuName has 'Akamai',
                        'Classic - migrate before 2027','Standard/Premium'),
          tags
| order by type asc
```

```bash
az afd profile list -g "$RG" -o json 2>/dev/null
az cdn profile list -g "$RG" --query "[].{name:name,sku:sku.name}" -o json 2>/dev/null
```

Multiply Standard base ~$35/mo and Premium base ~$330/mo by the **profile count** — base fees are per-profile and the most common Front Door overspend.

---

## 6. Consolidation tactics

### 6a. Hub firewall + shared Firewall Policy
Multiple `microsoft.network/azurefirewalls` across peered/spoke VNets each carry a full ~$912/mo (Standard) standing charge. Collapse to one hub firewall in a hub-and-spoke topology and route spokes through it via UDR. Use a **parent/child Firewall Policy hierarchy** (`microsoft.network/firewallpolicies`): the first policy used across regions is free; standalone policies in additional regions can incur management charges, so share one parent policy. **Savings: ~$912/mo per eliminated Standard firewall.**

```bash
az network firewall list -g "$RG" \
  --query "[].{name:name,tier:sku.tier,sku:sku.name,policy:firewallPolicy.id,pips:length(ipConfigurations)}" -o json
az network firewall policy list -g "$RG" -o json
```

### 6b. Hub Bastion over peered VNets
Deploy a single Bastion in the hub VNet and reach VMs in peered spokes (IP-based connection / peered-VNet support) instead of one Bastion per VNet. For dev/test single-VM access use the free **Developer** SKU. **Savings: ~$139-$212/mo per eliminated Bastion.**

```bash
az network bastion list -g "$RG" --query "[].{name:name,sku:sku.name,scaleUnits:scaleUnits}" -o json
```

### 6c. Front Door classic → Standard/Premium consolidation
Migrate classic CDN/Front Door (retirements in §4) and **consolidate many small classic profiles into a few Premium profiles with multiple endpoints**. Std/Premium make routing rules, first 100 custom domains, and inbound transfer free; Microsoft docs show consolidating ~60 profiles to ~4 saving ~27%, and lower egress overall. Pick **Standard** unless managed WAF rules, Private Link origins, or bot protection are required (Premium-only). **Savings: ~27-68% lower TCO depending on profile sprawl.**

### 6d. DDoS Network-vs-IP break-even (~15 IPs)
- IP Protection: ~$199/IP/mo. Network Protection: ~$2,944/mo flat (covers 100 IPs).
- **Break-even ≈ 15 protected IPs.** Below 15 → IP Protection wins; above → Network plan.
- Network Protection is **tenant-wide and shareable** — point all VNets/subscriptions at **one** plan; every duplicate plan is ~$2,944/mo of pure waste.
- Bonus: a Network plan makes AppGw **WAF_v2 bill at the lower Standard_v2 rate** — factor that discount into the firewall/AppGw line item.

```bash
az network ddos-protection list -g "$RG" -o json 2>/dev/null
```

```kql
Resources
| where type =~ 'microsoft.network/ddosprotectionplans'
| where resourceGroup =~ '$RG'
| project name, protectedVNets = array_length(properties.virtualNetworks)
```

---

## 7. Per-action remediation commands with risk level

**Always run the §2 metrics + §3 KQL dependency check first.** Validate downstream dependencies (gateway routes, firewall rules, DNS resolution) before any delete. Lock production connectivity resources. Detailed pre-delete gates: [safety-checklist.md](./safety-checklist.md).

| # | Action | Risk | Approx. saving | Command |
|---|---|---|---|---|
| 1 | Delete orphaned Standard public IP | **Low** | ~$3.65/mo each | `az network public-ip delete --name $PIP --resource-group $RG` |
| 2 | Upgrade Basic public IP → Standard (retired) | **Medium** (may need disassociation) | required, slight cost up | `az network public-ip update --name $PIP --resource-group $RG --sku Standard` |
| 3 | Delete empty/Basic Load Balancer | **Low** (empty) / **Medium** (Basic→Standard) | ~$18+/mo | `az network lb delete --name $LB --resource-group $RG` |
| 4 | App Gateway v2: lower autoscale min instances toward true baseline | **Low-Medium** (cold-start while scaling out, ~3-7 min) | ~$58/mo (Std) / ~$105/mo (WAF) per reserved instance | `az network application-gateway update --name $AGW --resource-group $RG --set autoscaleConfiguration.minCapacity=$MIN`. **Non-prod:** `$MIN=0` is fine. **Prod:** set `$MIN` to your sustained baseline (≥1) to avoid cold-start latency on the first request — the service stays HA at min=0 via internal instances, but a brand-new scale-out adds minutes of provisioning delay. |
| 5 | Migrate App Gateway v1 → v2 (before 28 Apr 2026) | **High** (re-architecture, IP/listener changes) | avoids outage; often cheaper | use `AzureApplicationGatewayV1ToV2` migration script / portal migrate flow |
| 6 | Delete idle VPN/ExpressRoute gateway | **High** (breaks connectivity) | $140-$1,500+/mo | `az network vnet-gateway delete --name $GW --resource-group $RG` |
| 7 | Downsize / migrate VPN GW to AZ SKU | **Medium** (recreate, brief downtime) | e.g. VpnGw2→VpnGw1 ~$220/mo | `az network vnet-gateway delete --name $GW --resource-group $RG` then recreate with `--sku VpnGw1AZ` |
| 8 | Delete idle Azure Firewall | **High** (drops egress/inspection) | ~$912/mo (Std) | `az network firewall delete --name $FW --resource-group $RG` |
| 9 | Stop (deallocate) dev/test Firewall off-hours | **Medium** (no inspection while down) | up to ~65% of fixed fee | No `deallocate`/`allocate` verb exists. Stop = remove the IP config then update: `az network firewall ip-config delete -f $FW -g $RG -n $IPCONFIG` then `az network firewall update -f $FW -g $RG`. Start = re-add the IP config (public IP + subnet) and update again. See [safety-checklist.md](./safety-checklist.md) Networking-Specific Cautions. |
| 10 | Downgrade Firewall Premium → Standard (no IDPS/TLS) | **Medium** (lose IDPS/TLS) | ~$910/mo | recreate at Standard tier (no in-place tier change) |
| 11 | Delete unattached NAT gateway | **Low** | ~$32/mo + data | `az network nat gateway delete --name $NAT --resource-group $RG` |
| 12 | Add explicit NAT GW for outbound (new VNets after 31 Mar 2026) | **Low** (adds cost; gives explicit, reliable egress) | adds ~$32/mo + data | `az network nat gateway create -g $RG -n $NAT --public-ip-addresses $PIP` then `az network vnet subnet update -g $RG --vnet-name $VNET -n $SUBNET --nat-gateway $NAT`. Existing VNets keep current egress; configure this for new VNets or when you want explicit outbound. |
| 13 | Delete dangling private endpoint | **Medium** (verify no live consumer) | ~$7.30/mo each | `az network private-endpoint delete --name $PE --resource-group $RG` |
| 14 | Delete orphaned private DNS zone | **Medium** (verify no resolution dependency) | ~$0.50/zone/mo | `az network private-dns zone delete --name $ZONE --resource-group $RG` |
| 15 | Delete orphaned NIC (release its public IP first) | **Low** | freed PIP ~$3.65/mo | `az network nic delete --name $NIC --resource-group $RG` |
| 16 | Delete unassociated NSG | **Low** | governance + flow-log cost | `az network nsg delete --name $NSG --resource-group $RG` |
| 17 | Delete orphaned route table | **Low** | governance | `az network route-table delete --name $RT --resource-group $RG` |
| 18 | Delete idle/empty Bastion; consolidate to hub | **Medium** (lose admin access path) | ~$139-$212/mo each | `az network bastion delete --name $BAS --resource-group $RG` |
| 19 | Delete orphaned AFD WAF policy | **Low** | classic per-policy fee | `az network front-door waf-policy delete --name $POL --resource-group $RG` |
| 20 | Delete disabled/empty Traffic Manager profile | **Low** | per-endpoint health-check fee | `az network traffic-manager profile delete --name $TMP --resource-group $RG` |
| 21 | Switch DDoS Network → IP Protection (<15 IPs) | **Medium** (re-protect each IP) | ~$2,944 − (199×IPs)/mo | enable IP Protection per public IP; remove the Network `ddosProtectionPlan` reference |
| 22 | Consolidate duplicate DDoS Network plans to one tenant-wide plan | **Medium** (repoint VNets) | ~$2,944/mo per removed plan | repoint VNets to the single shared `ddosProtectionPlan`, delete extras |

---

## 8. Live-rate confirmation (never invent a price)

Pull region-correct retail rates before quoting any figure above. Example for Virtual Network meters in East US:

```bash
curl -s "https://prices.azure.com/api/retail/prices?\$filter=serviceName%20eq%20'Virtual%20Network'%20and%20armRegionName%20eq%20'eastus'" \
  | jq '.Items[] | {meter:.meterName, sku:.skuName, price:.retailPrice, unit:.unitOfMeasure}'
```

Swap `serviceName` for `'Azure Firewall'`, `'VPN Gateway'`, `'Application Gateway'`, `'Azure Front Door Service'`, `'Bandwidth'`, `'NAT Gateway'`, `'Private Link'`, `'Azure DNS'`, `'Azure DDoS Protection'`, or `'Traffic Manager'`, and `armRegionName` for the RG's region. Every number in this file is an approximate snapshot; the Retail Prices API + Cost Management Query API are the source of truth.

---

## Report sections this playbook feeds

1. Networking & Content Delivery Cost Summary (total, % of RG, top 5 line items)
2. Premium Network Services Inventory (§1 — SKU, fixed monthly cost, utilization verdict)
3. Retirement & Migration Watchlist (§4 — deadline, affected resources, action)
4. Orphaned & Idle Networking Resources (§3 — per-item monthly cost)
5. Data Transfer & Egress Analysis (§5 — Cost Management meters)
6. Content Delivery & Edge (§5e/§6c — profile base-fee exposure, classic consolidation, WAF tier placement)
7. DDoS Protection Optimization (§6d — Network-vs-IP break-even, shared-plan consolidation)
8. Connectivity Hub Consolidation (§6 — firewall, Bastion, gateway)
9. Networking Optimization Scenarios (§7 — Conservative / Moderate / Aggressive with $/mo + exact command)
10. Networking Safety Notes (verify dependencies & DNS before deletion; lock prod connectivity)
