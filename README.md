# Hoosh CI Orchestrator

Public, credential-free smoke checks only. This repository does not fetch private source, run private project tests, store source access credentials, or publish private test logs.

Private repository CI must use an independently isolated private worker. Do not configure a private repository token here. If a previous setup added one, remove the repository secret and revoke its token in the account settings.

The manual smoke workflow tests hosted-runner availability only; it is not evidence that any private project passed its tests.

The generic source and synthetic tests for the independent coordinator are documented in [local-ci/README.md](local-ci/README.md) and [local-ci/SCHEDULING.md](local-ci/SCHEDULING.md). The public workflows never receive private project data.


---

## شناسه پروژه و راهنمای نگهداری | Project orientation

| موضوع | توضیح |
|---|---|
| دسته / Category | هماهنگ‌کننده CI / CI orchestration |
| هدف / Purpose | مخزن عمومی برای آزمون‌های مصنوعی و بررسی عمومی CI؛ مستندات هماهنگ‌کننده مستقل در local-ci. |
| وضعیت مستند / Evidence boundary | Smoke check عمومی، اثبات تست پروژه خصوصی نیست. |
| اولویت بعدی / Next priority | حفظ جداسازی worker خصوصی؛ آزمون مستقل زمان‌بندی و گزارش‌دهی بدون انتشار داده خصوصی. |

**Public boundary:** No private project information, credentials or logs belong in this repository.

این بخش در 2026-12-02 از مستندات موجود تهیه شده است؛ هیچ نتیجه جدید build، تست یا استقرار ادعا نمی‌شود.

**English:** Existing documentation is preserved. Validate source provenance, test results and release evidence independently. Do not commit credentials or private data; production changes require separate approval.
