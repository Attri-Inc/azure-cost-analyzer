# Azure Pricing Reference

> ## OFFLINE FALLBACK ONLY — NOT THE SOURCE OF TRUTH
>
> **This file is a static, offline fallback.** Every number below is an **approximate snapshot** (East US, Pay-As-You-Go, USD) and Azure pricing is regional and changes frequently. **Do NOT report these figures as authoritative.**
>
> The **primary cost sources**, in priority order, are:
> 1. **Actual billed cost** — the Cost Management Query API (`ActualCost` + `AmortizedCost`, api-version `2025-03-01`). This is ground truth for what the customer actually paid. See [finops-framework-and-tooling.md](finops-framework-and-tooling.md).
> 2. **Live unit rates** — the unauthenticated **Azure Retail Prices API** (`https://prices.azure.com/api/retail/prices`), using `api-version=2023-01-01-preview` to get Savings Plan and Reservation rows.
> 3. **This file** — only when both APIs are unreachable, to give a rough order-of-magnitude estimate that MUST be labeled "approximate, verify live".
>
> When you cite any number from this file in a report, label it **approximate** and point the reader to Cost Management (actual spend) and the Retail Prices API (unit rates). **Never invent a price.**
>
> ### Credit / sponsorship subscriptions — cost is never null
> On credit/sponsorship/free-trial/MSDN subscriptions, Cost Management commonly returns **`$0`** because credits cover spend — **`$0` billed ≠ free**. In that case the **list-price model is authoritative**: compute `usage quantity × current unit rate` from the live Retail Prices API; if the API has no match, **web-search today's price** and compute (cite URL + date); only as a last resort flag `manual — price unavailable`. See the **Cost Resolution Chain** in [finops-framework-and-tooling.md](finops-framework-and-tooling.md) §2b. Every resource must end with a cost **and** a basis (`billed` / `list (Retail API)` / `list (web)` / `manual`).
>
> **This table is decorative / offline-fallback only and is ALWAYS overridden** by (a) the **live Azure Retail Prices API** for unit rates and (b) **Cost Management `ActualCost`/`AmortizedCost`** for what was actually billed. If a number here disagrees with either live source, the live source wins — every time, no exceptions.

All prices below are **estimated monthly costs in USD**, based on **East US** region, **Pay-As-You-Go** pricing, snapshot ~February 2026 unless noted.

---

## Querying the Live Azure Retail Prices API (the correct way to price anything)

The Retail Prices API is **free, unauthenticated, and global**. Prefer it over every table in this file.

### Key facts

- Base URL: `https://prices.azure.com/api/retail/prices`
- **Use `api-version=2023-01-01-preview`** — only the preview version returns the inline `savingsPlan[]` array (1-year and 3-year `retailPrice`) and the full meter set. The stable `2023-01-01` omits savings-plan rows.
- **Filters are CASE-SENSITIVE** in the preview API: use `'Virtual Machines'`, not `'virtual machines'`.
- All `retailPrice`/`unitPrice` values are **USD**. Pass `currencyCode=` for other currencies — those are **reference estimates only**.
- **Pagination** via the `NextPageLink` field; 1000 records per page. Always follow `NextPageLink` to completion or you will miss SKUs.
- Add `&meterRegion='primary'` to limit to primary (billing) meters and cut noise.
- `priceType` values: `Consumption` | `Reservation` | `DevTestConsumption`.

### Filterable fields

`armRegionName`, `location`, `meterId`, `meterName`, `productId`, `skuId`, `productName`, `skuName`, `serviceName`, `serviceId`, `serviceFamily`, `priceType`, `armSkuName`.

### Response fields that matter

`retailPrice`, `unitPrice`, `unitOfMeasure`, `reservationTerm` (`1 Year` | `3 Years`), `savingsPlan[{term, retailPrice}]`, `isPrimaryMeterRegion`, `effectiveStartDate`, `armSkuName`, `productName`, `skuName`, `meterName`.

### Copy-paste: get Consumption + Reservation + Savings Plan rates for a VM SKU

```bash
# Standard placeholders used throughout this skill:
#   $RG     = resource group name
#   $SUB_ID = subscription ID
REGION="eastus"
ARM_SKU="Standard_D2s_v5"

# Single page (preview version returns savingsPlan[] inline)
curl -sG "https://prices.azure.com/api/retail/prices" \
  --data-urlencode 'api-version=2023-01-01-preview' \
  --data-urlencode "\$filter=armRegionName eq '${REGION}' and armSkuName eq '${ARM_SKU}' and serviceName eq 'Virtual Machines'" \
| jq -r '
  .Items[]
  | [.skuName, .meterName, .priceType, (.reservationTerm // "-"),
     .retailPrice, .unitOfMeasure,
     ((.savingsPlan // []) | map("\(.term)=\(.retailPrice)") | join(","))]
  | @tsv'
```

### Copy-paste: follow NextPageLink (full result set)

```bash
REGION="eastus"
URL="https://prices.azure.com/api/retail/prices?api-version=2023-01-01-preview&\$filter=$(python3 -c "import urllib.parse;print(urllib.parse.quote(\"armRegionName eq '${REGION}' and serviceName eq 'Virtual Machines'\"))")"

# Stream every page; emit one TSV row per meter (Consumption, Reservation, and savingsPlan inline)
while [ -n "$URL" ] && [ "$URL" != "null" ]; do
  PAGE="$(curl -s "$URL")"
  echo "$PAGE" | jq -r '
    .Items[]
    | [.armSkuName, .skuName, .priceType, (.reservationTerm // "-"),
       .retailPrice, .unitOfMeasure,
       ((.savingsPlan // []) | map("\(.term)=\(.retailPrice)") | join(";"))]
    | @tsv'
  URL="$(echo "$PAGE" | jq -r '.NextPageLink')"
done
```

### Copy-paste: just the 1-year / 3-year Reservation rows for a service

```bash
curl -sG "https://prices.azure.com/api/retail/prices" \
  --data-urlencode 'api-version=2023-01-01-preview' \
  --data-urlencode "\$filter=serviceName eq 'Virtual Machines' and armRegionName eq 'eastus' and priceType eq 'Reservation'" \
| jq -r '.Items[] | select(.armSkuName=="Standard_D2s_v5")
         | [.armSkuName, .reservationTerm, .retailPrice, .unitOfMeasure] | @tsv'
```

> **Reconciliation rule:** the Retail Prices API gives **list/effective unit rates**. To know what the customer *actually* paid (after reservations, savings plans, AHB, negotiated MCA/EA discounts), you MUST compare against `ActualCost`/`AmortizedCost` from Cost Management. List price ≠ effective cost. See [finops-framework-and-tooling.md](finops-framework-and-tooling.md) and [commitment-discounts.md](commitment-discounts.md).

---

## App Service Plans

| SKU | vCPU | RAM | Storage | Est. Monthly Cost |
|-----|------|-----|---------|-------------------|
| F1 (Free) | Shared | 1 GB | 1 GB | $0 |
| D1 (Shared) | Shared | 1 GB | 1 GB | ~$10 |
| B1 (Basic) | 1 | 1.75 GB | 10 GB | ~$13 |
| B2 (Basic) | 2 | 3.5 GB | 10 GB | ~$26 |
| B3 (Basic) | 4 | 7 GB | 10 GB | ~$52 |
| S1 (Standard) | 1 | 1.75 GB | 50 GB | ~$73 |
| S2 (Standard) | 2 | 3.5 GB | 50 GB | ~$146 |
| S3 (Standard) | 4 | 7 GB | 50 GB | ~$292 |
| P0v3 (Premium v3) | 1 | 4 GB | 250 GB | ~$115 |
| P1v3 (Premium v3) | 2 | 8 GB | 250 GB | ~$230 |
| P2v3 (Premium v3) | 4 | 16 GB | 250 GB | ~$460 |
| P3v3 (Premium v3) | 8 | 32 GB | 250 GB | ~$920 |
| I1v2 (Isolated v2) | 2 | 8 GB | 250 GB | ~$399 |

**Key notes**:
- Deployment slots are free on Basic and above, but each slot counts as an **additional instance** on the plan.
- Auto-scale-out adds cost per instance scaled out.
- Premium v3 / Isolated v2 figures above are the **generic (Windows-equivalent) rate** from the live Retail Prices API; **Linux Premium v3 is materially cheaper** (e.g. P1v3 Linux ~$113/mo vs ~$230/mo Windows). As a general rule **Linux plans run ~20% (and on Premium v3 up to ~50%) cheaper** than Windows — always confirm per-OS via the Retail Prices API.
- **Reserved Instance and Savings Plan pricing (up to ~55% off) are available ONLY on Premium v3 (P0v3/Pv3/Pmv3) and Isolated v2** — **not** on Basic/Standard. `P0v3` was repriced lower in 2024 as the entry Premium v3 SKU.
- An App Service Plan bills even with **zero apps** deployed.

---

## Azure Cache for Redis / Azure Managed Redis

### Standard Tiers

| SKU | Memory | Est. Monthly Cost |
|-----|--------|-------------------|
| Basic C0 | 250 MB | ~$16 |
| Basic C1 | 1 GB | ~$34 |
| Basic C2 | 2.5 GB | ~$68 |
| Basic C3 | 6 GB | ~$136 |
| Basic C4 | 13 GB | ~$232 |
| Basic C5 | 26 GB | ~$410 |
| Basic C6 | 53 GB | ~$820 |
| Standard C0 | 250 MB | ~$34 |
| Standard C1 | 1 GB | ~$68 |
| Standard C2 | 2.5 GB | ~$136 |
| Standard C3 | 6 GB | ~$270 |
| Premium P1 | 6 GB | ~$410 |
| Premium P2 | 13 GB | ~$820 |
| Premium P3 | 26 GB | ~$1,540 |
| Premium P4 | 53 GB | ~$3,080 |

### Enterprise Tiers

| SKU | Memory | Est. Monthly Cost |
|-----|--------|-------------------|
| Enterprise E5 | 1.6 GB | ~$270 |
| Enterprise E10 | 12 GB | ~$540 |
| Enterprise E20 | 25 GB | ~$1,025 |
| Enterprise E50 | 50 GB | ~$2,050 |
| Enterprise E100 | 100 GB | ~$4,100 |
| Enterprise Flash F300 | 384 GB | ~$3,500 |
| Enterprise Flash F700 | 715 GB | ~$6,500 |
| Enterprise Flash F1500 | 1.5 TB | ~$13,000 |

**Key notes**:
- Basic tier has no SLA and no replication (dev/test only).
- Standard tier includes replication (2 nodes).
- Premium adds clustering, VNet, persistence, geo-replication.
- Enterprise adds Redis Modules (RediSearch, RedisJSON, etc.); **Enterprise cannot scale DOWN** — oversizing is locked-in waste.
- Oversized caches are pure waste; size to working set + headroom.

---

## Storage Accounts

### Per-GB Monthly Costs (LRS baseline, redundancy multipliers below)

| Access Tier | LRS | GRS | RA-GRS | ZRS |
|-------------|-----|-----|--------|-----|
| Hot | $0.018/GB | $0.036/GB | $0.047/GB | $0.023/GB |
| Cool | $0.010/GB | $0.020/GB | $0.025/GB | $0.013/GB |
| Cold | $0.0045/GB | $0.009/GB | N/A | $0.006/GB |
| Archive | $0.00099/GB | $0.002/GB | N/A | N/A |

### Transaction Costs (per 10,000 operations, approximate)

| Operation | Hot | Cool | Cold | Archive |
|-----------|-----|------|------|---------|
| Write | $0.05 | $0.10 | $0.18 | $0.10 |
| Read | $0.004 | $0.01 | $0.10 | $5.00 |
| List/Create | $0.05 | $0.05 | $0.065 | $0.05 |

### Redundancy multipliers (rule of thumb)

| Redundancy | Approx. multiple of LRS | Notes |
|-----------|--------------------------|-------|
| LRS | 1.0x (baseline) | 3 copies, single zone |
| ZRS | ~1.25x | 3 copies across zones in one region |
| GRS | **~2x LRS** | LRS + async geo-secondary |
| GZRS | ~2.5x | ZRS + geo-secondary |
| RA-GRS | **~2.5x LRS** | GRS + read access to secondary |
| RA-GZRS | ~3x | GZRS + read access to secondary |

**Redundancy change rules**:
- **Removing geo-redundancy is free**: `GRS -> LRS` and `GZRS -> ZRS` have **no initial conversion charge**. This is one of the cheapest, fastest cost wins when geo-DR is not required.
- **Adding** geo-redundancy incurs a one-time **geo-replication egress** charge to seed the secondary.
- After `RA-GRS -> GRS/LRS` you are **still billed as RA-GRS for 30 more days**.
- **Archive tier is only supported on LRS / GRS / RA-GRS** (not ZRS/GZRS).

**Key notes**:
- Access/transaction costs **rise as the tier cools**; Archive *read* is ~$5–6.50 per 10k ops + per-GB retrieval. Always weigh storage savings against retrieval/transaction cost for the access pattern.
- **Early-deletion penalties** (prorated): Cool **30 days**, Cold **90 days**, Archive **180 days**. Soft-deleted blobs are not penalized until soft-delete retention expires.
- Archive **rehydration** takes up to **15 hours** and is billed as archived data until complete.
- Blob versioning, snapshots, and soft-delete all consume capacity at the **active (Hot/Cool) rate** — a common source of silent bloat.
- Passive feature fees: SFTP flat **~$0.30/hr**, encryption scopes, blob index tags.

> **Minimum-billable-object-size (NEW — flag this):** a **128 KiB minimum billable object size** applies to objects in **Cool / Cold / Archive**, effective **2026-07-01 for NEW accounts** and **2027-07-01 for ALL accounts**. Workloads with many tiny files will be billed as if each object is ≥128 KiB on cool tiers. **Pack small files before tiering** (or keep them Hot). See the Retirements section below.

See [pricing details for Data, Storage & Backup deep-dive in the matrix] — cross-link: [resource-coverage-matrix.md](resource-coverage-matrix.md).

---

## Virtual Machines (Common B/D Series, Linux)

| Size | vCPU | RAM | Est. Monthly Cost |
|------|------|-----|-------------------|
| B1s | 1 | 1 GB | ~$8 |
| B1ms | 1 | 2 GB | ~$15 |
| B2s | 2 | 4 GB | ~$30 |
| B2ms | 2 | 8 GB | ~$60 |
| B4ms | 4 | 16 GB | ~$121 |
| D2s v5 | 2 | 8 GB | ~$70 |
| D4s v5 | 4 | 16 GB | ~$140 |
| D8s v5 | 8 | 32 GB | ~$281 |
| D16s v5 | 16 | 64 GB | ~$562 |
| D2as v5 (AMD) | 2 | 8 GB | ~$63 |
| D4as v5 (AMD) | 4 | 16 GB | ~$126 |

**Key notes**:
- B-series are burstable (good for dev/test, low-utilization workloads); **B-series and promo SKUs are NOT Spot-eligible**.
- Windows VMs are ~40–100% more expensive than Linux (the delta is the Windows software fee — see Azure Hybrid Benefit).
- **Stopped (deallocated)** VMs stop compute charges but **still bill** managed OS/data disks, snapshots, and any static Public IPs. Merely "stopped" from inside the guest keeps billing compute — the allocation state must be **`Stopped (deallocated)`**.
- See commitment-discount tables below; confirm exact deltas live via the Retail Prices API.

### Ephemeral OS disks

- **Ephemeral OS disks cost $0 for OS-disk storage** — the OS disk lives on the VM's local SSD/temp/NVMe (already paid for in the VM price). Placement (Cache/Temp/NVMe) does not change cost.
- Trade-offs: **cannot stop-deallocate**, no snapshot/backup, no Azure Disk Encryption, no Site Recovery.
- Best for **stateless** VMs, VMSS, and **AKS node pools**.

---

## Commitment Discounts — savings-range tables

> **These are illustrative ranges only.** The exact delta depends on SKU, region, term, and payment option. **Confirm live** with `priceType eq 'Reservation'` and the inline `savingsPlan[]` array from the Retail Prices API (`api-version=2023-01-01-preview`), then validate realized savings against `AmortizedCost`. Deep playbook: [commitment-discounts.md](commitment-discounts.md).

### Reserved Instances (RI)

| Term | Typical VM discount vs PAYG | Notes |
|------|------------------------------|-------|
| 1 Year | ~up to 40–65% (commonly ~35%) | Region + SKU/family + term locked |
| 3 Years | ~up to 55–72% (commonly ~55%) | Deepest discount; longest lock-in |

- **Instance Size Flexibility** ("On") lets one RI cover multiple sizes in a family but yields ~2–3% less discount than a size-locked RI.
- **RIs apply BEFORE Savings Plans** in the discount-matching order.
- Reserved capacity is available across many services (VMs, SQL DB/MI, Cosmos, PostgreSQL/MySQL, Synapse, Storage, Backup, App Service Pv3/Iv2, NetApp, etc.).
- **Under-utilization waste threshold:** flag a reservation / savings plan whose utilization falls **below 80%** (the default trigger — sustained idle commitment is paid-for-but-unused capacity); use **90%** only as a stricter, optional bar. Always confirm realized utilization from the reservation utilization report / `AmortizedCost`, not list price.

### Azure Savings Plans for Compute

| Term | Typical discount vs PAYG | Notes |
|------|---------------------------|-------|
| 1 Year | ~up to 65% (lower depth than equivalent RI; several 2025 analyses cite ~30%) | Fully flexible across VM family, size, region, OS |
| 3 Years | ~slightly higher than 1yr | Commit to fixed $/hour; usage beyond commitment bills at PAYG |

- Best for spend that **shifts week to week** — flexibility beats RI depth.
- Savings-plan recommendations use the **lower of the 3-day and 30-day** usage simulation to avoid overcommitment.

### Azure Hybrid Benefit (AHB)

| Workload | Approx. savings | Detection signal |
|----------|-----------------|------------------|
| Windows Server VMs | ~36–49% (drops the Windows software fee) | `licenseType` empty on a Windows VM = paying full PAYG Windows |
| SQL Server (VM / PaaS) | ~avg 29% (GP/BC only on SQL DB/MI) | License-included vs AHB on the SQL resource |
| RHEL / SLES (BYOS) | up to ~76% **combined with a 3yr RI** (D2s v5 East US example, Sep 2024) | `licenseType` `RHEL_*` / `SLES_*` (non-BYOS) = paying PAYG Linux software |
| Windows + RI stacked | up to ~85% | Reservation + AHB stack |

### Spot VMs

| Mechanism | Approx. savings | Notes |
|-----------|-----------------|-------|
| Spot VM | up to **~90%** below PAYG, **capped at the standard PAYG price** | 30-second eviction notice via Scheduled Events; separate quota pool; no SLA |

- `--max-price -1` means **never evicted for price** (only for capacity).
- B-series and promo SKUs are **not** Spot-eligible.
- Deallocated Spot VMs still bill their disks.

---

## Managed Disks

| Type | Size | Est. Monthly Cost |
|------|------|-------------------|
| Standard HDD S4 | 32 GB | ~$1.54 |
| Standard HDD S6 | 64 GB | ~$3.07 |
| Standard HDD S10 | 128 GB | ~$6.14 |
| Standard SSD E4 | 32 GB | ~$2.40 |
| Standard SSD E6 | 64 GB | ~$4.80 |
| Standard SSD E10 | 128 GB | ~$9.60 |
| Premium SSD P4 | 32 GB | ~$5.28 |
| Premium SSD P6 | 64 GB | ~$10.21 |
| Premium SSD P10 | 128 GB | ~$19.71 |
| Premium SSD P15 | 256 GB | ~$38.07 |
| Premium SSD P20 | 512 GB | ~$73.22 |

**Key notes**:
- Premium/Standard SSD/HDD bill on **provisioned size rounded UP to the next tier** (P/E/S tier), **not used size**.
- **Premium SSD v2 (PSSDv2) & Ultra** bill differently: per-GiB **capacity** + provisioned **IOPS** (above free baseline) + provisioned **throughput**. PSSDv2 free baseline: **3,000 IOPS and 125 MB/s**. PSSDv2 **cannot be an OS disk** and is unsupported in Compute Gallery.
- **PSSDv2 is typically ~15–30% cheaper** than equivalent Premium SSD v1 (savings shrink at larger sizes — e.g. ~18% at 1 TB, ~14% at 2 TB in one analysis; treat as **approximate**, verify per size/region via the Retail Prices API).
- **Unattached (orphaned) disks are billed at full rate.** Empty, never-written disks incur no storage charge until first write.
- **Shared disks** add a per-VM charge (Premium/Standard).
- **On-demand bursting** on Premium SSD adds a flat hourly burst-enablement fee + per-transaction burst charges.
- LRS vs ZRS multiplier applies.

> **Standard HDD retirement: 1 September 2026.** Flag any Standard HDD managed disk as a migration item (target: Standard SSD or Premium SSD v2). See Retirements section.

### Snapshots

- Billed on **USED data size**, not provisioned.
- **Incremental snapshots** only store the delta since the last snapshot and are stored on **Standard HDD** — far cheaper than full snapshots. Prefer incremental.
- LRS or ZRS (same price). Stale snapshot chains accumulate silently — audit them.

---

## Azure SQL Database

### DTU Model

| Tier | DTUs | Storage | Est. Monthly Cost |
|------|------|---------|-------------------|
| Basic | 5 | 2 GB | ~$5 |
| Standard S0 | 10 | 250 GB | ~$15 |
| Standard S1 | 20 | 250 GB | ~$30 |
| Standard S2 | 50 | 250 GB | ~$75 |
| Standard S3 | 100 | 250 GB | ~$150 |

### vCore Model (General Purpose, Provisioned)

| vCores | RAM | Est. Monthly Cost |
|--------|-----|-------------------|
| 2 | 10.2 GB | ~$370 |
| 4 | 20.4 GB | ~$740 |
| 8 | 40.8 GB | ~$1,480 |

### Serverless (General Purpose)

| vCores | Min vCores | Est. Monthly Cost |
|--------|-----------|-------------------|
| 2 | 0.5 | ~$93–370 (usage-based) |
| 4 | 0.5 | ~$93–740 (usage-based) |

**Key notes**:
- **Business Critical ≈ 2.7x General Purpose** (3 replicas).
- Serverless **auto-pause minimum delay is now 15 minutes** (GP tier only; not Hyperscale); paused = no compute charge, storage still billed.
- Reserved capacity covers **GP/BC/Hyperscale (NOT serverless)**: ~35% (1yr) / ~55% (3yr). **AHB (GP/BC only) stacks with reservation up to ~80%.**
- **Backup storage** (simplified pricing since 1 Nov 2024): PITR from ~$0.10/GB-mo (LRS/ZRS), LTR from ~$0.05/GB-mo (RA-GRS/RA-GZRS). Free PITR backup space equals provisioned data size; only excess is billed.

---

## Azure SQL Managed Instance

- vCore compute billed 24x7 by tier; **Business Critical ≈ 2.7x General Purpose**.
- Reserved storage included, then overage billed.
- Backup storage by redundancy (LRS/ZRS/GRS/GZRS), simplified pricing since Nov 2024.
- License-included vs **AHB**; instance pools for small workloads.

---

## PostgreSQL / MySQL Flexible Server

| Tier | vCores | RAM | Est. Monthly Cost |
|------|--------|-----|-------------------|
| Burstable B1ms | 1 | 2 GB | ~$13 |
| Burstable B2s | 2 | 4 GB | ~$26 |
| GP D2s_v3 | 2 | 8 GB | ~$125 |
| GP D4s_v3 | 4 | 16 GB | ~$250 |
| GP D8s_v3 | 8 | 32 GB | ~$500 |
| BC/MO E2s_v3 | 2 | 16 GB | ~$250 |

Storage: ~$0.115/GB/month (up to 16 TB).

**Key notes**:
- **Stopped servers bill storage only** (compute free while stopped; auto-restarts briefly for monthly maintenance).
- **Zone-redundant HA bills BOTH replicas (~2x compute + storage).**
- Reserved capacity up to **~47% (1yr) / ~64% (3yr)**.
- PostgreSQL **storage autogrow on Premium SSD DOUBLES storage size (and cost)** on each grow — watch for runaway storage.

---

## Cosmos DB

**Key notes (backup tiers and throughput modes)**:
- **Continuous backup: 7-day tier is FREE.** 30-day tier = **$0.20/GB × data size × number of regions per month**.
- **Periodic backup:** first 2 copies free; extras charged by region.
- Throughput: provisioned RU/s billed hourly even if idle; **autoscale** scales down to ~10% of peak floor (~50% of peak typical); **serverless** is per-RU consumed but **single-region only and cannot add regions later**.
- **Multi-region write multiplies write RU cost.**
- Free tier = **400 RU/s + 5 GB** per account (one per subscription).

---

## Azure Files (provisioned v2)

Provisioned v2 bills **three axes SEPARATELY, regardless of usage** (approximate, verify live):

| Axis | Approx. rate |
|------|--------------|
| Provisioned storage | ~$0.000137 / GiB-hr |
| Provisioned IOPS | ~$0.000037 / IOPS-hr |
| Provisioned throughput | ~$0.000054 / MiBps-hr |

**Key notes**:
- Over-provisioning **any** axis is the waste — right-size each independently.
- Provisioned amounts can be **decreased only 24h after the last increase**.
- Credit-based IOPS **bursting up to 3x for up to 1 hour**.
- Snapshots and soft-delete add capacity cost.

---

## Azure NetApp Files

Billed on **PROVISIONED capacity-pool GiB-hours (not used)** by service level:

| Service level | Throughput per TiB | Relative cost |
|---------------|--------------------|---------------|
| Standard | ~16 MiB/s | lowest |
| Premium | ~64 MiB/s | mid |
| Ultra | ~128 MiB/s | highest |

**Key notes (approximate, verify live)**:
- **Empty capacity-pool headroom is pure waste** — pools bill provisioned GiB, not used.
- **Cool access** offloads inactive blocks at roughly **60% lower per-GiB** (example: hot ~$0.000202 vs cool ~$0.000082/GiB-hr); cold data is often >50% of capacity.
- **Reservations** available in **100 TiB / 1 PiB** units for Standard/Premium/Ultra (not Flexible).

---

## Recovery Services Vault & Backup Vault (Azure Backup)

**Key notes**:
- **Per-protected-instance fee scales by source data size** (e.g. `<10 GB` = 10%, `100 GB–1 TB` = 60% of the full instance price).
- Backup **storage** defaults to **GRS** — over-replication is common waste; switch to LRS/ZRS where geo-DR is unneeded.
- **Soft-delete adds 14 days retention at NO cost.**
- **Vaulted-backup write transactions:** ~$0.057 (LRS) / $0.071 (ZRS) / $0.113 (GRS) per 10k.
- **Backup Storage reserved capacity** available in **100 TB / 1 PB** blocks (1yr/3yr).
- Backup Vault (Disks/Blobs/PostgreSQL/AKS): protected-instance fee scaled by protected data size + vault-tier storage by redundancy + write transactions; operational disk-backup snapshots (incremental) live in your RG.
- **Orphaned recovery points** after a VM/resource deletion keep billing — audit retained items.

---

## Networking — Premium services (approximate; verify live)

> Deep playbook with KQL/az detection and orphan cleanup: [networking-cost-analysis.md](networking-cost-analysis.md). All figures East US, illustrative.

| Service | SKU / tier | Approx. cost | Notes |
|---------|-----------|--------------|-------|
| **Public IP (Standard, static)** | Standard | ~$0.005/hr (~$3.65/mo) | **Idle/unassociated billed at a HIGHER hourly rate** than associated. Global/anycast ~$0.01/hr. |
| **Public IP Prefix** | Standard | ~$0.006 / IP / hr | Billed per IP in the prefix whether used or not. |
| **Standard Load Balancer** | Standard | first 5 rules $0.025/hr; +$0.01/hr each extra rule; +$0.005/GB processed | Inbound NAT rules are **free** and don't count toward rule total. |
| **Application Gateway Standard_v2** | v2 | ~$0.246/hr (~$179.58/mo) + ~$0.008/CU-hr | Min instance reserves **10 CU/instance** billed even at 0 traffic; autoscale `min=0` bills only consumed CUs. |
| **Application Gateway WAF_v2** | v2 | ~$0.443/hr (~$323.39/mo) + ~$0.0144/CU-hr | WAF policy/rules included free. With **DDoS Network Protection** enabled, WAF_v2 bills at the lower Standard_v2 rate. 1 CU = max(2,500 conns, 1 GB/hr, 1 compute unit). |
| **Front Door Standard** | Std | **$35/mo base** per profile | + per-10k requests (~$0.009), edge egress (8 zones), edge-to-origin egress (~$0.02/GB). Routing rules, first 100 custom domains, inbound transfer, WAF custom rules **free**. |
| **Front Door Premium** | Premium | **$330/mo base** per profile | + per-10k requests (~$0.015 first 250M NA/EU). Managed WAF rules + Private Link **Premium-only and free there**. |
| **Front Door (classic)** | legacy | $0.03/hr first 5 routing rules + $0.012/hr each extra + per-WAF fees | **Retires 31 Mar 2027.** |
| **Azure Firewall Basic** | Basic | lower fixed, higher per-GB | Aimed at SMB. |
| **Azure Firewall Standard** | Standard | ~$1.25/hr (~$912/mo) fixed + ~$0.016/GB processed | Partial hour billed as full hour. **No `deallocate`/`allocate` CLI verb exists** — to STOP (deallocate) the fixed charge, remove the IP configuration (`az network firewall ip-config delete`) then `az network firewall update`; to START, re-add the ip-config and update again. See [safety-checklist.md](safety-checklist.md). |
| **Azure Firewall Premium** | Premium | ~$2.496/hr (~$1,822/mo) fixed + ~$0.016/GB processed | Premium without TLS inspection/IDPS wastes the premium delta. |
| **NAT Gateway** | Standard | ~$0.045/hr (~$32.40/mo) + ~$0.045/GB processed | Billed even with no subnet/PIP attached. Recommended explicit-outbound path after default-outbound-access retirement. |
| **Private Endpoint** | — | ~$0.01/hr (~$7.30/mo) each + ~$0.01/GB tiered processing | Intra-VNet traffic free; only PE processing charged. Proliferates (one per PaaS resource). |
| **Private DNS zone** | — | ~$0.50/zone/mo + ~$0.40/M queries | DNS security policy rules ~$0.60/M queries. |
| **Public DNS zone** | — | ~$0.50/zone/mo (first 25) + per-M-query fees | |
| **DDoS Network Protection** | Network | **~$2,944/mo** (covers up to 100 public IPs) + ~$29.50/extra IP | Tenant-wide, shareable across subs/VNets. Also grants the AppGw WAF_v2-at-Standard discount. |
| **DDoS IP Protection** | IP | ~$199 / IP / mo | **Break-even with Network plan ~15 protected IPs.** |
| **Traffic Manager** | — | per-M DNS queries (tiered, discount >1B/mo) + per monitored endpoint/mo (Azure vs external differ) + optional fast health-check (~$1 Azure / $2 external per endpoint/mo) | Routing method does **not** change price. |

### Bastion SKUs

| SKU | Approx. cost | Notes |
|-----|--------------|-------|
| Developer | **free** | |
| Basic | ~$0.19/hr (~$139/mo) | |
| Standard | ~$0.29/hr (~$212/mo) | additional scale instances ~$0.14/hr each |
| Premium | higher than Standard | |

- Billed **continuously regardless of sessions**. Outbound data: first 5 GB/mo free, then tiered. SKU **downgrade requires delete + recreate**.

### VPN / ExpressRoute Gateways

| Gateway | Approx. cost | Notes |
|---------|--------------|-------|
| VPN VpnGw1 | ~$0.19/hr (~$139/mo) | + $0.015/hr per S2S tunnel (tunnels 11–30), ~$0.01/hr per P2S beyond included, + outbound data |
| VPN VpnGw2 | ~$0.49/hr (~$358/mo) | scales up to VpnGw5 |
| ExpressRoute Gateway | hourly by SKU | **Billed separately from the circuit** — deleting the circuit but keeping the gateway still bills. |
| ExpressRoute Circuit | fixed monthly port/circuit fee by SKU (Local = Unlimited-data only; Standard / Premium add-on) + metered outbound per-GB (zero on Unlimited) | Ingress free except Global Reach (per-GB both ways). ExpressRoute Direct = monthly port fee. |

> **VPN Gateway retirement:** Non-AZ `VpnGw1`–`VpnGw5` SKUs **cannot be created after 1 Nov 2025** and **retire Sep 2026**; AZ SKUs received a price reduction effective 1 Jan 2025. Migrate to AZ SKUs.

### Data transfer / bandwidth (approximate)

| Path | Approx. rate |
|------|--------------|
| Internet egress, first 100 GB/mo (tenant-wide) | free |
| Intra-continental egress | ~$0.02/GB |
| Inter-continental egress | ~$0.05/GB (tiered down at volume) |
| Same-AZ | free |
| Cross-AZ | ~$0.01/GB |
| VNet peering | billed **ingress AND egress at BOTH ends** (regional cheaper; global rated by zone) |

- NAT Gateway, Azure Firewall, Private Endpoint, Load Balancer, and Bastion all add their **own per-GB processing ON TOP of** bandwidth.

---

## Containers, Serverless & Functions

### AKS control-plane tiers

| Tier | Cluster mgmt fee | SLA | When |
|------|------------------|-----|------|
| Free | **$0** | best-effort, **no SLA** | <10 nodes recommended (supports up to 1,000) |
| Standard | paid per-cluster mgmt fee | **99.95%** with AZ / 99.9% without (Uptime SLA **included**) | production |
| Premium | Standard fee **+ Long Term Support surcharge** | as Standard | only for 24-month LTS / regulated maintenance |

- **Node VMs are billed separately and are the dominant cost.** Confirm exact $/hr at the live pricing page / Retail Prices API. Use Spot node pools, `min_count=0` autoscaling, and ephemeral OS disks.

### Container Apps (Consumption)

- **Free grants per subscription per calendar month:** 180,000 vCPU-seconds, 360,000 GiB-seconds, 2,000,000 HTTP requests.
- **Scale to zero = $0.** Replicas at `minReplicas` bill at a **reduced IDLE rate** only when truly idle (<0.01 vCPU, <1000 B/s network, no HTTP, all containers started) — otherwise the **active rate**.
- **Dedicated plan** adds a fixed management fee (also triggered by **private endpoints / planned maintenance** even on Consumption) and **cannot scale to zero**.
- Approx active rates: ~$0.000024/vCPU-sec + ~$0.000003/GiB-sec (verify live).

### Azure Functions hosting plans

| Plan | Free grant | Idle behavior |
|------|-----------|---------------|
| Consumption | 1M executions + 400,000 GB-s/mo | scales to zero |
| **Flex Consumption** (recommended default, 2025) | 250,000 executions + 100,000 GB-s/mo | scale-to-zero **plus** optional always-ready instances (billed for provisioned memory while idle) |
| Premium | none | requires **≥1 always-allocated instance 24x7** (no execution charge; billed vCPU-s + GB-s) |
| Dedicated | n/a | runs on an App Service Plan (effectively free if the plan already exists) |

### Azure Container Instances (ACI)

- Per-second **vCPU + memory (+ GPU)** for the life of the container group; **no scale-to-zero**; billed while running regardless of utilization.

### Azure Batch

- **No surcharge for the Batch service** — you pay only for pool VMs (dedicated or Spot), storage, networking. Idle pools still bill VM hours.
- **Retirement: Batch low-priority VMs were retired 30 September 2025** — migrate pools to **Spot VMs**.

---

## Azure Container Registry (ACR)

| Tier | Approx. cost | Included storage |
|------|--------------|------------------|
| Basic | ~$5/mo (~$0.167/day) | 10 GiB |
| Standard | ~$20/mo | 100 GiB |
| Premium | ~$50/mo | 500 GiB |

**Key notes**:
- Additional storage billed per-GB daily (Basic overage ~$0.003/GB/day ≈ ~$0.09/GB/mo).
- **Geo-replication is Premium-only** and adds a per-region SKU charge **plus** multiplies storage.
- **Untagged-manifest retention policy is Premium-only**; Basic/Standard must use `acr purge` via ACR Tasks.
- ACR Tasks build minutes and pull egress add cost.

---

## API Management (APIM)

| Tier | Approx. cost | Notes |
|------|--------------|-------|
| Developer (classic) | ~$48/mo | **no SLA** (dev/test only) |
| Basic v2 | ~$150/mo | |
| Standard v2 | ~$700 / unit / mo (+~$500 / additional unit) | |
| Premium v2 | ~$2,800 / unit / mo | multi-region / self-hosted gateways multiply cost |
| Consumption | per-call | serverless |

- Self-hosted gateways: production requires Premium; single-node eval in Developer.

---

## Messaging & Integration

### Service Bus

| Tier | Approx. cost |
|------|--------------|
| Basic | ~$0.05 / M operations |
| Standard | base (~$10/mo) + ~$0.80 / M operations |
| Premium | ~$670+ / messaging-unit / mo (1/2/4/8/16 MU), operations included |

### Event Hubs

- Billed **per throughput unit** (1 TU = 1 MB/s ingress / 2 MB/s egress, up to ~1,000 events/s).
- **Auto-Inflate** scales TUs at no extra feature cost.
- **Capture** adds a charge per purchased TU.
- Premium/Dedicated use capacity units. Over-provisioned static TUs are common waste.

### Event Grid

- Basic ~$0.60 / M operations (first 100k/mo free), charged per 64 KB unit.
- Namespace (MQTT/pull) operations ~$0.48/M + pre-purchased throughput units.

### Logic Apps

- **Consumption:** per-action (built-in ~$0.000025, standard connector ~$0.000125, enterprise connector ~$0.001); first ~4,000 actions/mo free.
- **Standard:** runs on a Workflow Standard / App Service plan billed by **vCPU-hour (~$0.192/vCPU-hr ≈ ~$140/vCPU/mo) 24x7** regardless of executions. Rough break-even with Consumption ~1.5–2M actions/mo.

---

## Observability & Security

### Log Analytics / Azure Monitor Logs

| Component | Approx. cost |
|-----------|--------------|
| Analytics-plan ingestion (PAYG) | ~$2.30/GB (the older ~$2.76/GB figure is region-specific — confirm per region via the [Azure Monitor pricing page](https://azure.microsoft.com/pricing/details/monitor/)) |
| Commitment tiers | save **~15% at 100 GB/day**, rising toward **~30% at higher tiers** (e.g. ~20% at 200 GB/day, ~30% at 500 GB/day) |
| Basic Logs ingestion | ~$0.65/GB + ~$0.006/GB scanned on query |
| Auxiliary Logs (GA 1 Apr 2025) | ~$0.05/GB ingest (region-dependent; ~$0.15/GB in some regions) + ~$0.02/GB/mo long-term retention |
| Interactive retention beyond free 31 days | ~$0.10/GB/mo |
| Free tier (Log Analytics) | 5 GB/day free (first workspace) |
| Free tier (App Insights) | 1 GB/month free ingestion |

**Key notes**:
- Billed record size **excludes 7 standard columns** and averages ~25% smaller than raw JSON (up to 50% for small events).
- **Free-to-ingest tables:** AzureActivity, Heartbeat, Usage, Operation.
- Route noisy/verbose tables to **Basic** or **Auxiliary** logs.
- Sampling in App Insights dramatically cuts ingestion. Daily cap prevents bill shock but can drop data if exceeded.

### Microsoft Sentinel

- Enabling Sentinel makes **ALL billable workspace data subject to Sentinel Analysis charges ON TOP of** Log Analytics ingestion.
- Free trial = first 10 GB/day for 31 days. Commitment/simplified tiers from 100 GB/day unify the LA + Sentinel meters.
- Free data: AzureActivity, Office 365 (SharePoint/Exchange/Teams), Defender XDR/Defender-product security **ALERTS** (raw logs still paid), SentinelHealth. Defender for Servers grants 500 MB/server/day against specific security tables.
- **Co-locating operational data with security data needlessly incurs Sentinel charges** — separate workspaces.
- **Hard retirement: Sentinel leaves the Azure portal after 31 Mar 2027** (Defender portal only).

### Azure Monitor Alerts

- Metric alerts ~$0.10 per monitored time-series/month (first 10 free).
- Log/scheduled-query alerts ~$0.50 first time-series + ~$0.05 per additional dimension/month (scaled by evaluation frequency); simple log-search alerts ~$3 each.
- **Activity-log, Service Health, and Resource Health alerts are FREE.** Notifications billed separately by type/volume.

### Key Vault & Managed HSM

- Vault operations ~$0.03/10k transactions (Standard & Premium).
- Premium **HSM-protected keys** ~$1/key/mo (RSA-2048; advanced keys tiered) + ~$0.15/10k HSM ops, **charged only if the key was used in the last 30 days**.
- Certificate renewals ~$3 each.
- **Managed HSM is cluster-priced** (Standard B1 ~$4.80/hr ≈ ~$3,500/mo) whether used or not.

---

## AI / ML & Analytics

> Deep playbook: [ai-ml-integration-cost-analysis.md](ai-ml-integration-cost-analysis.md).

### Azure OpenAI / Foundry & Cognitive Services

- **PAYG** (`GlobalStandard`/`DataZoneStandard`) bills **per token** and scales to zero.
- **Provisioned** (`ProvisionedManaged`/`GlobalProvisionedManaged`) bills **hourly per PTU regardless of usage** — e.g. GPT-4o **monthly reservation ~$260/PTU/mo** (25 PTU = ~$6,500/mo). A **1-yr PTU reservation ≈ 70% off on-demand and ~15% off monthly**.
- **Cognitive Services commitment tiers** (Speech/Vision/Translator — e.g. Speech 2,000 / 10,000 / 50,000 hrs/mo) bill the **committed amount even if underused**.
- Stale/idle provisioned deployments = pure waste.

### Azure AI Search

- Billed by **search units = replicas × partitions** on the tier (Basic / S1 / S2 / S3, Storage-Optimized L1/L2), **hourly whether queried or not**.
- Semantic ranker free for first 1,000 requests/mo, then charged.
- Serverless billing expected late 2026. Over-provisioned replicas/partitions and idle dev services are common waste.

### Azure SignalR / Web PubSub

- Billed **per unit/day** (each unit = concurrent-connection + daily-message allotment).
- Free tier ~20 connections. Premium (auto-scale/AZ/rate-limit) where Standard suffices is avoidable cost.

### Synapse Analytics

- **Dedicated SQL pool** billed by **DWU while Online** (DW100c ~$1,100/mo, DW1000c ~$11,000/mo) — **pausing stops compute billing**. Un-paused pools off-hours are the dominant waste.
- **Serverless SQL** ~$5/TB processed (10 MB min/query).
- **Spark pools** per vCore-hour with auto-pause. Reserved capacity up to ~65% off dedicated.

### Azure Databricks (Premium tier, DBU only — VM/storage billed separately)

| Workload | Approx. DBU rate |
|----------|------------------|
| All-purpose | ~$0.55 / DBU-hr |
| Jobs | ~$0.30 / DBU-hr |
| Jobs-light | ~$0.22 / DBU-hr |
| Serverless SQL | ~$0.70 / DBU-hr |
| SQL Pro | ~$0.55 / DBU-hr |

- **Dual billing:** DBUs **PLUS** the underlying Azure VM/storage. Totals are routinely under-estimated **50–200%** when only DBUs are budgeted.
- Pre-purchased **DBCU up to ~37% off** (1/3-yr).
- All-purpose clusters without auto-termination, and interactive compute used for scheduled jobs, are the big leaks.

### Azure Machine Learning

- **Compute instances** bill while running even if idle, plus ~$0.33/day load balancer each.
- **Compute clusters with `min_nodes=0` cost $0 when idle**; `min_nodes>0` never scales to zero.
- Use low-priority/Spot for batch; Reserved VM Instances up to 72% off.
- **Failed online-endpoint deployments keep billing VMs** — clean them up.

### Data Factory

- Activity-run orchestration + copy **DIU-hours** + Mapping Data Flow **vCore-hours (min 8 vCores)** + read/write ($0.50/50k entities) + monitoring ($0.25/50k records).
- **Azure-SSIS IR billed hourly by node size/count while running — STOP it to halt billing.** Idle SSIS IR and oversized data-flow clusters are key waste.

---

## Other Common Resources

| Resource | Est. Monthly Cost |
|----------|-------------------|
| Public IP (Standard, Static) | ~$3.65 (idle/unassociated billed higher) |
| Standard Load Balancer | ~$18 + rules (~$7.30/rule) + $0.005/GB |
| Application Gateway Standard_v2 | ~$180 + capacity units |
| Application Gateway WAF_v2 | ~$323 + capacity units |
| NAT Gateway | ~$32 + $0.045/GB processed |
| VPN Gateway (VpnGw1) | ~$140 |
| VPN Gateway (VpnGw2) | ~$358 |
| Azure Firewall (Standard) | ~$912 + $0.016/GB |
| Azure Firewall (Premium) | ~$1,822 + $0.016/GB |
| Front Door Standard (base) | ~$35 |
| Front Door Premium (base) | ~$330 |
| Bastion (Standard) | ~$212 |
| DDoS Network Protection | ~$2,944 (covers 100 IPs) |
| ExpressRoute Gateway | hourly by SKU (separate from circuit) |
| Private Endpoint | ~$7.30 + $0.01/GB processed |
| Private DNS Zone | ~$0.50/zone + $0.40/million queries |
| Key Vault (Standard) | $0.03/10K operations |
| Container Apps (Consumption) | ~$0.000024/vCPU-sec + ~$0.000003/GiB-sec |
| ACR Basic / Standard / Premium | ~$5 / ~$20 / ~$50 |
| APIM Developer / Std v2 / Premium v2 | ~$48 / ~$700 / ~$2,800 |

> **Note on Basic SKU public IP:** Basic SKU public IP addresses **retired 30 September 2025** (no new Basic IPs after 31 March 2025; no SLA after retirement). The old "Public IP (Basic, Static) ~$2.63" row has been removed — **migrate any Basic IP to Standard.**

---

## Retirements & Deadlines (flag these in every report)

| Item | Deadline | Action |
|------|----------|--------|
| **Basic SKU Public IP** | Retired **30 Sep 2025** (no new creates after 31 Mar 2025) | Migrate to Standard SKU |
| **Basic Load Balancer** | Retired **30 Sep 2025** | Migrate to Standard LB |
| **Batch low-priority VMs** | Retired **30 Sep 2025** | Migrate pools to Spot VMs |
| **Non-AZ VPN Gateway SKUs (VpnGw1–5)** | No creates after **1 Nov 2025**; retire **Sep 2026** | Migrate to AZ SKUs |
| **Standard HDD managed disks** | Retire **1 Sep 2026** | Migrate to Standard SSD / Premium SSD v2 |
| **Application Gateway v1** | Retired **28 Apr 2026** (resources stopped/deleted) | Migrate to v2 |
| **Classic Front Door** | Retires **31 Mar 2027** | Migrate to Front Door Std/Premium |
| **Classic CDN (Standard from Microsoft)** | Retires **30 Sep 2027** (no new onboarding / managed certs after 15 Aug 2025) | Migrate to Front Door |
| **Microsoft Sentinel in Azure portal** | After **31 Mar 2027** (Defender portal only) | Transition to Defender portal |
| **Classic Application Insights (non-workspace)** | Retired **29 Feb 2024** (auto-migrated from Apr 2025) | Already workspace-based; verify |
| **Min-billable-object-size 128 KiB (Cool/Cold/Archive)** | **2026-07-01** new accounts / **2027-07-01** all accounts | Pack small files before tiering |

> Advisor explicitly **excludes classic VMs** from reservation recommendations — avoid new long-term commitments on legacy/classic services.

---

## Minimum-Billable-Object-Size Note (detail)

A **128 KiB minimum billable object size** applies to objects stored in **Cool, Cold, and Archive** access tiers:

- **NEW storage accounts: effective 2026-07-01.**
- **ALL accounts: effective 2027-07-01.**

Any object smaller than 128 KiB on those tiers is billed **as if it were 128 KiB**. Workloads with millions of tiny files (logs, thumbnails, telemetry fragments) can see their cool-tier capacity bill multiply. Mitigations:

- **Pack** small files into larger blobs/archives before tiering.
- Keep small, hot-accessed objects on the **Hot** tier (the minimum does not apply there).
- Audit accounts with high object count and low average object size (`< 128 KiB`) and flag them.

---

## Date helpers for look-back windows (cross-platform)

Cost Management / Carbon Optimization queries often need a relative start date. macOS `date` and GNU/Linux `date` differ:

```bash
# 30 days ago (start of a look-back window), YYYY-MM-DD
# macOS (BSD date):
START=$(date -v-30d +%Y-%m-%d)
# GNU/Linux (coreutils date):
START=$(date -d '30 days ago' +%Y-%m-%d)

END=$(date +%Y-%m-%d)
echo "Window: $START -> $END"
```

```bash
# First day of last month (common for amortized monthly reports)
# macOS:
LAST_MONTH_START=$(date -v1d -v-1m +%Y-%m-01)
# GNU/Linux:
LAST_MONTH_START=$(date -d "$(date +%Y-%m-01) -1 month" +%Y-%m-01)
```

---

## Cost Optimization Quick Wins

1. **Apply commitment discounts on steady-state usage** — Reserved Instances (~35% 1yr / ~55% 3yr typical) and Azure Savings Plans for Compute (flexible, lower depth). Confirm a stable 24x7 baseline in Cost Management first, then verify exact deltas via the Retail Prices API. See [commitment-discounts.md](commitment-discounts.md).
2. **Azure Hybrid Benefit (AHB)** — drop the Windows/SQL/RHEL/SLES license premium (~36–49% Windows, ~29% SQL, up to ~76–85% stacked with a 3yr RI). Detect via empty/`RHEL_*`/`SLES_*` `licenseType`.
3. **Right-size underutilized VMs** — CPU < 5% average = downsize candidate.
4. **Delete orphaned resources** — unattached disks, unassociated Standard Public IPs, empty App Service Plans, stale snapshots, orphaned NICs/NSGs/route tables.
5. **Clean up networking orphans & idle gateways** — empty Load Balancer / App Gateway / NAT GW / VPN GW billed at full rate; DDoS plans (~$2,944/mo) with no VNets; orphaned Front Door WAF policies; disconnected Private Endpoints; ExpressRoute gateways kept after the circuit is gone. See [networking-cost-analysis.md](networking-cost-analysis.md).
6. **Scale to zero** — Container Apps Consumption, Functions Consumption/Flex, AKS node pools (`min_count=0`), Azure ML compute clusters (`min_nodes=0`), serverless SQL auto-pause (15-min min). Move bursty workloads off always-on plans.
7. **Eliminate AI/ML idle compute** — stop idle Azure ML compute instances, delete FAILED online-endpoint deployments, drop stale OpenAI **Provisioned (PTU)** deployments back to PAYG, right-size AI Search replicas/partitions, pause Synapse dedicated pools and Databricks clusters (auto-termination). See [ai-ml-integration-cost-analysis.md](ai-ml-integration-cost-analysis.md).
8. **Optimize storage** — tier infrequently accessed data to Cool/Cold/Archive (mind retrieval + early-deletion penalties + the 128 KiB minimum), **remove unneeded geo-redundancy (GRS→LRS is free)**, prefer **incremental snapshots**, migrate Standard HDD off before 1 Sep 2026, and adopt **Premium SSD v2** (~15–30% cheaper than v1).
9. **Use ephemeral OS disks** for stateless VMs / VMSS / AKS node pools — OS-disk storage becomes free.
10. **Reduce Log Analytics / Sentinel ingestion** — sampling, filter noisy tables, route to Basic/Auxiliary logs, apply commitment tiers, and keep operational data out of Sentinel-enabled workspaces.
11. **Enable auto-shutdown** on dev/test VMs (~70% savings) and stop PostgreSQL/MySQL Flexible Servers and SSIS IR when idle.
12. **Consolidate App Service Plans / downgrade tiers** — many small apps on one plan; Redis Basic and Bastion/APIM right-sizing for dev/test.
13. **Use Spot VMs** for fault-tolerant batch (up to ~90% savings; remember Batch low-priority retired 30 Sep 2025).

> **Always validate every recommendation against actual billed cost** (`ActualCost`/`AmortizedCost` from Cost Management) before reporting a savings number. List price is not effective cost. Reconciliation and the coverage guarantee live in [finops-framework-and-tooling.md](finops-framework-and-tooling.md), [resource-coverage-matrix.md](resource-coverage-matrix.md), and [matrix-keys.txt](matrix-keys.txt).
