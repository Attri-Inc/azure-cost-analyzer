# Pre-Deletion Safety Checklist

Follow this protocol before deleting or modifying any Azure resource. Never recommend hard deletion without completing this checklist.

**Standard placeholders used throughout:** `$RG` (resource group), `$SUB_ID` (subscription ID), `$RESOURCE_ID`, `$RESOURCE_NAME`, `$RESOURCE_TYPE`. All commands assume `bash`. Where a command uses macOS `date -v`, the GNU/Linux `date -d` equivalent is given alongside.

> **Cost-truth note:** Every "estimated savings" figure cited in a deletion proposal is *approximate* until confirmed against live data. Source of truth is the Cost Management Query API (ActualCost + AmortizedCost) for realized spend and the Azure Retail Prices API for unit rates. Never invent a price. See [`finops-framework-and-tooling.md`](finops-framework-and-tooling.md) and [`pricing-reference.md`](pricing-reference.md) (offline fallback only).

---

## Decision Tree: Which Path Do I Follow?

Not every cost action is a deletion. Choose the path first, then execute.

```
Is the change DESTRUCTIVE (data loss / hard delete / non-recoverable)?
│
├── YES → Full 5-Step Verification Process (below). No exceptions for prod.
│
└── NO → Is it a REVERSIBLE RATE CHANGE (AHB, RI/SP purchase, scale-to-zero,
         redundancy/tier downgrade, pause/stop)?
         │
         ├── YES → Lighter verification path (see "Reversible Rate Changes vs
         │          Destructive Changes"). Commitment purchases still need the
         │          commitment-purchase caution checklist.
         │
         └── NO  → Treat as destructive; run the full 5-Step process.
```

When in doubt, treat the action as destructive.

---

## 5-Step Verification Process

### Step 1: Dependency Check

Before deleting any resource, verify it is not depended upon by other resources.

```bash
# Check activity log for recent access/modifications (last 90 days)
# macOS:
az monitor activity-log list --resource-group "$RG" \
  --start-time "$(date -u -v-90d +%Y-%m-%dT%H:%M:%SZ)" \
  --output json \
  --query "[?resourceId=='$RESOURCE_ID']"
# GNU/Linux equivalent for the start-time:
#   --start-time "$(date -u -d '90 days ago' +%Y-%m-%dT%H:%M:%SZ)"

# Check if resource has any locks
az lock list --resource-group "$RG" \
  --resource-name "$RESOURCE_NAME" \
  --resource-type "$RESOURCE_TYPE" \
  --output json

# For Storage: Check if any app references this storage account
az webapp list --resource-group "$RG" --query "[].siteConfig.appSettings[?contains(value, '$STORAGE_NAME')]" --output json

# For Redis: Check if any app references this cache
az webapp list --resource-group "$RG" --query "[].siteConfig.appSettings[?contains(value, '$REDIS_NAME')]" --output json

# For SQL: Check connection strings
az webapp list --resource-group "$RG" --query "[].siteConfig.connectionStrings[?contains(value, '$SQL_SERVER')]" --output json
```

**Pass criteria**: No active dependencies found, no recent access in activity logs.

> For the newly covered resource types (AKS, Recovery Services/Backup vaults, private endpoints + private DNS, Front Door/CDN, Cognitive/OpenAI, ACR), Step 1 is **not sufficient on its own** — run the matching block in [Resource-Type-Specific Pre-Deletion Dependency Checks](#resource-type-specific-pre-deletion-dependency-checks) below before proceeding.

### Step 2: Data Backup Verification

| Resource Type | Backup Action Required |
|--------------|----------------------|
| Storage Account | Export containers/blobs to separate account or download locally |
| SQL Database | Create export (.bacpac) via `az sql db export` |
| PostgreSQL | Create backup via `az postgres flexible-server backup create` |
| Redis Cache | Export RDB file via Portal or `az redis export` (Premium tier) |
| Key Vault | Enable soft-delete (90-day recovery window, usually on by default) |
| App Service | Download publish profile and app content; export app settings |
| Cosmos DB | Enable point-in-time restore or create manual backup |
| Log Analytics | Export critical queries and saved searches |
| Managed Disk (Microsoft.Compute/disks) | **Snapshot-first gate**: create a snapshot (`az snapshot create --source "$DISK_ID"`) and confirm it succeeded *before* deleting the disk. Detached/orphaned ≠ disposable — capture the snapshot first. |
| Snapshot (Microsoft.Compute/snapshots) | **Last-copy gate**: before deleting, confirm the snapshot is NOT the only surviving copy of data from an already-deleted disk/VM. Delete on a *last-copy* check, never on age alone — an old snapshot can be the sole remaining backup. |
| AKS cluster | Back up PVC data; capture manifests (`kubectl get all -A -o yaml`); export cluster config |
| Recovery Services / Backup vault | **Do not delete vault until protected items are confirmed migrated or intentionally abandoned** (see below) |
| Container Registry (ACR) | Export images (`az acr import`/`acr transfer` to another registry) before deletion |
| Cognitive Services / Azure OpenAI | Export fine-tuned models, custom deployments, and keys; capture deployment names + capacity |

```bash
# Example: Export SQL database before deletion
az sql db export --admin-password "$PASS" --admin-user "$USER" \
  --storage-key "$STORAGE_KEY" --storage-key-type StorageAccessKey \
  --storage-uri "https://$STORAGE.blob.core.windows.net/backups/$DB.bacpac" \
  --name "$DB_NAME" --server "$SQL_SERVER" --resource-group "$RG"

# Example: Managed disk — SNAPSHOT-FIRST gate (snapshot must succeed before disk deletion)
az snapshot create -g "$RG" -n "${DISK_NAME}-predelete-snap" --source "$DISK_ID" -o json
# Verify the snapshot completed before deleting the disk:
az snapshot show -g "$RG" -n "${DISK_NAME}-predelete-snap" \
  --query "{state:provisioningState, sizeGB:diskSizeGb}" -o json   # expect provisioningState == "Succeeded"

# Example: Snapshot — LAST-COPY gate (do not delete on age alone)
# Confirm the source disk still exists; if the disk is gone, this snapshot may be the ONLY copy of that data.
az snapshot show -g "$RG" -n "$SNAPSHOT_NAME" --query "creationData.sourceResourceId" -o tsv
SRC_DISK_ID=$(az snapshot show -g "$RG" -n "$SNAPSHOT_NAME" --query "creationData.sourceResourceId" -o tsv)
az disk show --ids "$SRC_DISK_ID" -o tsv 2>/dev/null \
  && echo "Source disk still exists — snapshot is not the last copy" \
  || echo "SOURCE DISK GONE — this snapshot may be the LAST COPY; do NOT delete without sign-off"
```

**Pass criteria**: Backup confirmed and verified as restorable. For a disk, a snapshot exists and reports `Succeeded` before deletion (snapshot-first gate). For a snapshot, deletion is justified by a last-copy check (source data still exists elsewhere, or its loss is signed off) — not by snapshot age alone.

### Step 3: Stakeholder Notification

Before deleting any production or shared resource, notify stakeholders.

**Notification Template**:

```
Subject: [Azure Resource Deletion] {RESOURCE_NAME} in {RESOURCE_GROUP}

Team,

The following Azure resource has been identified for deletion as part of cost optimization:

- Resource: {RESOURCE_NAME}
- Type: {RESOURCE_TYPE}
- Resource Group: {RESOURCE_GROUP}
- Reason: {REASON - e.g., "Orphaned disk with no VM attachment since 2025-08-15"}
- Estimated savings: ${MONTHLY_SAVINGS}/month (approximate; confirm via Cost Management)
- Planned deletion date: {DATE + 7 days minimum}

Action required:
- If you depend on this resource, please respond within 5 business days
- A backup has been created at: {BACKUP_LOCATION}

If no objection is received by {DEADLINE_DATE}, the resource will be deleted.

Regards,
{YOUR_NAME}
```

**Pass criteria**: Notification sent, waiting period observed (minimum 5 business days for production, 2 for dev/test).

### Step 4: Resource Lock Placement

Before deletion, place a temporary **Delete lock** on resources you want to *keep*. This prevents accidental cascade deletions.

```bash
# Lock resources you want to KEEP (protect against accidental deletion)
az lock create --name "cost-review-protect" \
  --lock-type CanNotDelete \
  --resource-group "$RG" \
  --resource-name "$KEEP_RESOURCE_NAME" \
  --resource-type "$KEEP_RESOURCE_TYPE" \
  --notes "Temporary lock during cost optimization - safe to remove after review"

# List all locks to verify
az lock list --resource-group "$RG" --output table
```

**Pass criteria**: All "keep" resources are locked.

### Step 5: Staged Deletion

Never bulk-delete. Follow this order to respect dependencies:

**Deletion Order** (top-down):

1. **Application layer first**: Web Apps, Function Apps, Container Apps, AKS workloads (drain/cordon node pools before removing the cluster)
2. **AI / Integration / Data-platform layer**: Azure OpenAI / Cognitive Services *deployments* (delete deployments before the account), Machine Learning online/batch endpoints, Logic Apps / Service Bus / Event Hubs / Event Grid subscriptions, API Management, Synapse SQL/Spark pools and Data Factory pipelines (pause first where possible). See [`ai-ml-integration-cost-analysis.md`](ai-ml-integration-cost-analysis.md).
3. **Middleware**: Redis Cache, CDN/Front Door (remove routes/origins first), Container Registry (after confirming no image-pull consumers)
4. **Data layer**: SQL Databases (after backup), Storage Accounts (after backup), Cosmos DB
5. **Infrastructure**: App Service Plans (after all apps removed), AKS clusters (after node pools/PVCs/LBs cleared), VNets (after all subnets and private endpoints cleared)
6. **Backup / Recovery layer**: Recovery Services & Backup vaults — only after protected items are stopped/migrated and the soft-delete window is understood (see below). Vaults frequently block resource-group deletion when they still hold protected items.
7. **Monitoring**: App Insights, Log Analytics (after confirming no connected sources, DCRs, or diagnostic settings)
8. **Networking cleanup**: Private endpoints + private DNS zone records, Public IPs, NSGs, NICs, Route Tables, gateways/firewalls (verify connectivity first — see networking cautions)

```bash
# Delete a single resource (always use --yes to avoid interactive prompt in scripts)
az resource delete --ids "$RESOURCE_ID" --verbose

# Verify deletion
az resource show --ids "$RESOURCE_ID" 2>/dev/null && echo "STILL EXISTS" || echo "DELETED"
```

---

## Resource-Type-Specific Pre-Deletion Dependency Checks

These checks supplement Step 1 for the newly covered resource types. Run the matching block **before** scheduling a deletion. Cross-reference the coverage matrix in [`resource-coverage-matrix.md`](resource-coverage-matrix.md) so no in-scope type is skipped.

### AKS (Managed Kubernetes) — node pools, PVCs, load balancers

Deleting an AKS cluster cascades into the **node resource group** (`MC_*`), tearing down managed disks backing PersistentVolumeClaims, the cluster load balancer, and any auto-provisioned public IPs. Stateful data on dynamically provisioned disks is lost unless backed up.

```bash
# Cluster + node pools (each pool is a billable VMSS)
az aks show -g "$RG" -n "$AKS_NAME" --query "{powerState:powerState.code, nodeRG:nodeResourceGroup}" -o json
az aks nodepool list -g "$RG" --cluster-name "$AKS_NAME" \
  -o table --query "[].{name:name, mode:mode, count:count, vmSize:vmSize, scaleDownMode:scaleDownMode}"

# What lives in the managed node resource group (disks, LBs, public IPs)
NODE_RG=$(az aks show -g "$RG" -n "$AKS_NAME" --query nodeResourceGroup -o tsv)
az resource list -g "$NODE_RG" -o table

# In-cluster dependency: live workloads, services of type LoadBalancer, and bound PVCs
az aks get-credentials -g "$RG" -n "$AKS_NAME" --overwrite-existing
kubectl get pvc -A
kubectl get svc -A --field-selector spec.type=LoadBalancer
kubectl get pdb -A   # PodDisruptionBudgets that may block a drain
```

**Pass criteria**: No bound PVCs holding data you need, no LoadBalancer services serving live traffic, node pools confirmed safe to destroy. Drain/cordon before deletion. See [`commitment-discounts.md`](commitment-discounts.md) — AKS node pools may be covered by reservations/savings plans, so deleting them strands committed spend.

### Recovery Services / Backup vaults — active protected items, soft-delete window

A vault with active protected items **cannot be deleted** and will block resource-group deletion. Disabling protection moves recovery points into a **soft-delete** state (default retention is 14 days for Recovery Services vaults; longer for some Backup-vault workloads). Purging immediately is irreversible.

```bash
# Recovery Services vault: list backup items still protected
az backup item list --resource-group "$RG" --vault-name "$VAULT" -o table 2>/dev/null

# Check soft-delete configuration (do NOT disable soft-delete casually)
az backup vault backup-properties show --resource-group "$RG" --name "$VAULT" -o json

# Backup vault (newer "Microsoft.DataProtection/backupVaults") protected instances
az dataprotection backup-instance list --resource-group "$RG" --vault-name "$VAULT" -o table 2>/dev/null
```

**Pass criteria**: Every protected item is either migrated, intentionally abandoned with sign-off, or its retention is confirmed expendable. **Stop protection with "retain data" first**; only "stop with delete data" after RPO/DR sign-off. Do not purge soft-deleted recovery points until the soft-delete window and DR posture are explicitly accepted. See the [Backup / Retention Caution](#backup--retention-caution) section.

### Private endpoints + private DNS zones — resolution dependency

Deleting a private endpoint (PE) breaks private connectivity to its target PaaS resource for every VNet that resolves through the linked private DNS zone. A stale A-record in the private DNS zone left after PE deletion causes silent resolution failures.

```bash
# List private endpoints and what they connect to
az network private-endpoint list -g "$RG" \
  -o json --query "[].{name:name, target:privateLinkServiceConnections[0].privateLinkServiceId, subnet:subnet.id}"

# Which private DNS zones exist and which VNets are linked to them
az network private-dns zone list -g "$RG" -o table
az network private-dns link vnet list -g "$RG" --zone-name "$PRIVATE_DNS_ZONE" -o table

# A-records inside the zone (look for the record pointing at the PE NIC private IP)
az network private-dns record-set a list -g "$RG" --zone-name "$PRIVATE_DNS_ZONE" -o table
```

**Pass criteria**: No live workload depends on private resolution through this PE/zone. Remove the matching private DNS A-record(s) when the PE is deleted to avoid dangling/stale resolution. See [`networking-cost-analysis.md`](networking-cost-analysis.md).

### Front Door / CDN — origin and route bindings

Deleting a Front Door (Standard/Premium) profile or CDN endpoint that still has live routes/origins serving traffic causes an immediate outage for any hostname fronted by it. Custom domains bound to the profile must be re-homed first.

```bash
# Front Door Standard/Premium
az afd profile show -g "$RG" --profile-name "$FD_PROFILE" -o json
az afd route list -g "$RG" --profile-name "$FD_PROFILE" --endpoint-name "$FD_ENDPOINT" -o table
az afd origin-group list -g "$RG" --profile-name "$FD_PROFILE" -o table
az afd custom-domain list -g "$RG" --profile-name "$FD_PROFILE" -o table

# Classic CDN
az cdn endpoint list -g "$RG" --profile-name "$CDN_PROFILE" -o table
az cdn custom-domain list -g "$RG" --profile-name "$CDN_PROFILE" --endpoint-name "$CDN_ENDPOINT" -o table
```

**Pass criteria**: No active routes carrying production traffic, no custom domains still pointing at the profile/endpoint. Re-point or remove custom domains first; otherwise you create a dangling-DNS / subdomain-takeover risk (see [DNS Cleanup Checklist](#dns-cleanup-checklist)).

### Cognitive Services / Azure OpenAI — live deployments before deleting the account

The account resource is the billing anchor, but the *deployments* (model + capacity) under it serve live inference traffic. Deleting the account hard-deletes every deployment and key, and (for Azure OpenAI) any fine-tuned model artifacts. Cognitive Services accounts also support soft-delete — a purged account frees the name immediately but is unrecoverable.

```bash
# List the account(s) and their kind/SKU
az cognitiveservices account list -g "$RG" \
  -o table --query "[].{name:name, kind:kind, sku:sku.name, location:location}"

# List LIVE deployments under an Azure OpenAI / Cognitive account (these serve traffic)
az cognitiveservices account deployment list -g "$RG" --name "$AOAI_ACCOUNT" \
  -o table --query "[].{name:name, model:properties.model.name, sku:sku.name, capacity:sku.capacity}"

# Find apps referencing the account endpoint/keys
az webapp list -g "$RG" --query "[].siteConfig.appSettings[?contains(value, '$AOAI_ACCOUNT')]" -o json
```

**Pass criteria**: No deployment is serving live traffic; consumers re-pointed. **Delete deployments first, then the account.** For provisioned-throughput (PTU) deployments, confirm whether capacity is reservation-backed before tearing it down. See [`ai-ml-integration-cost-analysis.md`](ai-ml-integration-cost-analysis.md).

### Azure Container Registry (ACR) — image pull consumers

Deleting an ACR breaks every consumer that pulls images from it: AKS, Container Apps, App Service for Containers, ACI, and CI/CD pipelines. Deletion is hard and immediate.

```bash
# Repositories and tags in the registry
az acr repository list --name "$ACR_NAME" -o table
az acr repository show-tags --name "$ACR_NAME" --repository "$REPO" -o table

# Consumers: AKS attached to this ACR (managed identity / AcrPull role assignment)
az role assignment list --scope "$(az acr show -n "$ACR_NAME" --query id -o tsv)" \
  -o table --query "[?roleDefinitionName=='AcrPull'].{principal:principalName, type:principalType}"

# Container Apps / Web Apps referencing the registry login server
az containerapp list -g "$RG" --query "[].properties.configuration.registries[?contains(server, '$ACR_NAME')]" -o json 2>/dev/null
az webapp list -g "$RG" --query "[].siteConfig.linuxFxVersion" -o tsv | grep -i "$ACR_NAME" || true
```

**Pass criteria**: No active AcrPull consumer, no deployment manifest referencing the registry login server. If only cost reduction is needed, prefer **downgrading the SKU** (Premium → Standard → Basic, where geo-replication/retention features are unused) over deletion — a reversible rate change (see below).

---

## Reversible Rate Changes vs Destructive Changes

Many cost optimizations change the *rate you pay* without destroying data or breaking connectivity. These are **LOW-RISK and reversible** and do **not** require the full 5-step deletion protocol. Use the lighter verification path documented for each. (Commitment purchases are reversible only within strict exchange/refund limits — see the [Commitment-Purchase Caution](#commitment-purchase-caution).)

| Action | Reversible? | Risk | Lighter verification path |
|--------|-------------|------|---------------------------|
| Azure Hybrid Benefit (AHB) enablement | Yes (toggle off) | Low | Verify eligible licenses exist; toggle on; confirm rate drop in next Cost Management amortized view |
| Reservation / Savings Plan purchase | Partially (exchange/refund limits) | Low–Med | See commitment-purchase caution before buying |
| Scale-to-zero / autoscale min=0 | Yes | Low | Confirm cold-start is acceptable; verify wake-on-request works |
| Redundancy downgrade — GRS→LRS | Yes (re-upgrade) | Low–Med | Easy/reversible toggle; confirm DR/RPO requirements allow it; **prod needs DR sign-off** |
| Redundancy change involving ZRS/GZRS (e.g. LRS↔ZRS, GRS↔GZRS) | **Not a simple toggle** — may require conversion/migration or recreate | Med | Some conversions are blocked, multi-step (e.g. LRS→GZRS needs LRS→GRS→GZRS or LRS→ZRS→GZRS with a 72h wait), region-limited, or require a manual migration. **Do not promise instant reversibility — confirm the current conversion path on live docs.** |
| Tier / SKU downgrade (e.g. Premium→Standard) | Yes (re-upgrade) | Low–Med | Confirm feature parity; validate perf headroom; watch for feature loss |
| Pause / stop (Synapse pool, SQL DB, VM deallocate, AKS stop) | Yes (resume/start) | Low | Confirm no scheduled job needs it live; verify resume time is acceptable |

### Azure Hybrid Benefit (AHB) enablement

Enabling AHB applies your on-prem Windows Server / SQL Server licenses to lower the compute rate. It changes billing only.

```bash
# VM: enable AHB for Windows Server
az vm update -g "$RG" -n "$VM_NAME" --license-type Windows_Server
# Reverse: --license-type None

# SQL: AHB is set on the database/elastic pool license type
az sql db update -g "$RG" -s "$SQL_SERVER" -n "$DB_NAME" --license-type BasePrice   # AHB on
# Reverse: --license-type LicenseIncluded
```

**Lighter path:** confirm eligible licenses with the license owner → toggle → verify the amortized rate change in the next Cost Management cycle. No backup, no grace period needed.

### Scale-to-zero / minimum-instance reduction

```bash
# Container Apps: allow scale to zero
az containerapp update -g "$RG" -n "$APP" --min-replicas 0
# Reverse: --min-replicas 1
```

**Lighter path:** confirm the workload tolerates cold start and that traffic patterns are bursty/idle. Reversible instantly.

### Redundancy / tier downgrade

```bash
# Storage redundancy downgrade (GRS -> LRS). Easy/reversible: re-run with the higher SKU to re-upgrade.
az storage account update -g "$RG" -n "$STORAGE_NAME" --sku Standard_LRS

# SQL service tier / objective downgrade
az sql db update -g "$RG" -s "$SQL_SERVER" -n "$DB_NAME" --service-objective S0
```

**Reversibility nuance — not all redundancy changes are equal:**

- **GRS↔LRS** is an easy, in-place, reversible SKU toggle (re-run `az storage account update --sku Standard_GRS` to restore). This is the genuinely low-risk case.
- **Anything involving ZRS/GZRS** is *not* a simple toggle. A direct **LRS→GZRS is unsupported** and requires a two-step conversion (LRS→GRS→GZRS or LRS→ZRS→GZRS, with a **72-hour wait** between ZRS-involving steps); some conversions are **blocked** (e.g. when boot diagnostics are enabled), are **region-limited**, or require a **manual migration / recreate** into a new account when crossing regions. Treat these as planned migrations, **not** instantly reversible rate changes — confirm the current supported conversion path on the live [storage redundancy migration docs](https://learn.microsoft.com/en-us/azure/storage/common/redundancy-migration) before promising reversibility.

**Lighter path:** for **non-prod GRS↔LRS**, confirm perf/DR headroom and toggle. For **prod redundancy downgrade**, require DR/RPO sign-off (this is the boundary where "low-risk" stops — a GRS→LRS downgrade reduces your disaster-recovery posture even though the data is intact). For **ZRS/GZRS changes**, route through a migration plan rather than the lighter path. See [Backup / Retention Caution](#backup--retention-caution).

### Pause / stop (compute and data-platform)

```bash
# VM: deallocate (stops compute billing; disk billing continues)
az vm deallocate -g "$RG" -n "$VM_NAME"     # reverse: az vm start

# AKS: stop the cluster (stops node-pool VM billing; control plane + disks remain)
az aks stop -g "$RG" -n "$AKS_NAME"          # reverse: az aks start

# Synapse dedicated SQL pool: pause (stops compute billing; storage remains)
az synapse sql pool pause -g "$RG" --workspace-name "$WS" -n "$POOL"   # reverse: ... resume

# SQL Database serverless auto-pause is configured, not a destructive action:
az sql db update -g "$RG" -s "$SQL_SERVER" -n "$DB_NAME" --auto-pause-delay 60
```

**Lighter path:** confirm no scheduled job/SLA requires the resource live and that the resume latency is acceptable. Fully reversible; no data loss.

---

## Commitment-Purchase Caution

Reservations and savings plans are **term-locked** financial commitments (1-year or 3-year), not resource changes. They reduce rate, never delete anything — but a bad purchase locks spend you may not be able to recover. Treat the *purchase* as the risky action.

Before buying:

- [ ] **Verify steady-state usage** in Cost Management (ActualCost + AmortizedCost) over at least 30 days — ideally 60–90 — so the committed quantity matches sustained, not peak, demand. Use the right-sizing/coverage views in [`commitment-discounts.md`](commitment-discounts.md).
- [ ] **Prefer Shared scope** (subscription-shared or management-group) over Single-subscription scope so the benefit floats to wherever matching usage runs and waste is minimized.
- [ ] **Prefer instance-size flexibility** — buy reservations at a flexibility group level (e.g. a VM series ratio) rather than a single exact SKU, so resizing within the family keeps the discount applied.
- [ ] **Start with savings plans for dynamic/heterogeneous compute**, reservations for stable/predictable SKUs; do not over-commit a single term.
- [ ] **Understand exchange/refund limits before purchase**: reservation exchanges are constrained and Microsoft has tightened/retired exchange flexibility for some products — confirm the *current* policy on the live Azure Reservations docs. Cancellations/refunds are capped (historically a limited self-service refund cap per rolling 12 months and pro-rated early-termination fees), and savings plans are generally **non-cancelable and non-exchangeable** for the term. **Confirm the current terms before committing — do not rely on remembered limits.**

**Pass criteria**: committed quantity ≤ verified steady-state usage, scope = Shared (unless a specific reason), flexibility enabled, exchange/refund policy confirmed for the specific product. No grace period applies (nothing is deleted), but the commitment is effectively irreversible for the term.

---

## Networking-Specific Cautions

Networking resources rarely show "data loss," but deleting the wrong one causes immediate, broad connectivity outages. See [`networking-cost-analysis.md`](networking-cost-analysis.md) for the cost angles.

- **Never delete a VPN/ExpressRoute gateway, Azure Firewall, or private endpoint without verifying live connectivity and DNS.** Check connection/throughput metrics over the last 7–30 days before concluding a gateway or firewall is idle — a low-traffic gateway can still be the only path for a critical workload.

  ```bash
  # Gateway connection state + recent tunnel traffic (do this before any delete decision)
  az network vpn-connection list -g "$RG" -o table
  az monitor metrics list --resource "$GATEWAY_ID" \
    --metric "TunnelTotalFlowCount" \
    --start-time "$(date -u -v-7d +%Y-%m-%dT%H:%M:%SZ)" -o table
  # GNU/Linux: --start-time "$(date -u -d '7 days ago' +%Y-%m-%dT%H:%M:%SZ)"

  # Azure Firewall throughput before assuming it is idle
  az monitor metrics list --resource "$FIREWALL_ID" \
    --metric "Throughput" \
    --start-time "$(date -u -v-7d +%Y-%m-%dT%H:%M:%SZ)" -o table
  ```

- **Deallocate, don't delete, dev/test Azure Firewalls.** Azure Firewall has **no `deallocate`/`allocate` (or start/stop) CLI verbs** — `az network firewall` only exposes `create/delete/list/show/update/wait` plus the `ip-config` subgroup. To **stop (deallocate)** a firewall and halt the hourly charge while preserving rules, **delete its IP configuration and then `update`**; to **start (reallocate)**, **re-add the IP configuration** against the firewall subnet + public IP. Deleting the firewall itself destroys the policy associations, so use the IP-config workaround for non-prod pausing.

  ```bash
  # STOP / deallocate (halts hourly billing, keeps the resource & rules) — preferred for non-prod
  az network firewall ip-config delete -f "$FIREWALL_NAME" -g "$RG" -n "$IPCONFIG_NAME"
  az network firewall update -f "$FIREWALL_NAME" -g "$RG"   # commits the deallocation

  # START / reallocate later by re-adding the IP config against the firewall subnet + public IP
  az network firewall ip-config create -f "$FIREWALL_NAME" -g "$RG" -n "$IPCONFIG_NAME" \
    --public-ip-address "$PUBLIC_IP_NAME" --vnet-name "$VNET_NAME"
  az network firewall update -f "$FIREWALL_NAME" -g "$RG"   # commits the reallocation
  ```

- **Basic → Standard public IP migration involves downtime / disassociation.** Basic SKU public IPs and Basic Load Balancer are on a **retirement path (Basic public IP IPs retire 30 September 2025)**; migration to Standard SKU is not in-place — the IP must be disassociated from its resource, migrated, and reassociated, which drops connectivity during the cutover. Confirm the current retirement date and migration tooling on the live Azure networking docs before scheduling. Plan a maintenance window.

- **Application Gateway v1 → v2 migration is a re-create, not an upgrade.** AppGw v1 (and WAF v1) are **retired (28 April 2026 retirement)**; v2 migration deploys a new gateway with a new frontend IP, requiring DNS cutover and a maintenance window. Treat as a planned migration with downtime, not a rate change. Confirm the current deadline on the live docs.

- **Private endpoint deletion** is covered under [its dependency-check block](#private-endpoints--private-dns-zones--resolution-dependency) — always pair PE deletion with the matching private DNS A-record removal.

---

## Backup / Retention Caution

Backup and DR settings protect against incidents that have not happened yet, so their "value" is invisible in steady-state cost data. Reducing them to save money trades real money against tail risk.

- **Do not reduce vault redundancy on production without RPO/DR sign-off.** Switching a Recovery Services / Backup vault storage replication from Geo-redundant (GRS) to Locally-redundant (LRS) lowers cost but removes cross-region recoverability. Vault storage redundancy can only be changed **before** the first backup is configured for some vault types — verify the current constraint before promising the change is reversible.

  ```bash
  az backup vault backup-properties show -g "$RG" -n "$VAULT" \
    --query "{redundancy:storageType, crossRegionRestore:crossRegionRestoreFlag}" -o json
  ```

- **Do not shorten retention on production without sign-off.** Cutting retention (daily/weekly/monthly/yearly recovery points) immediately marks older points for expiry and can violate compliance/regulatory retention requirements. Capture the current policy first.

  ```bash
  az backup policy list -g "$RG" --vault-name "$VAULT" -o table
  az backup policy show  -g "$RG" --vault-name "$VAULT" -n "$POLICY" -o json
  ```

- **Purging recovery points is irreversible.** "Stop protection and delete data" and purging soft-deleted items cannot be undone. Always "stop protection and retain data" first; only delete after the RPO/DR owner signs off and the soft-delete window is acknowledged.

**Pass criteria**: any redundancy/retention reduction on a prod vault has explicit RPO/DR sign-off recorded in the deletion proposal; no recovery points are purged without acknowledgement of irreversibility.

---

## Grace Period Recommendations

| Environment | Minimum Grace Period | Recommended |
|-------------|---------------------|-------------|
| Production | 14 days | 30 days |
| Staging | 7 days | 14 days |
| Development | 3 days | 7 days |
| Test/Sandbox | 1 day | 3 days |

During the grace period:
- Resource is tagged for deletion but not yet deleted
- Monitoring continues to verify no access occurs
- Stakeholders can object

```bash
# Tag resource as scheduled for deletion
# macOS:
az tag update --resource-id "$RESOURCE_ID" --operation merge --tags \
  "ScheduledForDeletion=true" \
  "DeletionDate=$(date -u -v+14d +%Y-%m-%d)" \
  "DeletionReason=Cost optimization" \
  "ReviewedBy=$(az account show --query user.name --output tsv)"
# GNU/Linux equivalent for DeletionDate:
#   "DeletionDate=$(date -u -d '+14 days' +%Y-%m-%d)"
```

> Reversible rate changes (AHB, scale-to-zero, pause, tier/redundancy downgrade in non-prod) do **not** need a grace period — they are toggled and observed. The grace period applies to destructive deletions.

---

## DNS Cleanup Checklist

After deleting resources with custom domains or DNS entries:

- [ ] Remove CNAME records pointing to deleted App Service
- [ ] Remove A records pointing to deleted Public IPs
- [ ] Remove **private DNS A-records** pointing to a deleted private endpoint NIC private IP
- [ ] Remove custom-domain bindings on a deleted Front Door/CDN profile before/with deletion
- [ ] Update TXT verification records
- [ ] Check for dangling DNS entries (subdomain takeover risk)
- [ ] Update any external DNS providers (Cloudflare, Route53, etc.)

```bash
# Check for custom domains in App Service
az webapp config hostname list --webapp-name "$APP_NAME" --resource-group "$RG" --output table

# List public DNS zones in the resource group
az network dns zone list --resource-group "$RG" --output table

# List records in a public DNS zone
az network dns record-set list --zone-name "$ZONE" --resource-group "$RG" --output table

# Private DNS zones + their A-records (for private-endpoint cleanup)
az network private-dns zone list --resource-group "$RG" --output table
az network private-dns record-set a list --zone-name "$PRIVATE_DNS_ZONE" --resource-group "$RG" --output table
```

**Dangling DNS Warning**: A deleted Azure resource with a still-active CNAME pointing to `*.azurewebsites.net`, `*.azurefd.net`, `*.azureedge.net`, or `*.cloudapp.azure.com` is a subdomain takeover vulnerability. Always remove DNS records before or immediately after resource deletion — this applies to Front Door/CDN custom domains and private DNS records too.

---

## Terraform / IaC State Cleanup

If resources are managed by Terraform, ARM templates, or Bicep:

- [ ] Remove resource from Terraform state: `terraform state rm 'azurerm_resource.name'`
- [ ] Update Terraform configuration files to remove the resource block
- [ ] Run `terraform plan` to verify no drift or unintended changes
- [ ] For ARM/Bicep: Remove the resource block from the template, then redeploy — see the **ARM/Bicep Complete-mode caution** below (Complete mode is itself a destructive action, not a routine apply)
- [ ] For reversible rate changes (SKU/license/retention) managed by IaC, **change the IaC source** too — otherwise the next apply silently reverts your optimization

```bash
# Check if resource group has deployments (indicates IaC management)
az deployment group list --resource-group "$RG" --output table --query "[].{name:name, timestamp:timestamp, state:properties.provisioningState}" | head -20
```

### ARM/Bicep Complete-mode deployment is a DESTRUCTIVE action

> **CAUTION — Complete mode deletes resources.** Deploying an ARM/Bicep template in **Complete** mode deletes *every* resource in the resource group that is **not present in the template** — not just the resource you intended to remove. A template that is missing a resource you meant to keep will silently delete it. Microsoft does not recommend Complete mode for this reason; prefer Incremental mode or deployment stacks for targeted removals. Treat any Complete-mode deployment with the same gravity as a hard delete and run the relevant parts of the 5-Step Verification Process first.

**Mandatory before any Complete-mode deployment:**

1. **Run `what-if` first** and read every line flagged `Delete` — this is the dry run that prevents accidental deletions.

   ```bash
   # Preview exactly what Complete mode will create/modify/DELETE before committing
   az deployment group what-if \
     --resource-group "$RG" \
     --mode Complete \
     --template-file ./template.json
   # Inspect every "Delete:" entry — these resources will be destroyed.
   ```

2. **Confirm the template is comprehensive** — it must declare every resource in the RG you intend to keep.
3. **Only then deploy** (and prefer Incremental mode unless deletion of out-of-template resources is the explicit, signed-off goal):

   ```bash
   az deployment group create \
     --resource-group "$RG" \
     --mode Complete \
     --name cost-cleanup-complete \
     --template-file ./template.json
   ```

**Pass criteria**: `what-if` output reviewed, every `Delete` line is intentional and signed off, and the template is confirmed to contain all keep resources — or use Incremental mode / deployment stacks instead.

---

## Rollback Plan

Before any deletion, document the rollback plan:

1. **Backup location**: Where backups are stored
2. **Restoration procedure**: Step-by-step commands to recreate the resource
3. **Configuration snapshot**: App settings, connection strings, firewall rules
4. **Estimated restoration time**: How long to rebuild if needed
5. **Who to contact**: Escalation path if rollback is needed

For reversible rate changes the rollback is simply the inverse command (documented inline in the [Reversible Rate Changes](#reversible-rate-changes-vs-destructive-changes) tables); for commitment purchases the rollback is the exchange/refund flow within its limits.

```bash
# Export resource as ARM template (captures full configuration)
az group export --name "$RG" --resource-ids "$RESOURCE_ID" --output json > ~/azure-cost-analysis/backup-$RESOURCE_NAME-arm-template.json
```

---

## Post-Deletion Verification

After deletion, verify:

- [ ] Resource no longer appears in `az resource list --resource-group "$RG"`
- [ ] No error alerts triggered in monitoring
- [ ] Dependent applications still function correctly (esp. AKS pulls from ACR, apps resolving via private DNS, traffic through Front Door/CDN)
- [ ] No backup vault is left blocking RG deletion with orphaned protected items
- [ ] Cost reduction appears in Cost Management within 24-48 hours (confirm against ActualCost/AmortizedCost — the realized saving is the source of truth, the estimate was approximate)
- [ ] DNS entries cleaned up (public **and** private; no dangling records)
- [ ] IaC state updated (and IaC source changed for any rate-change optimization)
- [ ] Documentation updated (architecture diagrams, runbooks)

```bash
# Quick health check after deletion
# macOS:
az resource list --resource-group "$RG" --output table
az monitor activity-log list --resource-group "$RG" --start-time "$(date -u -v-1d +%Y-%m-%dT%H:%M:%SZ)" --query "[?status.value=='Failed']" --output table
# GNU/Linux equivalent for the start-time:
#   --start-time "$(date -u -d '1 day ago' +%Y-%m-%dT%H:%M:%SZ)"
```

---

## Related References

- [`resource-coverage-matrix.md`](resource-coverage-matrix.md) — enumerate → coverage-matrix → reconcile backbone; ensures no in-scope resource type is skipped before a deletion decision.
- [`commitment-discounts.md`](commitment-discounts.md) — reservation/savings-plan steady-state, scope, and flexibility analysis behind the commitment-purchase caution.
- [`networking-cost-analysis.md`](networking-cost-analysis.md) — gateway/firewall/PE/Front Door cost detail behind the networking cautions.
- [`ai-ml-integration-cost-analysis.md`](ai-ml-integration-cost-analysis.md) — Cognitive/OpenAI deployment and integration teardown ordering.
- [`finops-framework-and-tooling.md`](finops-framework-and-tooling.md) — Advisor, governance, guardrails, and the live Cost Management cost-truth methodology.
- [`pricing-reference.md`](pricing-reference.md) — offline pricing fallback only; the Retail Prices API is the live source of truth.
