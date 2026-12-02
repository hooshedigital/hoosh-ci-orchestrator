"""Pure release-readiness evaluation. No deployment, filesystem access or credentials.
Inputs must be supplied by independently trusted control-plane adapters.
This module is advisory and never grants execution permission.
"""
import re
from dataclasses import dataclass

SHA = re.compile(r"[0-9a-f]{40}\Z")
DIGEST = re.compile(r"[0-9a-f]{64}\Z")
PROJECT = re.compile(r"[a-z][a-z0-9-]{0,62}\Z")
CHECKS = frozenset({"build", "unit", "http", "browser", "security", "rollback"})
MAX_EVIDENCE_AGE = 86400
MAX_APPROVAL_AGE = 3600
MAX_PREFLIGHT_AGE = 300

@dataclass(frozen=True)
class ReleaseIdentity:
    project: str
    commit: str
    artifact: str
    baseline: str

@dataclass(frozen=True)
class Evidence:
    release: ReleaseIdentity
    checks: frozenset
    passed: bool
    observed_at: int
    receipt_digest: str

@dataclass(frozen=True)
class Review:
    release: ReleaseIdentity
    approved: bool
    observed_at: int
    expires_at: int
    review_id: str

@dataclass(frozen=True)
class Preflight:
    release: ReleaseIdentity
    live_baseline: str
    backup_digest: str
    restore_verified: bool
    configuration_verified: bool
    capacity_ok: bool
    observed_at: int

def valid_identity(x):
    return (isinstance(x, ReleaseIdentity)
            and all(isinstance(v, str) for v in (x.project,x.commit,x.artifact,x.baseline))
            and PROJECT.fullmatch(x.project) is not None
            and SHA.fullmatch(x.commit) is not None
            and DIGEST.fullmatch(x.artifact) is not None
            and DIGEST.fullmatch(x.baseline) is not None)

def fresh(now, at, maximum):
    return type(now) is int and type(at) is int and 0 <= at <= now and now-at <= maximum

def digest(value):
    return isinstance(value,str) and DIGEST.fullmatch(value) is not None

def assess(release, *, evidence=None, review=None, preflight=None, now):
    """Report deficiencies only. Readiness is not authorization or attestation.

    Trust of evidence, review identity, clock and live observation is an external
    prerequisite. Never accept caller-supplied booleans as proof of that trust.
    """
    reasons = []
    identity_ok = valid_identity(release)
    if not identity_ok:
        reasons.append("INVALID_RELEASE_IDENTITY")
    if (not isinstance(evidence,Evidence) or evidence.release != release
            or evidence.passed is not True
            or not isinstance(evidence.checks,frozenset) or not CHECKS <= evidence.checks
            or not digest(evidence.receipt_digest)
            or not fresh(now,evidence.observed_at,MAX_EVIDENCE_AGE)):
        reasons.append("EVIDENCE_MISSING_INVALID_OR_STALE")
    if (not isinstance(review,Review) or review.release != release
            or review.approved is not True
            or not isinstance(review.review_id,str) or not review.review_id
            or not fresh(now,review.observed_at,MAX_APPROVAL_AGE)
            or type(review.expires_at) is not int
            or not review.observed_at <= now < review.expires_at
            or review.expires_at-review.observed_at > MAX_APPROVAL_AGE):
        reasons.append("REVIEW_MISSING_INVALID_OR_EXPIRED")
    if not identity_ok or not isinstance(preflight,Preflight) or preflight.release != release or not fresh(now,preflight.observed_at,MAX_PREFLIGHT_AGE):
        reasons.append("PREFLIGHT_MISSING_INVALID_OR_STALE")
    else:
        if preflight.live_baseline != release.baseline:
            reasons.append("ORIGIN_DRIFT")
        if not digest(preflight.backup_digest) or preflight.restore_verified is not True:
            reasons.append("RESTORE_NOT_VERIFIED")
        if preflight.configuration_verified is not True:
            reasons.append("CONFIGURATION_NOT_VERIFIED")
        if preflight.capacity_ok is not True:
            reasons.append("CAPACITY_NOT_VERIFIED")
    return {"readiness": "BLOCKED" if reasons else "READY_FOR_INDEPENDENT_OPERATOR_REVIEW",
            "reasons": reasons, "execution_authorized": False, "production_deployed": False}
