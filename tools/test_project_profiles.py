"""Project profile discovery reports validation limits truthfully."""
from __future__ import annotations

import unittest

from actions.dev_agent import dev_agent
from core.project_profiles import PROFILES, describe_profiles


class ProjectProfileTests(unittest.TestCase):
    def test_static_web_profile_reports_browser_smoke_coverage_and_limits(self):
        profile = next(row for row in PROFILES if row["id"] == "static_web")
        self.assertEqual(profile["state"], "browser_smoke_supported")
        self.assertIn("headless Chromium smoke checks", " ".join(profile["verified_steps"]))
        self.assertIn("full WCAG audit", " ".join(profile["not_verified"]))
        self.assertIn("no OS-level network sandbox", profile["limits"])

    def test_android_and_full_stack_are_not_advertised_as_verified_builds(self):
        profile = next(row for row in PROFILES if row["id"] == "generic_source_draft")
        self.assertEqual(profile["state"], "unverified")
        self.assertIn("android", profile["languages"])
        self.assertIn("Do not advertise", profile["limits"])

    def test_python_and_node_candidate_tests_are_not_presented_as_behavior_verified(self):
        for profile_id in ("python_source", "node_test"):
            profile = next(row for row in PROFILES if row["id"] == profile_id)
            self.assertEqual(profile["state"], "candidate_tests_only")
            self.assertIn("independent behavior acceptance", " ".join(profile["not_verified"]))
            self.assertIn("does not establish", profile["limits"])
        self.assertIn("Checks performed:", describe_profiles())
        self.assertNotIn("Verified here:", describe_profiles())

    def test_react_profile_is_built_with_optional_headless_browser_smoke(self):
        profile = next(row for row in PROFILES if row["id"] == "react_vite_build")
        self.assertEqual(profile["state"], "sandbox_build_with_browser_smoke_when_available")
        self.assertIn("offline npm ci", " ".join(profile["verified_steps"]))
        self.assertIn("optional headless Chromium", " ".join(profile["verified_steps"]))
        self.assertIn("full WCAG audit", " ".join(profile["not_verified"]))
        self.assertIn("marked built", profile["limits"])

    def test_dev_agent_profiles_mode_returns_the_same_status_matrix(self):
        self.assertEqual(dev_agent({"mode": "profiles"}), describe_profiles())


if __name__ == "__main__":
    unittest.main()
