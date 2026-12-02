# Hoosh CI Orchestrator

Public, credential-free smoke checks only. This repository does not fetch private source, run private project tests, store source access credentials, or publish private test logs.

Private repository CI must use an independently isolated private worker. Do not configure a private repository token here. If a previous setup added one, remove the repository secret and revoke its token in the account settings.

The manual smoke workflow tests hosted-runner availability only; it is not evidence that any private project passed its tests.

The generic source and synthetic tests for the independent coordinator are documented in [local-ci/README.md](local-ci/README.md) and [local-ci/SCHEDULING.md](local-ci/SCHEDULING.md). The public workflows never receive private project data.
