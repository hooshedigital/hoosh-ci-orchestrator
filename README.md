# Hoosh CI Orchestrator

Public, credential-free smoke checks only. This repository does not fetch private source, run private project tests, store source access credentials, or publish private test logs.

Private repository CI must use an independently isolated private worker. Do not configure a private repository token here. If a previous setup added one, remove the repository secret and revoke its token in the account settings.

The manual smoke workflow tests hosted-runner availability only; it is not evidence that any private project passed its tests.
