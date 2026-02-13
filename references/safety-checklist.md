# Pre-Deletion Safety Checklist

Follow this protocol before deleting or modifying any Azure resource. Never recommend hard deletion without completing this checklist.

---

## 5-Step Verification Process

### Step 1: Dependency Check

Before deleting any resource, verify it is not depended upon by other resources.

```bash
# Check activity log for recent access/modifications (last 90 days)
az monitor activity-log list --resource-group "$RG" \
  --start-time "$(date -u -v-90d +%Y-%m-%dT%H:%M:%SZ)" \
  --output json \
  --query "[?resourceId=='$RESOURCE_ID']"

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

```bash
# Example: Export SQL database before deletion
az sql db export --admin-password "$PASS" --admin-user "$USER" \
  --storage-key "$STORAGE_KEY" --storage-key-type StorageAccessKey \
  --storage-uri "https://$STORAGE.blob.core.windows.net/backups/$DB.bacpac" \
  --name "$DB_NAME" --server "$SQL_SERVER" --resource-group "$RG"
```

**Pass criteria**: Backup confirmed and verified as restorable.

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
- Estimated savings: ${MONTHLY_SAVINGS}/month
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

1. **Application layer first**: Web Apps, Function Apps, Container Apps
2. **Middleware**: Redis Cache, CDN, API Management
3. **Data layer**: SQL Databases (after backup), Storage Accounts (after backup)
4. **Infrastructure**: App Service Plans (after all apps removed), VNets (after all subnets cleared)
5. **Monitoring**: App Insights, Log Analytics (after confirming no connected sources)
6. **Networking cleanup**: Public IPs, NSGs, NICs, Route Tables

```bash
# Delete a single resource (always use --yes to avoid interactive prompt in scripts)
az resource delete --ids "$RESOURCE_ID" --verbose

# Verify deletion
az resource show --ids "$RESOURCE_ID" 2>/dev/null && echo "STILL EXISTS" || echo "DELETED"
```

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
az tag update --resource-id "$RESOURCE_ID" --operation merge --tags \
  "ScheduledForDeletion=true" \
  "DeletionDate=$(date -u -v+14d +%Y-%m-%d)" \
  "DeletionReason=Cost optimization" \
  "ReviewedBy=$(az account show --query user.name --output tsv)"
```

---

## DNS Cleanup Checklist

After deleting resources with custom domains or DNS entries:

- [ ] Remove CNAME records pointing to deleted App Service
- [ ] Remove A records pointing to deleted Public IPs
- [ ] Update TXT verification records
- [ ] Check for dangling DNS entries (subdomain takeover risk)
- [ ] Update any external DNS providers (Cloudflare, Route53, etc.)

```bash
# Check for custom domains in App Service
az webapp config hostname list --webapp-name "$APP_NAME" --resource-group "$RG" --output table

# List DNS zones in the resource group
az network dns zone list --resource-group "$RG" --output table

# List records in a DNS zone
az network dns record-set list --zone-name "$ZONE" --resource-group "$RG" --output table
```

**Dangling DNS Warning**: A deleted Azure resource with a still-active CNAME pointing to `*.azurewebsites.net` is a subdomain takeover vulnerability. Always remove DNS records before or immediately after resource deletion.

---

## Terraform / IaC State Cleanup

If resources are managed by Terraform, ARM templates, or Bicep:

- [ ] Remove resource from Terraform state: `terraform state rm 'azurerm_resource.name'`
- [ ] Update Terraform configuration files to remove the resource block
- [ ] Run `terraform plan` to verify no drift or unintended changes
- [ ] For ARM/Bicep: Remove resource from template, redeploy in "Complete" mode carefully

```bash
# Check if resource group has deployments (indicates IaC management)
az deployment group list --resource-group "$RG" --output table --query "[].{name:name, timestamp:timestamp, state:properties.provisioningState}" | head -20
```

---

## Rollback Plan

Before any deletion, document the rollback plan:

1. **Backup location**: Where backups are stored
2. **Restoration procedure**: Step-by-step commands to recreate the resource
3. **Configuration snapshot**: App settings, connection strings, firewall rules
4. **Estimated restoration time**: How long to rebuild if needed
5. **Who to contact**: Escalation path if rollback is needed

```bash
# Export resource as ARM template (captures full configuration)
az group export --name "$RG" --resource-ids "$RESOURCE_ID" --output json > ~/azure-cost-analysis/backup-$RESOURCE_NAME-arm-template.json
```

---

## Post-Deletion Verification

After deletion, verify:

- [ ] Resource no longer appears in `az resource list --resource-group "$RG"`
- [ ] No error alerts triggered in monitoring
- [ ] Dependent applications still function correctly
- [ ] Cost reduction appears in Cost Management within 24-48 hours
- [ ] DNS entries cleaned up (no dangling records)
- [ ] IaC state updated
- [ ] Documentation updated (architecture diagrams, runbooks)

```bash
# Quick health check after deletion
az resource list --resource-group "$RG" --output table
az monitor activity-log list --resource-group "$RG" --start-time "$(date -u -v-1d +%Y-%m-%dT%H:%M:%SZ)" --query "[?status.value=='Failed']" --output table
```
