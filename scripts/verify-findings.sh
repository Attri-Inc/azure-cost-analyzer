#!/usr/bin/env bash
#
# Azure Cost Analyzer - Evidence-Based Verification Gate (Phase 6)
#
# Independently re-proves every DESTRUCTIVE finding against live Azure (read-only) BEFORE the
# report is produced. Any destructive action that cannot be PROVEN safe is auto-demoted to
# INVESTIGATE, so the report never tells the user to delete something unverified.
#
# Input : ~/azure-cost-analysis/<RG>-findings.jsonl  (one JSON object per line)
#         required fields: {"id","action","type","name"}   optional: {"resourceId","savings","claim"}
#         action in: DELETE | DOWNGRADE | REDUNDANCY_DOWNGRADE | RETENTION_REDUCE | OPTIMIZE | KEEP | ...
# Output: ~/azure-cost-analysis/<RG>-verification.jsonl + a human table on stdout
# Verdicts: VERIFIED_SAFE | NEEDS_CONFIRMATION | REJECTED  (non-destructive actions -> NOT_APPLICABLE)
# Exit   : 0 = no destructive finding left unproven   1 = >=1 destructive finding not VERIFIED_SAFE
#          2 = missing inputs
#
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Attri Inc.

set -uo pipefail

RG="${1:-}"
[ -z "$RG" ] && { echo "FATAL: usage: verify-findings.sh <resource-group>" >&2; exit 2; }
[[ "$RG" =~ ^[A-Za-z0-9._()-]{1,90}$ ]] || { echo "FATAL: invalid resource group name: $RG" >&2; exit 2; }
SUB_ID=$(az account show --query id -o tsv 2>/dev/null || true)
[ -z "$SUB_ID" ] && { echo "FATAL: not logged in (az account show failed)" >&2; exit 2; }

OUT="$HOME/azure-cost-analysis"
FINDINGS="$OUT/$RG-findings.jsonl"
VERI="$OUT/$RG-verification.jsonl"
[ -s "$FINDINGS" ] || { echo "FATAL: findings file missing/empty: $FINDINGS" >&2; exit 2; }
: > "$VERI"

DESTRUCTIVE_UNPROVEN=0
ROWS=()

emit() { # id action name verdict evidence
  ROWS+=("$1|$2|$3|$4|$5")
  printf '{"id":"%s","action":"%s","name":"%s","verdict":"%s","evidence":"%s"}\n' \
    "$1" "$2" "$3" "$4" "$(printf '%s' "$5" | sed 's/"/\\"/g')" >> "$VERI"
}

# --- per-action proofs (all read-only) ---

verify_pe_delete() { # name -> verdict|evidence  (private endpoint safe to delete?)
  # NOTE: PE deletes are HIGH-CONSEQUENCE (break private connectivity if wrong) and an external
  # hardcoded reference cannot be proven absent, so this NEVER returns VERIFIED_SAFE - the best
  # outcome is NEEDS_CONFIRMATION with strong "very likely orphaned" evidence.
  local name="$1" ip fqdn target grp dnsHit="" refs="" sibling=0 tlc rest sn st sg
  az network private-endpoint show -g "$RG" -n "$name" >/dev/null 2>&1 || { echo "NEEDS_CONFIRMATION|PE '$name' not found (already gone or wrong name)"; return; }
  ip=$(az network private-endpoint show -g "$RG" -n "$name" --query "customDnsConfigs[0].ipAddresses[0]" -o tsv 2>/dev/null || true)
  fqdn=$(az network private-endpoint show -g "$RG" -n "$name" --query "customDnsConfigs[0].fqdn" -o tsv 2>/dev/null || true)
  grp=$(az network private-endpoint show -g "$RG" -n "$name" --query "privateLinkServiceConnections[0].groupIds[0]" -o tsv 2>/dev/null || true)
  target=$(az network private-endpoint show -g "$RG" -n "$name" --query "privateLinkServiceConnections[0].privateLinkServiceId" -o tsv 2>/dev/null || true)
  [ -z "$ip" ] && { echo "NEEDS_CONFIRMATION|could not resolve PE NIC IP for '$name'"; return; }
  tlc=$(printf '%s' "$target" | tr '[:upper:]' '[:lower:]')
  # 1) Is any private-DNS A-record pointing at this PE's IP? (=> in active DNS use)
  while IFS= read -r z; do
    [ -z "$z" ] && continue
    if az network private-dns record-set a list -g "$RG" -z "$z" --query "[].aRecords[].ipv4Address" -o tsv 2>/dev/null | grep -qx "$ip"; then
      dnsHit="$z"; break
    fi
  done < <(az network private-dns zone list -g "$RG" --query "[].name" -o tsv 2>/dev/null)
  # 2) Does any web app's settings/connection-strings reference this IP or FQDN? (=> hardcoded use)
  while IFS= read -r app; do
    [ -z "$app" ] && continue
    if az webapp config appsettings list -g "$RG" -n "$app" -o tsv 2>/dev/null | grep -qiF "$ip"; then refs="${refs}${app}(appsettings) "; fi
    if [ -n "$fqdn" ] && az webapp config appsettings list -g "$RG" -n "$app" -o tsv 2>/dev/null | grep -qiF "$fqdn"; then refs="${refs}${app}(appsettings-fqdn) "; fi
    if az webapp config connection-string list -g "$RG" -n "$app" -o tsv 2>/dev/null | grep -qiF "$ip"; then refs="${refs}${app}(connstr) "; fi
  done < <(az webapp list -g "$RG" --query "[].name" -o tsv 2>/dev/null)
  # 3) Does a SIBLING PE serve the same target+subresource (case-insensitive) so connectivity survives?
  while IFS= read -r row; do
    [ -z "$row" ] && continue
    sn="${row%%|*}"; rest="${row#*|}"; st="${rest%%|*}"; sg="${rest##*|}"
    [ "$sn" = "$name" ] && continue
    if [ "$(printf '%s' "$st" | tr '[:upper:]' '[:lower:]')" = "$tlc" ] && [ "$sg" = "$grp" ]; then sibling=$((sibling+1)); fi
  done < <(az network private-endpoint list -g "$RG" --query "[].[name, privateLinkServiceConnections[0].privateLinkServiceId, privateLinkServiceConnections[0].groupIds[0]]" -o tsv 2>/dev/null | awk -F'\t' '{print $1"|"$2"|"$3}')
  # verdict
  if [ -n "$dnsHit" ]; then echo "REJECTED|DNS A-record in zone '$dnsHit' resolves to $ip - PE is IN ACTIVE USE, do NOT delete"; return; fi
  if [ -n "$refs" ]; then echo "REJECTED|referenced by app config: ${refs}- in use"; return; fi
  if [ "$sibling" -ge 1 ]; then
    echo "NEEDS_CONFIRMATION|VERY LIKELY ORPHANED: no DNS A-record and no in-RG app-config reference to $ip, and a sibling PE serves '$grp' on the same target (connectivity preserved). Confirm no external/hardcoded client uses $ip, then delete"
  else
    echo "NEEDS_CONFIRMATION|no DNS/app reference to $ip, but this is the ONLY PE for '$grp' on the target - deleting removes private connectivity. Manual review required"
  fi
}

verify_dnszone_delete() { # zone -> verdict|evidence
  local zone="$1" recs links
  az network private-dns zone show -g "$RG" -n "$zone" >/dev/null 2>&1 || { echo "NEEDS_CONFIRMATION|zone '$zone' not found"; return; }
  recs=$(az network private-dns record-set list -g "$RG" -z "$zone" --query "length([?type!='Microsoft.Network/privateDnsZones/SOA' && type!='Microsoft.Network/privateDnsZones/NS'])" -o tsv 2>/dev/null || echo "?")
  links=$(az network private-dns link vnet list -g "$RG" -z "$zone" --query "length(@)" -o tsv 2>/dev/null || echo "?")
  if [ "$recs" = "0" ]; then
    echo "VERIFIED_SAFE|zone has 0 resolvable records (only SOA/NS); $links vnet link(s) removed with it. Safe to delete"
  else
    echo "REJECTED|zone has $recs live record(s) - may be resolving clients, do NOT delete"
  fi
}

verify_publicip_delete() { # name -> verdict|evidence
  local name="$1" cfg nat
  cfg=$(az network public-ip show -g "$RG" -n "$name" --query "ipConfiguration.id" -o tsv 2>/dev/null || echo "")
  nat=$(az network public-ip show -g "$RG" -n "$name" --query "natGateway.id" -o tsv 2>/dev/null || echo "")
  if [ -z "$cfg" ] && [ -z "$nat" ]; then echo "VERIFIED_SAFE|public IP is unassociated (no ipConfiguration, no NAT gateway)"; else echo "REJECTED|public IP is associated (ipConfig='${cfg:-none}', nat='${nat:-none}') - in use"; fi
}

verify_disk_delete() { # name -> verdict|evidence
  local name="$1" state mby snaps
  state=$(az disk show -g "$RG" -n "$name" --query "diskState" -o tsv 2>/dev/null || echo "")
  mby=$(az disk show -g "$RG" -n "$name" --query "managedBy" -o tsv 2>/dev/null || echo "")
  [ -z "$state" ] && { echo "NEEDS_CONFIRMATION|disk '$name' not found"; return; }
  if [ "$state" = "Unattached" ] && [ -z "$mby" ]; then
    snaps=$(az snapshot list -g "$RG" --query "length([?creationData.sourceResourceId!=null])" -o tsv 2>/dev/null || echo "?")
    echo "VERIFIED_SAFE|disk is Unattached and managedBy=null. SNAPSHOT FIRST (existing snapshots in RG: ${snaps}); deletion is irreversible"
  else
    echo "REJECTED|disk state='$state' managedBy='${mby:-none}' - attached/in-use, do NOT delete"
  fi
}

verify_nic_delete() { # name -> verdict|evidence
  local name="$1" vm
  vm=$(az network nic show -g "$RG" -n "$name" --query "virtualMachine.id" -o tsv 2>/dev/null || echo "")
  if [ -z "$vm" ]; then echo "NEEDS_CONFIRMATION|NIC has no VM, but may belong to a Private Endpoint (auto-managed) - delete the PE, not the NIC"; else echo "REJECTED|NIC attached to VM '$vm' - in use"; fi
}

verify_nsg_or_rt_delete() { # type name -> verdict|evidence
  local t="$1" name="$2" subs nics
  if printf '%s' "$t" | grep -qi 'networksecuritygroups'; then
    subs=$(az network nsg show -g "$RG" -n "$name" --query "length(subnets)" -o tsv 2>/dev/null || echo "?")
    nics=$(az network nsg show -g "$RG" -n "$name" --query "length(networkInterfaces)" -o tsv 2>/dev/null || echo "?")
  else
    subs=$(az network route-table show -g "$RG" -n "$name" --query "length(subnets)" -o tsv 2>/dev/null || echo "?")
    nics=0
  fi
  if [ "$subs" = "0" ] && [ "$nics" = "0" ]; then echo "VERIFIED_SAFE|no subnet/NIC associations"; else echo "REJECTED|associated (subnets=$subs nics=$nics) - in use"; fi
}

verify_acr_downgrade() { # name -> verdict|evidence  (Standard->Basic safe? reversible)
  local name="$1" home georep pe usedGB
  # Guard: ACR names are alphanumeric (5-50). Reject anything else before it reaches a KQL literal.
  [[ "$name" =~ ^[A-Za-z0-9]{1,80}$ ]] || { echo "NEEDS_CONFIRMATION|registry name '$name' has unexpected characters - manual review"; return; }
  home=$(az acr show -n "$name" --query location -o tsv 2>/dev/null || echo "")
  # geo-replicas via Resource Graph (the `az acr replication list` CLI emits non-JSON intermittently)
  georep=$(az graph query -q "Resources | where type =~ 'microsoft.containerregistry/registries/replications' | where id contains '/registries/$name/' | where location !~ '$home' | summarize c=count()" \
    --subscriptions "$SUB_ID" --query "data[0].c" -o tsv 2>/dev/null || echo "?")
  pe=$(az acr show -n "$name" --query "length(privateEndpointConnections)" -o tsv 2>/dev/null || echo "?")
  usedGB=$(az acr show-usage -n "$name" --query "value[?name=='Size'].currentValue | [0]" -o tsv 2>/dev/null | awk 'NR==1{printf "%.2f",$1/1073741824}')
  if [ "$georep" = "0" ] && [ "$pe" = "0" ] && [ -n "$usedGB" ] && awk "BEGIN{exit !(${usedGB} < 10)}"; then
    echo "VERIFIED_SAFE|0 geo-replicas, 0 private endpoints, ${usedGB} GB < 10 GB Basic limit (reversible SKU change). Note: Basic has lower throughput - validate CI/CD pull rate"
  else
    echo "NEEDS_CONFIRMATION|geo-replicas=$georep privateEndpoints=$pe used=${usedGB:-?}GB - one or more may block a safe Basic downgrade"
  fi
}

generic_delete_guard() { # type name -> verdict|evidence  (lock + recent-activity check)
  local t="$1" name="$2" locks
  locks=$(az lock list -g "$RG" --query "length([?level=='CanNotDelete'])" -o tsv 2>/dev/null || echo "?")
  if [ "${locks:-0}" != "0" ]; then echo "REJECTED|a CanNotDelete lock exists in the RG - resolve locks before any deletion"; return; fi
  echo "NEEDS_CONFIRMATION|no automated proof rule for type '$t' delete - manual dependency review required (no CanNotDelete lock present)"
}

# --- main loop ---
while IFS= read -r line; do
  [ -z "$line" ] && continue
  id=$(printf '%s' "$line" | jq -r '.id // "?"')
  action=$(printf '%s' "$line" | jq -r '.action // "?"' | tr '[:lower:]' '[:upper:]')
  type=$(printf '%s' "$line" | jq -r '.type // ""' | tr '[:upper:]' '[:lower:]')
  name=$(printf '%s' "$line" | jq -r '.name // "?"')

  case "$action" in
    KEEP|OPTIMIZE|INVESTIGATE|ARCHIVE|MIGRATE|CONSOLIDATE)
      # OPTIMIZE that is a tier/redundancy downgrade still needs proof; treat ACR specially below
      if [ "$action" = "OPTIMIZE" ] && printf '%s' "$type" | grep -qi 'containerregistry/registries'; then
        res=$(verify_acr_downgrade "$name")
      else
        res="NOT_APPLICABLE|non-destructive action ($action) - no deletion proof required"
      fi
      ;;
    DELETE|REMOVE)
      case "$type" in
        *privateendpoints) res=$(verify_pe_delete "$name") ;;
        *privatednszones) res=$(verify_dnszone_delete "$name") ;;
        *publicipaddresses) res=$(verify_publicip_delete "$name") ;;
        microsoft.compute/disks) res=$(verify_disk_delete "$name") ;;
        *networkinterfaces) res=$(verify_nic_delete "$name") ;;
        *networksecuritygroups|*routetables) res=$(verify_nsg_or_rt_delete "$type" "$name") ;;
        *) res=$(generic_delete_guard "$type" "$name") ;;
      esac
      ;;
    DOWNGRADE|REDUNDANCY_DOWNGRADE|RETENTION_REDUCE)
      res="NEEDS_CONFIRMATION|$action is destructive/irreversible-ish - requires owner sign-off (prod RPO/DR, data durability)"
      ;;
    *)
      res="NEEDS_CONFIRMATION|unknown action '$action'"
      ;;
  esac

  verdict="${res%%|*}"; evidence="${res#*|}"
  emit "$id" "$action" "$name" "$verdict" "$evidence"
  # destructive actions must be VERIFIED_SAFE, else flag for auto-demotion
  case "$action" in
    DELETE|REMOVE|DOWNGRADE|REDUNDANCY_DOWNGRADE|RETENTION_REDUCE)
      [ "$verdict" != "VERIFIED_SAFE" ] && DESTRUCTIVE_UNPROVEN=$((DESTRUCTIVE_UNPROVEN+1)) ;;
  esac
done < "$FINDINGS"

# --- report ---
echo "=================================================================="
echo " Evidence-Based Verification - resource group: $RG"
echo "=================================================================="
printf '%-5s %-10s %-34s %-18s %s\n' "ID" "ACTION" "RESOURCE" "VERDICT" "EVIDENCE"
for r in "${ROWS[@]}"; do
  IFS='|' read -r i a n v e <<< "$r"
  printf '%-5s %-10s %-34s %-18s %s\n' "$i" "$a" "${n:0:34}" "$v" "$e"
done
echo ""
echo "Verification file: $VERI"
if [ "$DESTRUCTIVE_UNPROVEN" -eq 0 ]; then
  echo "RESULT: all destructive findings are VERIFIED_SAFE (or none present)."
  exit 0
else
  echo "RESULT: $DESTRUCTIVE_UNPROVEN destructive finding(s) NOT proven safe -> the orchestrator MUST demote these to INVESTIGATE before writing the report (do not present them as actionable DELETE)."
  exit 1
fi
