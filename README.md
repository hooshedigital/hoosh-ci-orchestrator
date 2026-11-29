# Hoosh zero-cost CI orchestrator

This repository is intended to be **public and contain only this workflow and its documentation**. It must never contain a copy, mirror, artifact, cache, or log excerpt of the private `hooshedigital/hoosh-mcp-source` source.

## Why this design

GitHub's standard hosted runners are free for public repositories. This workflow runs in this public orchestrator repository, checks out the selected commit from the private source repository with a narrowly scoped fine-grained token, and runs the existing regression suites on GitHub-hosted Ubuntu runners. The private source repository remains private.

Official billing reference: https://docs.github.com/en/billing/concepts/product-billing/github-actions

## One-time setup

1. Create a new repository named `hoosh-ci-orchestrator` under `hooshedigital` and set visibility to **Public**. Do not change the visibility of `hoosh-mcp-source`.
2. Copy this template's `.github/workflows/hoosh-private-source-ci.yml` to the new repository at `.github/workflows/hoosh-private-source-ci.yml`.
3. Create a fine-grained personal access token scoped to **only** `hooshedigital/hoosh-mcp-source`. Grant:
   - Repository permissions: `Contents: Read-only`
   - Repository permissions: `Commit statuses: Read and write`
   - No Administration, Actions, Workflows, Contents write, Secrets, or Metadata write permissions.
   - Set a short expiration (30–90 days) and rotate it when needed.
4. In the new public repository, open Settings → Secrets and variables → Actions → New repository secret. Name it `SOURCE_REPO_TOKEN` and paste the token there. Never send the token in chat, commit it, or put it in workflow YAML.
5. Restrict write access to this public orchestrator repository to the owner/trusted maintainers. Do not enable `pull_request`, `pull_request_target`, or other untrusted-event triggers in this repository. The workflow intentionally uses only `workflow_dispatch` and a scheduled run.
6. Run Actions → Hoosh private-source CI → Run workflow. Select `main` or a trusted branch/commit from the private source repository.

## What runs

- Repository preflight, MCP triad release builder, Ed25519 attestation and replay-protection tests.
- Auth0/Plan B boundary tests, relay, backup, owner-broker and maintenance-script regressions.
- PARSA V22 portable acceptance with hash-locked, wheel-only dependencies.
- Gitleaks source scan with checksum verification.
- MCP SDK 2 transport/JWKS tests.
- Release-reporting unit test.

A separate job publishes one aggregate commit status named `Hoosh Public CI / aggregate` back to the exact private source commit. The source token is not passed into test commands. Checkout uses `persist-credentials: false`; tests run without the token in their environment. The status-publishing job runs on a fresh runner and does not check out or execute private source code.

## Security boundaries

- No private source is uploaded as a public artifact or cached.
- No production credentials, SSH keys, deployment tokens, or host access are used.
- The private source repository is never made public.
- The token has access only to the single private source repository and only the permissions listed above.
- The workflow does not deploy or publish releases.
- The aggregate status is informational until the owner explicitly adds it as a required status check in branch protection.

## Limits

The scheduled run tests `main`; use manual dispatch to test a PR branch or exact commit. Automatic PR event forwarding can be added later using a narrowly scoped GitHub App/webhook. The private repository's blocked Actions workflows may continue to show a billing annotation; the independent public workflow is the replacement CI path.
