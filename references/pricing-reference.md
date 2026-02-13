# Azure Pricing Reference

Quick-reference pricing for common Azure SKUs. All prices are **estimated monthly costs in USD**, based on **East US** region, **Pay-As-You-Go** pricing as of February 2026.

> **Disclaimer**: Prices change frequently. Always verify current pricing at [Azure Pricing Calculator](https://azure.microsoft.com/pricing/calculator/). Reserved Instance and Savings Plan pricing can reduce costs by 30-72%.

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
| P1v3 (Premium v3) | 2 | 8 GB | 250 GB | ~$138 |
| P2v3 (Premium v3) | 4 | 16 GB | 250 GB | ~$276 |
| P3v3 (Premium v3) | 8 | 32 GB | 250 GB | ~$552 |
| I1v2 (Isolated v2) | 2 | 8 GB | 250 GB | ~$416 |

**Key notes**:
- Deployment slots are free on Basic and above, but each slot counts as an additional instance on the plan
- Auto-scale adds cost per instance scaled out
- Linux plans are generally ~20% cheaper than Windows

---

## Azure Cache for Redis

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
- Basic tier has no SLA and no replication (dev/test only)
- Standard tier includes replication (2 nodes)
- Premium adds clustering, VNet, persistence, geo-replication
- Enterprise adds Redis Modules (RediSearch, RedisJSON, etc.)

---

## Storage Accounts

### Per-GB Monthly Costs (Hot Tier, LRS)

| Access Tier | LRS | GRS | RA-GRS | ZRS |
|-------------|-----|-----|--------|-----|
| Hot | $0.018/GB | $0.036/GB | $0.047/GB | $0.023/GB |
| Cool | $0.010/GB | $0.020/GB | $0.025/GB | $0.013/GB |
| Cold | $0.0045/GB | $0.009/GB | N/A | $0.006/GB |
| Archive | $0.00099/GB | $0.002/GB | N/A | N/A |

### Transaction Costs (per 10,000 operations)

| Operation | Hot | Cool | Cold | Archive |
|-----------|-----|------|------|---------|
| Write | $0.05 | $0.10 | $0.18 | $0.10 |
| Read | $0.004 | $0.01 | $0.10 | $5.00 |
| List/Create | $0.05 | $0.05 | $0.065 | $0.05 |

**Key notes**:
- Archive tier has high read costs and retrieval delay (hours)
- Data retrieval from Cool/Cold has per-GB charges
- Minimum storage duration: Cool 30 days, Cold 90 days, Archive 180 days
- Blob versioning and soft-delete add to storage consumption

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
- B-series are burstable (good for dev/test, low-utilization workloads)
- Windows VMs are ~40-100% more expensive than Linux
- Reserved Instances (1yr) save ~35%, (3yr) save ~55%
- Stopped (deallocated) VMs don't incur compute but disks are still billed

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
| 2 | 0.5 | ~$93-370 (usage-based) |
| 4 | 0.5 | ~$93-740 (usage-based) |

---

## PostgreSQL Flexible Server

| Tier | vCores | RAM | Est. Monthly Cost |
|------|--------|-----|-------------------|
| Burstable B1ms | 1 | 2 GB | ~$13 |
| Burstable B2s | 2 | 4 GB | ~$26 |
| GP D2s_v3 | 2 | 8 GB | ~$125 |
| GP D4s_v3 | 4 | 16 GB | ~$250 |
| GP D8s_v3 | 8 | 32 GB | ~$500 |
| BC E2s_v3 | 2 | 16 GB | ~$250 |

Storage: ~$0.115/GB/month (up to 16 TB)

---

## Log Analytics / Application Insights

| Component | Cost |
|-----------|------|
| Data ingestion | ~$2.76/GB |
| Data retention (first 31 days) | Free |
| Data retention (31-730 days) | ~$0.10/GB/month |
| Basic Logs ingestion | ~$0.65/GB |
| Basic Logs queries | ~$0.006/GB scanned |
| Free tier (App Insights) | 1 GB/month free ingestion |
| Free tier (Log Analytics) | 5 GB/day free (for first workspace) |

**Key notes**:
- Commitment Tiers (100-5000 GB/day) reduce per-GB cost by 15-50%
- Sampling in App Insights can dramatically reduce ingestion volume
- Daily cap prevents bill shock but may cause data loss if exceeded
- Basic Logs are ~75% cheaper but have limited query capability

---

## Other Common Resources

| Resource | Est. Monthly Cost |
|----------|-------------------|
| Public IP (Standard, Static) | ~$3.65 |
| Public IP (Basic, Static) | ~$2.63 |
| Standard Load Balancer | ~$18 + rules ($7.30/rule) |
| Application Gateway v2 (Basic) | ~$175 + capacity units |
| NAT Gateway | ~$32 + $0.045/GB processed |
| VPN Gateway (VpnGw1) | ~$140 |
| VPN Gateway (VpnGw2) | ~$362 |
| ExpressRoute (Standard, 50 Mbps) | ~$55 |
| Private Endpoint | ~$7.30 + $0.01/GB processed |
| Private DNS Zone | ~$0.50/zone + $0.40/million queries |
| Key Vault (Standard) | $0.03/10K operations + $0/secret |
| Container Apps (Consumption) | $0.000024/vCPU-sec + $0.000003/GB-sec |

---

## Cost Optimization Quick Wins

1. **Right-size underutilized VMs**: CPU < 5% average = downsize candidate
2. **Delete orphaned resources**: Unattached disks, unused Public IPs, empty ASPs
3. **Use Reserved Instances**: 1yr RI saves ~35%, 3yr saves ~55%
4. **Move to consumption-based**: Functions/Container Apps for bursty workloads
5. **Optimize storage tiers**: Move infrequently accessed data to Cool/Cold/Archive
6. **Enable auto-shutdown**: Dev/test VMs with auto-shutdown save ~70%
7. **Consolidate App Service Plans**: Multiple small apps on one plan vs separate plans
8. **Reduce Log Analytics ingestion**: Apply sampling, filter noisy tables, use Basic Logs
9. **Downgrade Redis**: Basic tier for dev/test (no SLA needed)
10. **Use Spot VMs**: For fault-tolerant batch workloads (up to 90% savings)
