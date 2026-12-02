# Hoosh CI Orchestrator

Public source for the bounded local CI coordinator and credential-free synthetic verification. Never commit private project source, CI logs, receipts, access tokens, deployment credentials, or host-specific state here.

## What this repository provides

- **GitHub Actions:** hosted workflows validate the public coordinator source, security boundaries, documentation, and synthetic test fixtures. A green public workflow is not evidence that a private application or production deployment passed.
- **Hoosh Local CI:** an operator-controlled Linux scheduler and worker that execute a fixed Python unittest profile against an exact, locally approved Git commit.
- **Native CI coordination:** the local worker and enrolled Native CI profiles use a root-owned, nonblocking host mutex. GitHub-hosted Actions jobs do not use that host mutex.
- **Evidence receipts (V0.5):** a passing local job stores the exact commit, immutable image digest, worker/profile hashes, bounded log SHA-256, result, and receipt digest. The local receipt command checks the record and log again. This is local integrity evidence, not a cryptographic signature against a privileged host administrator and not permission to deploy.

## Execution and safety model

The local worker exports only the pinned commit (not modified or untracked worktree files) and runs the fixed test profile inside an already-present Docker image identified by immutable digest. The container runs without network access, Docker socket, or deployment credentials; it has read-only source/root mounts, bounded writable tmpfs, non-root identity, no Linux capabilities, and CPU/RAM/PID/runtime/log limits. Dependencies must already be included in the reviewed image. Image-layer reuse is the dependency cache; there is no unrestricted shared package cache.

The scheduler accepts only an owner-controlled private manifest of absolute approved checkout paths, exact 40-character commit IDs, and immutable image digests. It does not poll GitHub, follow branch names, fetch private source, accept arbitrary commands, or deploy. A separate operator process must update the manifest after reviewing the project and commit.

## Current operational boundary

The V0.5 coordinator source was installed on the dedicated Hoosh CI host and validated on 2026-12-02. V0.6 adds two code-owned test profiles (`python-tests` and `local-ci-tests`) and is merged on `main` at `1c24f8a902f763a1d149fec536626f8df6c53f21`. GitHub Actions run [46934265183](https://github.com/hooshedigital/hoosh-ci-orchestrator/actions/runs/46934265183) passed 25 unit tests and the synthetic Docker end-to-end acceptance, including receipt generation and tampered-log rejection. **Host rollout of V0.6 has not yet been verified**; it requires a fresh owner-approved host session.

At the time of this documentation update, the private admission manifest is intentionally empty. This means the scheduler is healthy but has no real project commits admitted. Project intake, per-project dependency images, cryptographically signed attestations, artifact promotion, Production deployment, and automatic rollback remain separate work.

## V0.6 project test profiles\n\nTwo fixed, code-owned profiles are available: `python-tests` discovers `tests/test_*.py`, and `local-ci-tests` discovers `local-ci/test_*.py`. The manifest may select only these identifiers; it cannot provide shell commands, paths, or arbitrary arguments. The selected profile and fixed script hash are bound into the receipt. Existing V0.5 records are migrated additively. These profiles do not enroll projects automatically.\n\n## Operator documentation

- [Local CI worker and evidence](local-ci/README.md)
- [Scheduling, admission policy, and shared lock](local-ci/SCHEDULING.md)

Public workflow evidence: [V0.6 coordinator tests and Docker E2E](https://github.com/hooshedigital/hoosh-ci-orchestrator/actions/runs/46934265183).

---

## شناسه و راهنمای پروژه

| موضوع | توضیح |
|---|---|
| دسته | هماهنگ‌کننده CI و کنترل کیفیت |
| هدف | اجرای آزمون‌های عمومی مصنوعی و فراهم‌کردن سورس موتور CI خصوصی |
| مرز امنیتی | هیچ سورس خصوصی، گزارش خام، توکن یا اطلاعات استقرار نباید وارد این مخزن شود |
| وضعیت V0.5 | نصب و آزمون محلی انجام شده؛ پذیرش پروژه‌های واقعی هنوز وابسته به سیاست مالک است |
| گام بعدی | اتصال کنترل‌شده پروژه‌های مجاز، سپس طراحی انتشار و بازگشت امن |

**تذکر:** سبز بودن GitHub Actions عمومی، به‌تنهایی به معنای تأیید همه پروژه‌های خصوصی یا آماده‌بودن استقرار Production نیست.
