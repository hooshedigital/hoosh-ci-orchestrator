import dataclasses
import unittest
from release_readiness import *

class ReadinessTests(unittest.TestCase):
    def setUp(self):
        self.now=200000
        self.r=ReleaseIdentity("fixture-site","a"*40,"b"*64,"c"*64)
        self.e=Evidence(self.r,CHECKS,True,self.now-10,"d"*64)
        self.a=Review(self.r,True,self.now-10,self.now+10,"fixture-review")
        self.p=Preflight(self.r,self.r.baseline,"e"*64,True,True,True,self.now-10)
    def assess(self,**changes):
        args=dict(evidence=self.e,review=self.a,preflight=self.p,now=self.now)
        args.update(changes)
        result=assess(self.r,**args)
        self.assertIs(result["execution_authorized"],False)
        self.assertIs(result["production_deployed"],False)
        return result
    def blocked(self,reason,**changes):
        result=self.assess(**changes)
        self.assertEqual(result["readiness"],"BLOCKED")
        self.assertIn(reason,result["reasons"])
    def test_complete(self):
        self.assertEqual(self.assess()["readiness"],"READY_FOR_INDEPENDENT_OPERATOR_REVIEW")
    def test_no_evidence(self):
        self.blocked("EVIDENCE_MISSING_INVALID_OR_STALE",evidence=None)
    def test_missing_check(self):
        self.blocked("EVIDENCE_MISSING_INVALID_OR_STALE",evidence=dataclasses.replace(self.e,checks=CHECKS-{"security"}))
    def test_failed_checks(self):
        self.blocked("EVIDENCE_MISSING_INVALID_OR_STALE",evidence=dataclasses.replace(self.e,passed=False))
    def test_wrong_commit(self):
        wrong=dataclasses.replace(self.r,commit="f"*40)
        self.blocked("EVIDENCE_MISSING_INVALID_OR_STALE",evidence=dataclasses.replace(self.e,release=wrong))
    def test_wrong_artifact(self):
        wrong=dataclasses.replace(self.r,artifact="f"*64)
        self.blocked("REVIEW_MISSING_INVALID_OR_EXPIRED",review=dataclasses.replace(self.a,release=wrong))
    def test_other_project(self):
        wrong=dataclasses.replace(self.r,project="other-fixture")
        self.blocked("REVIEW_MISSING_INVALID_OR_EXPIRED",review=dataclasses.replace(self.a,release=wrong))
    def test_expired_review(self):
        self.blocked("REVIEW_MISSING_INVALID_OR_EXPIRED",review=dataclasses.replace(self.a,expires_at=self.now))
    def test_no_review(self):
        self.blocked("REVIEW_MISSING_INVALID_OR_EXPIRED",review=None)
    def test_future_evidence(self):
        self.blocked("EVIDENCE_MISSING_INVALID_OR_STALE",evidence=dataclasses.replace(self.e,observed_at=self.now+1))
    def test_stale_evidence(self):
        self.blocked("EVIDENCE_MISSING_INVALID_OR_STALE",evidence=dataclasses.replace(self.e,observed_at=self.now-86401))
    def test_stale_preflight(self):
        self.blocked("PREFLIGHT_MISSING_INVALID_OR_STALE",preflight=dataclasses.replace(self.p,observed_at=self.now-301))
    def test_drift(self):
        self.blocked("ORIGIN_DRIFT",preflight=dataclasses.replace(self.p,live_baseline="f"*64))
    def test_restore(self):
        self.blocked("RESTORE_NOT_VERIFIED",preflight=dataclasses.replace(self.p,restore_verified=False))
    def test_config(self):
        self.blocked("CONFIGURATION_NOT_VERIFIED",preflight=dataclasses.replace(self.p,configuration_verified=False))
    def test_capacity(self):
        self.blocked("CAPACITY_NOT_VERIFIED",preflight=dataclasses.replace(self.p,capacity_ok=False))
    def test_bad_digest(self):
        self.blocked("RESTORE_NOT_VERIFIED",preflight=dataclasses.replace(self.p,backup_digest=""))
    def test_long_approval(self):
        self.blocked("REVIEW_MISSING_INVALID_OR_EXPIRED",review=dataclasses.replace(self.a,expires_at=self.now+3601))
    def test_truthy_not_boolean(self):
        self.blocked("RESTORE_NOT_VERIFIED",preflight=dataclasses.replace(self.p,restore_verified=1))

    def test_invalid_identity_and_matching_invalid_preflight(self):
        for invalid in (None, {}, "bad"):
            with self.subTest(invalid=invalid):
                result=assess(invalid, evidence=None, review=None,
                    preflight=dataclasses.replace(self.p,release=invalid),now=self.now)
                self.assertEqual(result["readiness"],"BLOCKED")
                self.assertIn("INVALID_RELEASE_IDENTITY",result["reasons"])
                self.assertFalse(result["execution_authorized"])
    def test_invalid_clock(self):
        self.blocked("PREFLIGHT_MISSING_INVALID_OR_STALE",now="bad")
