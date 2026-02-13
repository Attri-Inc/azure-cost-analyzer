#!/usr/bin/env bash
#
# Azure Cost Analyzer - Pre-flight Check
# Validates environment before running cost analysis.
#
# Usage: bash az-preflight-check.sh <resource-group-name>
# Returns: JSON with validation results
#

set -euo pipefail

RG="${1:-}"

# Collect results
CHECKS=()
ALL_PASS=true

check() {
  local name="$1"
  local status="$2"
  local message="$3"
  CHECKS+=("{\"check\":\"$name\",\"status\":\"$status\",\"message\":\"$message\"}")
  if [ "$status" != "pass" ]; then
    ALL_PASS=false
  fi
}

# 1. Check Azure CLI is installed
if command -v az &>/dev/null; then
  AZ_VERSION=$(az version --output json 2>/dev/null | grep '"azure-cli"' | head -1 | sed 's/.*: "//;s/".*//')
  check "azure_cli_installed" "pass" "Azure CLI version $AZ_VERSION"
else
  check "azure_cli_installed" "fail" "Azure CLI is not installed. Install from https://aka.ms/installazurecli"
  # Can't continue without az CLI
  JOINED=$(printf ",%s" "${CHECKS[@]}")
  JOINED="${JOINED:1}"
  echo "{\"overall\":\"fail\",\"checks\":[$JOINED]}"
  exit 1
fi

# 2. Check user is logged in
if az account show &>/dev/null; then
  ACCOUNT_NAME=$(az account show --query "name" --output tsv 2>/dev/null)
  ACCOUNT_USER=$(az account show --query "user.name" --output tsv 2>/dev/null)
  SUB_ID=$(az account show --query "id" --output tsv 2>/dev/null)
  check "logged_in" "pass" "Logged in as $ACCOUNT_USER on subscription: $ACCOUNT_NAME ($SUB_ID)"
else
  check "logged_in" "fail" "Not logged in. Run: az login"
  JOINED=$(printf ",%s" "${CHECKS[@]}")
  JOINED="${JOINED:1}"
  echo "{\"overall\":\"fail\",\"checks\":[$JOINED]}"
  exit 1
fi

# 3. Check subscription is accessible
if az account list --query "[?id=='$SUB_ID'].state" --output tsv 2>/dev/null | grep -q "Enabled"; then
  check "subscription_active" "pass" "Subscription $SUB_ID is active"
else
  check "subscription_active" "fail" "Subscription $SUB_ID is not in Enabled state"
fi

# 4. Check resource group argument provided
if [ -z "$RG" ]; then
  check "resource_group_arg" "fail" "No resource group name provided. Usage: az-preflight-check.sh <resource-group-name>"
  JOINED=$(printf ",%s" "${CHECKS[@]}")
  JOINED="${JOINED:1}"
  echo "{\"overall\":\"fail\",\"checks\":[$JOINED]}"
  exit 1
else
  check "resource_group_arg" "pass" "Resource group argument: $RG"
fi

# 5. Check resource group exists
if az group show --name "$RG" &>/dev/null; then
  RG_LOCATION=$(az group show --name "$RG" --query "location" --output tsv 2>/dev/null)
  RG_STATE=$(az group show --name "$RG" --query "properties.provisioningState" --output tsv 2>/dev/null)
  RESOURCE_COUNT=$(az resource list --resource-group "$RG" --query "length(@)" --output tsv 2>/dev/null)
  check "resource_group_exists" "pass" "Resource group '$RG' exists in $RG_LOCATION ($RG_STATE) with $RESOURCE_COUNT resources"
else
  check "resource_group_exists" "fail" "Resource group '$RG' does not exist in subscription $SUB_ID"
fi

# 6. Check resource-graph extension
if az extension show --name resource-graph &>/dev/null; then
  check "resource_graph_ext" "pass" "resource-graph extension is installed"
else
  # Try to install it
  if az extension add --name resource-graph &>/dev/null; then
    check "resource_graph_ext" "pass" "resource-graph extension installed successfully"
  else
    check "resource_graph_ext" "warn" "resource-graph extension not available. Some orphan detection queries may fail."
  fi
fi

# 7. Check Cost Management access
if az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.CostManagement/query?api-version=2023-11-01" \
  --body '{"type":"ActualCost","timeframe":"MonthToDate","dataset":{"granularity":"None","aggregation":{"totalCost":{"name":"Cost","function":"Sum"}}}}' \
  &>/dev/null; then
  check "cost_management_access" "pass" "Cost Management API is accessible"
else
  check "cost_management_access" "warn" "Cost Management API may not be accessible. Cost trend analysis may be limited."
fi

# Build JSON output
JOINED=$(printf ",%s" "${CHECKS[@]}")
JOINED="${JOINED:1}"

if [ "$ALL_PASS" = true ]; then
  echo "{\"overall\":\"pass\",\"resource_group\":\"$RG\",\"subscription_id\":\"$SUB_ID\",\"location\":\"${RG_LOCATION:-unknown}\",\"resource_count\":${RESOURCE_COUNT:-0},\"checks\":[$JOINED]}"
else
  echo "{\"overall\":\"fail\",\"resource_group\":\"$RG\",\"checks\":[$JOINED]}"
fi
