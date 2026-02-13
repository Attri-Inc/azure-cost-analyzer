# Cost Analysis Report Template

Use this template structure when compiling the final report. Replace placeholders in `{BRACES}` with actual data.

---

```markdown
# Azure Cost Analysis Report: {RESOURCE_GROUP_NAME}

**Generated**: {DATE}
**Subscription**: {SUBSCRIPTION_NAME} ({SUBSCRIPTION_ID})
**Region**: {REGION}
**Analysis Period**: Last 6 months ({START_DATE} - {END_DATE})

---

## Executive Summary

**Estimated Monthly Cost**: ${TOTAL_MONTHLY_COST}
**6-Month Total Spend**: ${TOTAL_6MONTH_SPEND}
**Cost Trend**: {TREND_DIRECTION} ({TREND_PERCENTAGE}% over 6 months)
**Resources Analyzed**: {RESOURCE_COUNT}
**Optimization Opportunities Found**: {OPPORTUNITY_COUNT}

### Top 3 Savings Opportunities

1. **{OPPORTUNITY_1_TITLE}** - Potential savings: ~${SAVINGS_1}/month
   - {OPPORTUNITY_1_DESCRIPTION}
2. **{OPPORTUNITY_2_TITLE}** - Potential savings: ~${SAVINGS_2}/month
   - {OPPORTUNITY_2_DESCRIPTION}
3. **{OPPORTUNITY_3_TITLE}** - Potential savings: ~${SAVINGS_3}/month
   - {OPPORTUNITY_3_DESCRIPTION}

### Critical Issues

{LIST_ANY_CRITICAL_ISSUES: expiring certs, security warnings, governance gaps}

---

## Resource Inventory

| # | Resource Name | Type | SKU/Tier | Location | Est. Monthly Cost |
|---|---------------|------|----------|----------|-------------------|
{RESOURCE_INVENTORY_ROWS}

**Total Estimated Monthly Cost**: ${TOTAL_MONTHLY_COST}

---

## Cost Trend Analysis (6-Month)

### Monthly Cost Breakdown

| Month | Cost | Change |
|-------|------|--------|
{MONTHLY_COST_ROWS}

### Cost by Service Category

{ASCII_CHART_OR_TABLE_SHOWING_COST_DISTRIBUTION}

Example ASCII chart:

App Service Plans  ████████████████████  $XXX  (XX%)
Redis Cache        ████████████         $XXX  (XX%)
Storage            ██████               $XXX  (XX%)
Monitoring         ████                 $XXX  (XX%)
Other              ██                   $XXX  (XX%)

---

## Per-Resource Deep Analysis

{FOR EACH RESOURCE, include a section like:}

### {RESOURCE_NAME} ({RESOURCE_TYPE})

**Configuration**:
- SKU/Tier: {SKU}
- Location: {LOCATION}
- Created: {CREATION_DATE}
- Tags: {TAGS}

**Utilization** (last 30 days):
- {METRIC_1}: {VALUE} (avg) / {PEAK_VALUE} (peak)
- {METRIC_2}: {VALUE} (avg) / {PEAK_VALUE} (peak)

**Estimated Monthly Cost**: ~${COST}

**Dependencies**:
- {Connected resources, e.g., "Used by webapp-prod via connection string REDIS_URL"}

**Recommendations**:
- {Specific actionable recommendation}
- `az` command to implement: `{AZ_CLI_COMMAND}`

---

## Architecture & Dependency Map

{Describe or visualize the relationships between resources}

Example:

[Web App: app-prod] --HTTPS--> [Internet]
        |
        |--Redis--> [Redis: cache-prod]
        |--Storage--> [Storage: stprod]
        |--SQL--> [SQL DB: db-prod]
        |
[App Insights: ai-prod] --logs--> [Log Analytics: la-prod]

### External Dependencies

{List any external services, domains, or third-party integrations discovered}

| Dependency | Type | Referenced By |
|------------|------|---------------|
{EXTERNAL_DEPENDENCY_ROWS}

---

## Azure Advisor Recommendations

### Cost Recommendations

{LIST_ADVISOR_COST_RECOMMENDATIONS}

### Security Recommendations

{LIST_ADVISOR_SECURITY_RECOMMENDATIONS}

### Reliability Recommendations

{LIST_ADVISOR_RELIABILITY_RECOMMENDATIONS}

### Performance Recommendations

{LIST_ADVISOR_PERFORMANCE_RECOMMENDATIONS}

---

## Orphaned & Zombie Resources

{Results from Resource Graph queries}

| Resource | Type | Issue | Est. Waste/Month |
|----------|------|-------|------------------|
{ORPHANED_RESOURCE_ROWS}

---

## Optimization Scenarios

### Scenario 1: Conservative (Low Risk)

**Estimated Savings**: ~${CONSERVATIVE_SAVINGS}/month

Actions that can be taken immediately with minimal risk:
{LIST_CONSERVATIVE_ACTIONS}

### Scenario 2: Moderate (Medium Risk)

**Estimated Savings**: ~${MODERATE_SAVINGS}/month

Actions requiring some testing and validation:
{LIST_MODERATE_ACTIONS}

### Scenario 3: Aggressive (Higher Risk, Maximum Savings)

**Estimated Savings**: ~${AGGRESSIVE_SAVINGS}/month

Actions requiring significant testing, possible architecture changes:
{LIST_AGGRESSIVE_ACTIONS}

---

## Governance & Compliance

### Tag Compliance

| Resource | Required Tags Present | Missing Tags |
|----------|-----------------------|--------------|
{TAG_COMPLIANCE_ROWS}

### Resource Locks

| Resource | Lock Type | Notes |
|----------|-----------|-------|
{RESOURCE_LOCK_ROWS}

### Security Findings

{Any security-related observations from the analysis}

---

## Action Items

### Immediate (This Week)

- [ ] {ACTION_ITEM_1}
- [ ] {ACTION_ITEM_2}

### Short-Term (This Month)

- [ ] {ACTION_ITEM_3}
- [ ] {ACTION_ITEM_4}

### Long-Term (This Quarter)

- [ ] {ACTION_ITEM_5}
- [ ] {ACTION_ITEM_6}

---

## Methodology

This report was generated using:
- Azure CLI resource enumeration and metrics collection
- Azure Resource Graph queries for orphaned resource detection
- Azure Advisor recommendations
- Azure Cost Management API for historical cost data
- Azure Monitor metrics for utilization analysis (30-day window)
- Activity logs for change detection (6-month window)
- Pricing estimates based on East US Pay-As-You-Go rates (Feb 2026)

**Note**: Actual costs may vary based on negotiated EA/CSP pricing, reserved instances, savings plans, and regional pricing differences. This analysis provides estimates for planning purposes.

---

*Generated by Azure Cost Analyzer skill for Claude Code*
*Report location: ~/azure-cost-analysis/{RESOURCE_GROUP_NAME}-cost-analysis.md*
```

---

## Template Usage Notes

1. Replace all `{PLACEHOLDER}` values with actual data from the analysis
2. Remove sections that don't apply (e.g., VM section if no VMs exist)
3. The ASCII chart for cost distribution should use proportional bar lengths
4. Always include the Methodology section for transparency
5. Action items should reference specific `az` CLI commands where possible
6. Optimization scenarios should be ordered by risk level (conservative first)
