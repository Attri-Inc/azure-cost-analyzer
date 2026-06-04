# Security Policy

## Reporting a vulnerability

Please report security issues **privately** — do not open a public GitHub issue.

- Use GitHub's **private vulnerability reporting** (Security → Report a vulnerability) on this
  repository, **or**
- Email **security@attri.ai** with details and steps to reproduce.

We aim to acknowledge reports within 5 business days.

## Scope and threat model

This project is a **read-only** analysis skill for Claude Code:

- The skill and its scripts only **read** from Azure (`list` / `show` / `query` operations,
  Azure Monitor metrics, Cost Management, and the public Azure Retail Prices API). They never
  create, update, or delete Azure resources.
- Remediation commands in the generated report are **emitted as text marked `[UNVERIFIED]`** for
  a human to review and run — the skill never executes them.
- The scripts run locally and act on the credentials of the user who runs them (`az login`).
  They do not transmit your data anywhere except to the Azure APIs and the public Retail Prices
  endpoint.

Relevant hardening already in place: scripts use `set -euo pipefail`, resolve helper paths
relative to the script (not the caller's CWD), scope Azure Resource Graph queries to a single
subscription, and degrade gracefully when optional permissions are missing.

## Handling of your Azure data

- The generated reports contain **real data about your environment** (subscription IDs, resource
  names, private IPs, domains). They are written to `~/azure-cost-analysis/` **outside** this
  repository and must never be committed. The repository's `.gitignore` also blocks the common
  output filename patterns as a safeguard — keep it intact.
- Never commit secrets, `.env` files, certificates, or generated reports to this repository.

## Supported versions

This is an actively maintained skill; security fixes are applied to the latest `main`.
