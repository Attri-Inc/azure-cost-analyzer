# Contributing

Thanks for your interest in improving the Azure Resource Group Cost Analyzer skill!

## Ground rules

- This is a **read-only** analysis skill. Contributions must never add code that creates,
  updates, or deletes Azure resources. Remediation is emitted as `[UNVERIFIED]` text for humans.
- Never commit secrets, `.env` files, certificates, or generated reports. The skill writes
  output to `~/azure-cost-analysis/` (outside the repo); `.gitignore` guards the output patterns.
- By contributing, you agree your contributions are licensed under the project's
  [Apache-2.0 license](LICENSE).

## Development setup

```bash
# Lint every script (must be clean)
shellcheck scripts/*.sh

# The skill's gates (run against a real resource group you own)
bash scripts/az-preflight-check.sh <rg>   # env validation + inventory seed
bash scripts/reconcile.sh        <rg>     # completeness gate (exit 0 = 0 gaps)
bash scripts/verify-findings.sh  <rg>     # verification gate
bash scripts/ssot-gate.sh        <rg>     # report SSOT-completeness gate
```

## Maintenance invariants (please keep these true)

1. **Coverage matrix ↔ keys in sync.** When you add a specialized analyzer rule, add the matching
   row in `references/resource-coverage-matrix.md` **and** a key in `references/matrix-keys.txt`
   (only for ARM types that Resource Graph actually returns from `distinct type`). Keys must be
   unique, lowercased ARM types, each owned by exactly one of the five agents.
2. **Verification proofs.** Any new analyzer that can recommend a destructive action needs a
   matching proof in `scripts/verify-findings.sh` and a row in `references/verification-checks.md`.
   Unmapped destructive types fall to the generic guard and can never be auto-marked safe.
3. **Scripts stay portable & safe.** `set -euo pipefail`, resolve paths relative to the script,
   scope Resource Graph queries with `--subscriptions`, validate the RG argument, and keep
   `shellcheck` clean. Pair macOS `date -v` with the GNU `date -d` form.
4. **Cost claims stay honest.** Never invent prices; label estimates and point to the live Azure
   Retail Prices API / Cost Management. Don't overstate guarantees.

## Pull requests

- Branch naming: `feature/<desc>`, `fix/<desc>`, `chore/<desc>`.
- Keep PRs focused; include a short description and a test note (which RG/gate you ran).
- Ensure `shellcheck scripts/*.sh` passes and the gates still behave as expected.

## Reporting bugs / security

- Functional bugs: open a GitHub issue with repro steps.
- Security issues: **do not** open a public issue — see [SECURITY.md](SECURITY.md).
