#!/usr/bin/env bash
#
# Azure Cost Analyzer - Report SSOT-Completeness Gate (Phase 7, final)
#
# Fails unless the final report is a complete Single Source of Truth: EVERY resource itemized
# (instance-level, not just type-level), all mandatory SSOT sections present and populated, the
# completeness/disposition/verification attestations present, and no unresolved placeholders.
# This is the report-level complement to reconcile.sh (which only proves TYPE coverage).
#
# Usage: bash ssot-gate.sh <resource-group>
# Exit : 0 = report is a complete SSOT   1 = incomplete (prints what's missing)   2 = inputs missing
#
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Attri Inc.

set -uo pipefail

RG="${1:-}"
[ -z "$RG" ] && { echo "FATAL: usage: ssot-gate.sh <resource-group>" >&2; exit 2; }
[[ "$RG" =~ ^[A-Za-z0-9._()-]{1,90}$ ]] || { echo "FATAL: invalid resource group name: $RG" >&2; exit 2; }
SUB_ID=$(az account show --query id -o tsv 2>/dev/null || true)
[ -z "$SUB_ID" ] && { echo "FATAL: not logged in" >&2; exit 2; }

OUT="$HOME/azure-cost-analysis"
REPORT="$OUT/$RG-cost-analysis.md"
[ -s "$REPORT" ] || { echo "FATAL: report not found: $REPORT" >&2; exit 2; }

MISSING=()

# 1) Mandatory SSOT sections (case-insensitive substring match on the rendered report)
REQUIRED=(
  "Executive Summary"
  "Resource Coverage Reconciliation"
  "Resource Inventory & Disposition Register"
  "Cost Breakdown"
  "Variable / Usage Cost"
  "Governance"
  "Tag Compliance"
  "Resource Locks"
  "Azure Advisor"
  "Verification Summary"
  "Cost Basis & Methodology"
)
for s in "${REQUIRED[@]}"; do
  grep -qiF "$s" "$REPORT" || MISSING+=("missing section: $s")
done

# 2) Instance-level itemization: every discovered resource NAME must appear in the report.
#    (reconcile.sh proves TYPE coverage; this proves every individual resource is in the SSOT.)
NAMES_FILE="$OUT/$RG-all-names.txt"
az graph query -q "Resources | where resourceGroup =~ '$RG' | project name" \
  --subscriptions "$SUB_ID" --first 1000 --query "data[].name" -o tsv 2>/dev/null | sort -u > "$NAMES_FILE" || true
TOTAL=0; NOTFOUND=0
while IFS= read -r rn; do
  [ -z "$rn" ] && continue
  TOTAL=$((TOTAL+1))
  if ! grep -qF -- "$rn" "$REPORT"; then NOTFOUND=$((NOTFOUND+1)); MISSING+=("resource NOT itemized in report: $rn"); fi
done < "$NAMES_FILE"

# 3) Attestations that must be present
grep -qiE 'resource types analyzed, 0 gaps' "$REPORT" || MISSING+=("missing completeness attestation ('N of N resource types analyzed, 0 gaps')")
grep -qiE 'disposition' "$REPORT" || MISSING+=("missing disposition coverage")
grep -qiE 'VERIFIED_SAFE|NEEDS_CONFIRMATION|REJECTED|0 .*deletes|verification' "$REPORT" || MISSING+=("missing verification verdicts")

# 4) Cost-truth completeness: must address VARIABLE/usage cost (not just fixed) and state the basis
grep -qiE 'variable|usage-based|egress|data process|requests' "$REPORT" || MISSING+=("variable/usage cost not addressed (cost total would be only a fixed-cost floor)")
grep -qiE 'basis|list-price|billed' "$REPORT" || MISSING+=("cost basis not stated")

# 5) No unresolved template placeholders
PH=$(grep -oE '\{[A-Z0-9_]+\}' "$REPORT" | sort -u | tr '\n' ' ' || true)
[ -n "$PH" ] && MISSING+=("unresolved placeholders: $PH")

# --- report ---
echo "=================================================================="
echo " Report SSOT-Completeness Gate - $RG"
echo "=================================================================="
echo "Report: $REPORT"
echo "Resources discovered: $TOTAL ; itemized in report: $((TOTAL-NOTFOUND)) ; missing: $NOTFOUND"
echo ""
if [ ${#MISSING[@]} -eq 0 ]; then
  echo "SSOT GATE: PASS - report is a complete single source of truth."
  echo "  (all mandatory sections present, every resource itemized, attestations + cost basis + variable-cost addressed)"
  exit 0
else
  echo "SSOT GATE: FAIL - report is NOT a complete SSOT. ${#MISSING[@]} issue(s):"
  printf '  - %s\n' "${MISSING[@]}"
  exit 1
fi
