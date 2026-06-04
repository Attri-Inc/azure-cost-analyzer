# Verification Checks (Phase 6 — Evidence-Based Verification Gate)

The gate ([`../scripts/verify-findings.sh`](../scripts/verify-findings.sh)) **independently re-proves every destructive finding against live Azure (read-only) before the report is written.** It exists so the report can never tell the user to delete something that hasn't been proven safe — the worst outcome a user can act on is *INVESTIGATE*, never a wrong delete.

## Contract

- **Input:** `~/azure-cost-analysis/<RG>-findings.jsonl` — one JSON object per proposed action, emitted by the analysis agents:
  ```json
  {"id":"F1","action":"DELETE","type":"microsoft.network/privateendpoints","name":"pe-foo","resourceId":"/subscriptions/.../pe-foo","savings":7.30,"claim":"orphaned"}
  ```
  `action` ∈ `KEEP | OPTIMIZE | DELETE | ARCHIVE | MIGRATE | CONSOLIDATE | INVESTIGATE | DOWNGRADE | REDUNDANCY_DOWNGRADE | RETENTION_REDUCE`.
- **Output:** `~/azure-cost-analysis/<RG>-verification.jsonl` (verdict + evidence per finding) and a human table.
- **Verdicts:** `VERIFIED_SAFE` · `NEEDS_CONFIRMATION` · `REJECTED` · `NOT_APPLICABLE` (non-destructive).
- **Exit:** `0` = every destructive finding is `VERIFIED_SAFE`; `1` = at least one is not (orchestrator must demote it).

## Verdict → disposition mapping (auto-demotion)

| Verdict | Meaning | Report disposition |
|---|---|---|
| `VERIFIED_SAFE` | All automated dependency proofs passed | Stays **DELETE / OPTIMIZE** (actionable) |
| `NEEDS_CONFIRMATION` | Looks safe; a residual risk can't be auto-proven | **INVESTIGATE** (+ evidence + the confirm step) |
| `REJECTED` | A dependency proves it is in use | **KEEP** (do not recommend) |

**Principle:** only `VERIFIED_SAFE` is allowed in the report's *DELETE action view*. Everything else is demoted.

## Per-action proofs

| Action / type | Proof (all read-only) | `VERIFIED_SAFE` when… | Always caps at… |
|---|---|---|---|
| **DELETE** Private Endpoint | (a) no private-DNS A-record in the RG resolves to its NIC IP; (b) no web-app appsetting/connection-string references the IP/FQDN; (c) a sibling PE serves the same target+subresource | — | **NEEDS_CONFIRMATION** (external/hardcoded refs can't be proven absent; connectivity is high-consequence) |
| **DELETE** Private DNS zone | count of non-SOA/NS records | 0 resolvable records | VERIFIED_SAFE |
| **DELETE** Public IP | `ipConfiguration` null **and** `natGateway` null | unassociated | VERIFIED_SAFE |
| **DELETE** Managed Disk | `diskState == Unattached` **and** `managedBy == null`; report snapshot count | unattached + unmanaged (snapshot-first advised) | VERIFIED_SAFE (with snapshot caveat) |
| **DELETE** NIC | `virtualMachine == null` | — | NEEDS_CONFIRMATION (likely PE-managed — delete the PE, not the NIC) |
| **DELETE** NSG / Route table | subnet + NIC association counts | 0 associations | VERIFIED_SAFE |
| **OPTIMIZE** ACR → Basic | geo-replicas (via Resource Graph), private-endpoint count, used GB | 0 geo-replicas, 0 PEs, < 10 GB | VERIFIED_SAFE (reversible; note Basic throughput) |
| **DOWNGRADE / REDUNDANCY_DOWNGRADE / RETENTION_REDUCE** | inherently business/DR-dependent | — | NEEDS_CONFIRMATION (RPO/DR sign-off) |
| anything else (generic) | CanNotDelete lock check | — | NEEDS_CONFIRMATION (manual dependency review; rejected if a lock exists) |

## Extending the gate

When you add a new specialized analyzer that can recommend a destructive action, add a matching proof function in `verify-findings.sh` and a row here. Default any unmapped destructive type to the **generic guard** (lock check + manual review) so it can never be auto-marked safe.

## Honest limits (why this is not literally "100%")

The gate eliminates every dependency it can **discover via the Azure control plane**: DNS records, resource associations, locks, app configuration, geo-replication. It **cannot** see: hardcoded IPs/FQDNs in application code or external systems, references from other subscriptions/tenants, or out-of-band runbooks. Those are exactly why connectivity deletes cap at `NEEDS_CONFIRMATION`. Net guarantee: **the report never presents an unproven destructive action as actionable** — so following it cannot cause a delete the skill hasn't evidenced.
