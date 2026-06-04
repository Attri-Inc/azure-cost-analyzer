#!/usr/bin/env bash
#
# Azure Cost Analyzer - Pre-flight Check
# Validates environment and live-data capabilities before running cost analysis,
# and seeds the authoritative discovered-resource-type set for the completeness engine.
#
# Usage: bash az-preflight-check.sh <resource-group-name>
# Returns: JSON with validation results (overall=pass only if all HARD checks pass;
#          warn/info checks are non-fatal so analysis can proceed in degraded mode)
#

# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Attri Inc.

set -euo pipefail

RG="${1:-}"
# Defense-in-depth: reject names outside the Azure-legal RG charset before they reach any KQL literal.
if [ -n "$RG" ] && ! [[ "$RG" =~ ^[A-Za-z0-9._()-]{1,90}$ ]]; then
  echo "FATAL: invalid resource group name (allowed: A-Za-z0-9 . _ - ( ), max 90): $RG" >&2
  exit 2
fi

# Collect results
CHECKS=()
ALL_PASS=true
EMITTED=false   # set true once we have printed the final JSON (prevents double output)

# Join collected checks into a JSON array body (bash 3.2-safe for empty arrays under set -u).
join_checks() {
  if [ "${#CHECKS[@]}" -gt 0 ]; then
    local joined
    joined=$(printf ",%s" "${CHECKS[@]}")
    printf '%s' "${joined:1}"
  fi
}

# Record a check. Only status="fail" flips the overall result; "warn"/"info" are non-fatal.
check() {
  local name="$1"
  local status="$2"
  local message="$3"
  # Escape double quotes in the message for valid JSON
  message="${message//\"/\\\"}"
  CHECKS+=("{\"check\":\"$name\",\"status\":\"$status\",\"message\":\"$message\"}")
  if [ "$status" = "fail" ]; then
    ALL_PASS=false
  fi
}

emit_fail_and_exit() {
  EMITTED=true
  echo "{\"overall\":\"fail\",\"resource_group\":\"$RG\",\"checks\":[$(join_checks)]}"
  exit 1
}

# Safety net: if the script aborts unexpectedly (e.g. a transient az failure under
# set -e), still emit valid JSON so the orchestrator's Phase 1 branch always has
# something to parse instead of empty output.
on_exit() {
  local code=$?
  if [ "$EMITTED" != true ]; then
    echo "{\"overall\":\"fail\",\"resource_group\":\"${RG:-}\",\"error\":\"preflight aborted (exit ${code}) - partial results\",\"checks\":[$(join_checks)]}"
  fi
}
trap on_exit EXIT

# Detect GNU vs BSD date so downstream date math is portable (Linux CI and macOS).
if date -v-1d >/dev/null 2>&1; then
  DATE_FLAVOR="bsd"   # macOS:  date -u -v-30d +%Y-%m-%dT%H:%M:%SZ
else
  DATE_FLAVOR="gnu"   # Linux:  date -u -d '30 days ago' +%Y-%m-%dT%H:%M:%SZ
fi

# 1. Check Azure CLI is installed (HARD)
if command -v az &>/dev/null; then
  AZ_VERSION=$(az version --output json 2>/dev/null | grep '"azure-cli"' | head -1 | sed 's/.*: "//;s/".*//')
  check "azure_cli_installed" "pass" "Azure CLI version $AZ_VERSION"
else
  check "azure_cli_installed" "fail" "Azure CLI is not installed. Install from https://aka.ms/installazurecli"
  emit_fail_and_exit
fi

# 2. Check user is logged in (HARD)
if az account show &>/dev/null; then
  ACCOUNT_NAME=$(az account show --query "name" --output tsv 2>/dev/null)
  ACCOUNT_USER=$(az account show --query "user.name" --output tsv 2>/dev/null)
  SUB_ID=$(az account show --query "id" --output tsv 2>/dev/null)
  check "logged_in" "pass" "Logged in as $ACCOUNT_USER on subscription: $ACCOUNT_NAME ($SUB_ID)"
else
  check "logged_in" "fail" "Not logged in. Run: az login"
  emit_fail_and_exit
fi

# 3. Check subscription is accessible (HARD)
if az account list --query "[?id=='$SUB_ID'].state" --output tsv 2>/dev/null | grep -q "Enabled"; then
  check "subscription_active" "pass" "Subscription $SUB_ID is active"
else
  check "subscription_active" "fail" "Subscription $SUB_ID is not in Enabled state"
fi

# Resolve cloud and currency context for Retail Prices queries (info)
CLOUD=$(az cloud show --query "name" --output tsv 2>/dev/null || echo "AzureCloud")
CURRENCY="USD"  # Retail Prices API default; override per billing currency if known

# 4. Check resource group argument provided (HARD)
if [ -z "$RG" ]; then
  check "resource_group_arg" "fail" "No resource group name provided. Usage: az-preflight-check.sh <resource-group-name>"
  emit_fail_and_exit
else
  check "resource_group_arg" "pass" "Resource group argument: $RG"
fi

# 5. Check resource group exists (HARD)
if az group show --name "$RG" &>/dev/null; then
  # Guard each substitution with a fallback so a transient throttle/permission blip
  # cannot abort the script under set -e (the EXIT trap is the last-resort net).
  RG_LOCATION=$(az group show --name "$RG" --query "location" --output tsv 2>/dev/null || echo "unknown")
  RG_STATE=$(az group show --name "$RG" --query "properties.provisioningState" --output tsv 2>/dev/null || echo "unknown")
  RESOURCE_COUNT=$(az resource list --resource-group "$RG" --query "length(@)" --output tsv 2>/dev/null || echo "0")
  check "resource_group_exists" "pass" "Resource group '$RG' exists in $RG_LOCATION ($RG_STATE) with $RESOURCE_COUNT resources"
else
  check "resource_group_exists" "fail" "Resource group '$RG' does not exist in subscription $SUB_ID"
  emit_fail_and_exit
fi

# 6. Check resource-graph extension (auto-install; warn if unavailable)
if az extension show --name resource-graph &>/dev/null; then
  check "resource_graph_ext" "pass" "resource-graph extension is installed"
elif az extension add --name resource-graph &>/dev/null; then
  check "resource_graph_ext" "pass" "resource-graph extension installed successfully"
else
  check "resource_graph_ext" "warn" "resource-graph extension not available. Type enumeration and orphan detection may be limited."
fi

# 7. Seed the authoritative discovered-resource-type set (completeness ground truth)
#    --subscriptions "$SUB_ID" is REQUIRED: ARG fans out across ALL accessible
#    subscriptions by default, so a same-named RG elsewhere would pollute the set.
OUT_DIR="$HOME/azure-cost-analysis"
mkdir -p "$OUT_DIR"
TYPES_FILE="$OUT_DIR/${RG}-discovered-types.txt"
KINDS_FILE="$OUT_DIR/${RG}-discriminated-kinds.txt"
TYPE_COUNT=0
if az graph query -q "Resources | where resourceGroup =~ '$RG' | distinct type" \
     --subscriptions "$SUB_ID" --first 1000 --query "data[].type" --output tsv 2>/dev/null \
     | tr '[:upper:]' '[:lower:]' | sort -u > "$TYPES_FILE"; then
  TYPE_COUNT=$(wc -l < "$TYPES_FILE" | tr -d ' ')
  check "type_enumeration" "pass" "Enumerated $TYPE_COUNT distinct resource types -> $TYPES_FILE"
else
  check "type_enumeration" "warn" "Could not enumerate distinct resource types via Resource Graph (Phase 2 will retry/paginate)."
fi

# 7b. Capture kind for kind-discriminated types (microsoft.web/sites = web vs function vs logic app)
#     so Phase 5 reconcile.sh can verify per-kind routing, not just per-type.
: > "$KINDS_FILE"
az graph query -q "Resources | where resourceGroup =~ '$RG' | where type =~ 'microsoft.web/sites' | distinct kind" \
     --subscriptions "$SUB_ID" --first 1000 --query "data[].kind" --output tsv 2>/dev/null \
     | tr '[:upper:]' '[:lower:]' | awk 'NF' | sed 's#^#microsoft.web/sites|#' | sort -u > "$KINDS_FILE" || true

# 8. Cost Management Query API reachability (warn). ONE call only - the API has strict
#    QPU rate limits, and ActualCost + AmortizedCost share the same endpoint + RBAC, so a
#    single AmortizedCost probe validates both. Distinguish 429 (authorized but throttled)
#    from 403 (no access) so a transient throttle is not misreported as "no access".
COST_OUT=$(az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --body '{"type":"AmortizedCost","timeframe":"MonthToDate","dataset":{"granularity":"None","aggregation":{"totalCost":{"name":"Cost","function":"Sum"}}}}' 2>&1) && COST_RC=0 || COST_RC=$?
COST_TOTAL=""   # captured MTD amortized total when the query succeeds (feeds empirical credit detection)
if [ "$COST_RC" -eq 0 ]; then
  COST_TOTAL=$(printf '%s' "$COST_OUT" | jq -r '.properties.rows[0][0] // empty' 2>/dev/null || true)
  check "cost_management" "pass" "Cost Management Query API accessible (ActualCost + AmortizedCost, api-version 2025-03-01); MTD amortized total=${COST_TOTAL:-n/a}"
elif printf '%s' "$COST_OUT" | grep -q '429'; then
  check "cost_management" "warn" "Cost Management API reachable but rate-limited (429) - access IS authorized; agents must back off and retry (call ~once/day)."
elif printf '%s' "$COST_OUT" | grep -qiE '403|forbidden|author'; then
  check "cost_management" "warn" "Cost Management API access denied (grant the 'Cost Management Reader' role). Analysis will use Retail Prices estimates."
else
  check "cost_management" "warn" "Cost Management API not accessible. Analysis will use Retail Prices estimates."
fi

# 10. Azure Retail Prices API reachability (warn; unauthenticated, public)
RP_CODE="000"
if command -v curl &>/dev/null; then
  # shellcheck disable=SC2016  # $top is a literal Retail Prices API query parameter; it must NOT be shell-expanded
  RP_CODE=$(curl -s --max-time 10 -o /dev/null -w '%{http_code}' 'https://prices.azure.com/api/retail/prices?$top=1' 2>/dev/null || echo "000")
fi
if [ "$RP_CODE" = "200" ]; then
  check "retail_prices_api" "pass" "Azure Retail Prices API reachable (live unit pricing available)"
else
  check "retail_prices_api" "warn" "Retail Prices API not reachable; will fall back to references/pricing-reference.md"
fi

# 11. Azure Advisor cost recommendations access (warn)
if az advisor recommendation list --category Cost --query "[0]" --output tsv &>/dev/null; then
  check "advisor_access" "pass" "Azure Advisor cost recommendations accessible"
else
  check "advisor_access" "warn" "Advisor not accessible (needs Advisor read). Advisor recommendations may be limited."
fi

# 12. Reservation/Savings-Plan recommendation API access (warn; needs Billing Reader at billing scope)
if az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB_ID/providers/Microsoft.Consumption/reservationRecommendations?api-version=2024-08-01&\$top=1" \
  &>/dev/null; then
  check "commitment_api" "pass" "Reservation/Savings-Plan recommendation API accessible"
else
  check "commitment_api" "warn" "Commitment recommendation API not accessible (needs the 'Billing Reader' role at billing scope). RI/Savings-Plan buy advice may be limited."
fi

# 13. Billing account type (info) - Cost Details API and FOCUS exports are EA/MCA-only
BILLING_TYPE=$(az billing account list --query "[0].agreementType" --output tsv 2>/dev/null || true)
if [ -n "$BILLING_TYPE" ]; then
  check "billing_account_type" "info" "Billing agreement type: $BILLING_TYPE"
else
  check "billing_account_type" "info" "Billing account type unknown (Cost Details API / FOCUS exports are EA/MCA-only)"
fi

# 14. Credit/sponsorship detection (info) - on these offers Cost Management commonly reports $0
#     because credits cover spend, so $0 billed != free. Signals agents to make the list-price
#     model (Retail Prices API -> web search) the AUTHORITATIVE cost.
#     NOTE: quotaId is UNRELIABLE on its own (a sponsorship sub can report quotaId=PayAsYouGo),
#     so combine THREE signals: quotaId pattern, subscription-name keyword, and the empirical
#     "$0 billed while resources exist" check. The per-resource Cost Resolution Chain is the real
#     guarantee regardless of this flag.
COST_VISIBILITY="billed"
COST_SIGNAL=""
QUOTA_ID=$(az rest --method get --url "https://management.azure.com/subscriptions/$SUB_ID?api-version=2022-12-01" --query "subscriptionPolicies.quotaId" --output tsv 2>/dev/null || true)
if printf '%s' "$QUOTA_ID" | grep -qiE 'Sponsored|FreeTrial|MSDN|AzurePass|Student|AzureForStudents|MPN|BizSpark|DreamSpark'; then
  COST_VISIBILITY="credits-likely"; COST_SIGNAL="quotaId=$QUOTA_ID"
fi
if printf '%s' "${ACCOUNT_NAME:-}" | grep -qiE 'sponsor|credit|free.?trial|trial|student|msdn|visual studio|azure pass|startup|grant|benefit'; then
  COST_VISIBILITY="credits-likely"; COST_SIGNAL="${COST_SIGNAL:+$COST_SIGNAL, }name='${ACCOUNT_NAME}'"
fi
# Empirical: billed $0 (or null) while the RG clearly has resources => credits or genuinely idle.
if [ "${RESOURCE_COUNT:-0}" -gt 0 ] && [ -n "${COST_TOTAL:-}" ] && awk -v v="${COST_TOTAL:-0}" 'BEGIN{exit !(v==0)}' 2>/dev/null; then
  COST_VISIBILITY="credits-likely"; COST_SIGNAL="${COST_SIGNAL:+$COST_SIGNAL, }billed=\$0 with ${RESOURCE_COUNT} resources"
fi
if [ "$COST_VISIBILITY" = "credits-likely" ]; then
  check "cost_visibility" "info" "CREDIT/SPONSORSHIP likely ($COST_SIGNAL). Cost Management may report \$0; the list-price model (Retail Prices API, then web search) is the AUTHORITATIVE cost - never report a resource as free."
else
  check "cost_visibility" "info" "Standard billing (quotaId=${QUOTA_ID:-unknown}). Billed cost used when non-zero; list-price model fills any \$0/unavailable gaps. NOTE: agents must still apply the Cost Resolution Chain per resource (a \$0 billed line on a consuming resource => use list-price)."
fi

# Build JSON output
JOINED=$(join_checks)
EMITTED=true

if [ "$ALL_PASS" = true ]; then
  echo "{\"overall\":\"pass\",\"resource_group\":\"$RG\",\"subscription_id\":\"$SUB_ID\",\"location\":\"${RG_LOCATION:-unknown}\",\"resource_count\":${RESOURCE_COUNT:-0},\"distinct_type_count\":${TYPE_COUNT:-0},\"discovered_types_file\":\"$TYPES_FILE\",\"discriminated_kinds_file\":\"$KINDS_FILE\",\"cloud\":\"$CLOUD\",\"currency\":\"$CURRENCY\",\"cost_visibility\":\"${COST_VISIBILITY:-billed}\",\"quota_id\":\"${QUOTA_ID:-unknown}\",\"date_flavor\":\"$DATE_FLAVOR\",\"checks\":[$JOINED]}"
else
  echo "{\"overall\":\"fail\",\"resource_group\":\"$RG\",\"subscription_id\":\"${SUB_ID:-unknown}\",\"distinct_type_count\":${TYPE_COUNT:-0},\"checks\":[$JOINED]}"
fi
