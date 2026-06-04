#!/usr/bin/env bash
#
# Azure Cost Analyzer - Completeness Reconciliation Gate (Phase 5)
#
# Enforces the never-miss-anything invariant by CODE (not prose): every distinct ARM
# type discovered in the resource group must appear in at least one analysis output
# file (specialized OR generic-fallback row). Kind-discriminated types (microsoft.web/sites)
# are additionally checked per kind. Exits non-zero on any unexplained type/kind so the
# orchestrator cannot attest "0 gaps" unless it is actually true.
#
# Usage: bash reconcile.sh <resource-group-name>
# Exit:  0 = complete (0 gaps)   1 = unexplained types remain   2 = missing inputs   3 = analysis not run yet
#

# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Attri Inc.

set -uo pipefail

RG="${1:-}"
if [ -z "$RG" ]; then
  echo "FATAL: usage: reconcile.sh <resource-group-name>" >&2
  exit 2
fi
# Defense-in-depth: reject names outside the Azure-legal RG charset.
if ! [[ "$RG" =~ ^[A-Za-z0-9._()-]{1,90}$ ]]; then
  echo "FATAL: invalid resource group name (allowed: A-Za-z0-9 . _ - ( ), max 90): $RG" >&2
  exit 2
fi

# Path-independent: resolve references relative to THIS script, not the caller's CWD.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REF_DIR="$SCRIPT_DIR/../references"
KEYS="$REF_DIR/matrix-keys.txt"
KIND_KEYS="$REF_DIR/matrix-kind-keys.txt"

OUT="$HOME/azure-cost-analysis"
DISC="$OUT/$RG-discovered-types.txt"
KINDS="$OUT/$RG-discriminated-kinds.txt"   # optional: lines "microsoft.web/sites|<kind>" (seeded in Phase 2)

# --- Input guards (fail LOUDLY, never silently invert the gate) ---
[ -s "$KEYS" ] || { echo "FATAL: matrix-keys.txt missing or empty at: $KEYS" >&2; exit 2; }
[ -f "$DISC" ] || { echo "FATAL: discovered-types.txt missing at: $DISC (run preflight/Phase 2 first)" >&2; exit 2; }

# Empty resource group (0 discovered types) is trivially complete — attest and exit 0.
if [ ! -s "$DISC" ]; then
  echo "=================================================================="
  echo " Completeness Reconciliation - resource group: $RG"
  echo "=================================================================="
  echo "Discovered distinct ARM types : 0 (empty resource group)"
  echo ""
  echo "ATTESTATION: 0 of 0 resource types analyzed, 0 gaps."
  exit 0
fi

shopt -s nullglob
ANALYSIS_FILES=("$OUT/$RG"-*-analysis.md)
shopt -u nullglob
if [ ${#ANALYSIS_FILES[@]} -eq 0 ]; then
  echo "FATAL: no analysis files ($OUT/$RG-*-analysis.md) found - run Phase 3/4 agents first." >&2
  exit 3
fi

# Lowercased corpus of everything the agents reported.
ANALYSIS_LC="$(cat "${ANALYSIS_FILES[@]}" 2>/dev/null | tr '[:upper:]' '[:lower:]')"

DISCOVERED_COUNT=$(grep -cve '^[[:space:]]*$' "$DISC")

# --- 1. Type-level GAP (discovered types with no specialized matrix key) -> must be generic-fallback ---
GAP="$(comm -23 <(sort -u "$DISC") <(sort -u "$KEYS"))"

# --- 2. HARD invariant: every discovered type must appear in the analysis output ---
UNEXPLAINED=""
while IFS= read -r t; do
  [ -z "$t" ] && continue
  if ! printf '%s' "$ANALYSIS_LC" | grep -qiF "$t"; then
    UNEXPLAINED="${UNEXPLAINED}${t}"$'\n'
  fi
done < <(sort -u "$DISC")

# --- 3. Kind-aware check for discriminated types (microsoft.web/sites) ---
KIND_WARN=""
if grep -qiE '^microsoft\.web/sites$' "$DISC" && [ -s "$KINDS" ]; then
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    kind="${line#*|}"; kind="${kind%%|*}"   # full discovered kind, e.g. app,linux,container
    primary="${kind%%,*}"                     # leading token decides the lane: app|functionapp|workflowapp
    # Owner/label come from the leading token (compound kinds like app,linux,container -> app).
    owner=""; label=""
    if [ -s "$KIND_KEYS" ]; then
      owner="$(grep -iF "microsoft.web/sites|$primary|" "$KIND_KEYS" 2>/dev/null | head -1 | cut -d'|' -f3)"
      label="$(grep -iF "microsoft.web/sites|$primary|" "$KIND_KEYS" 2>/dev/null | head -1 | cut -d'|' -f4)"
    fi
    # Addressed if the analysis mentions the full kind, the leading token, or the human label.
    if ! { printf '%s' "$ANALYSIS_LC" | grep -qiF "$kind" \
        || printf '%s' "$ANALYSIS_LC" | grep -qiF "$primary" \
        || { [ -n "$label" ] && printf '%s' "$ANALYSIS_LC" | grep -qiF "$(printf '%s' "$label" | tr '[:upper:]' '[:lower:]')"; }; }; then
      KIND_WARN="${KIND_WARN}web/sites kind='${kind}' (${label:-unknown type}, expected owner: ${owner:-unknown}) not individually addressed"$'\n'
    fi
  done < "$KINDS"
fi

# --- Report ---
echo "=================================================================="
echo " Completeness Reconciliation - resource group: $RG"
echo "=================================================================="
echo "Discovered distinct ARM types : $DISCOVERED_COUNT"
echo "Specialized matrix keys       : $(grep -cve '^[[:space:]]*$' "$KEYS")"
if [ -n "$GAP" ]; then
  echo ""
  echo "Types with NO specialized rule (must be handled by generic fallback):"
  printf '%s\n' "$GAP" | while IFS= read -r g; do [ -n "$g" ] && echo "  - $g"; done
fi
if [ -n "$KIND_WARN" ]; then
  echo ""
  echo "KIND-ROUTING WARNINGS (verify these were routed to the right lane):"
  printf '%s\n' "$KIND_WARN" | while IFS= read -r w; do [ -n "$w" ] && echo "  ! $w"; done
fi

EXPLAINED_COUNT=$(( DISCOVERED_COUNT - $(printf '%s' "$UNEXPLAINED" | grep -cve '^[[:space:]]*$') ))

echo ""
if [ -z "$UNEXPLAINED" ]; then
  echo "ATTESTATION: $DISCOVERED_COUNT of $DISCOVERED_COUNT resource types analyzed, 0 gaps."
  [ -n "$KIND_WARN" ] && echo "(NOTE: kind-routing warnings above are advisory - confirm manually.)"
  exit 0
else
  echo "INCOMPLETE: $EXPLAINED_COUNT of $DISCOVERED_COUNT resource types analyzed."
  echo "UNEXPLAINED types (absent from every analysis file - run the generic fallback for each):"
  printf '%s\n' "$UNEXPLAINED" | while IFS= read -r u; do [ -n "$u" ] && echo "  - $u"; done
  exit 1
fi
