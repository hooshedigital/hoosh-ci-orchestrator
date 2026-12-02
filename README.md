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

The V0.5 coordinator source is installed on the dedicated Hoosh CI host. Its additive evidence-table migration preserved existing queue records. Host validation on 2026-12-02 passed 23 coordinator/scheduler tests and a synthetic Docker end-to-end job; the receipt was accepted, a tampered log was rejected, and the original log was restored and re-verified. The systemd timer and shared Native CI admission lock are separately managed host services.

At the time of this documentation update, the private admission manifest is intentionally empty. This means the scheduler is healthy but has no real project commits admitted. Project intake, per-project dependency images, cryptographically signed attestations, artifact promotion, Production deployment, and automatic rollback remain separate work.

## Operator documentation

- [Local CI worker and evidence](local-ci/README.md)
- [Scheduling, admission policy, and shared lock](local-ci/SCHEDULING.md)

Public workflow evidence: [V0.5 coordinator tests and Docker E2E](https://github.com/hooshedigital/hoosh-ci-orchestrator/actions/runs/46912843070).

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
