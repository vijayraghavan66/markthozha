"""Project profile discovery reports validation limits truthfully."""
from __future__ import annotations

import unittest

from actions.dev_agent import dev_agent
from core.project_profiles import PROFILES, describe_profiles


class ProjectProfileTests(unittest.TestCase):
    def test_static_web_is_previewable_but_interactions_are_unverified(self):
        profile = next(row for row in PROFILES if row["id"] == "static_web")
        self.assertEqual(profile["state"], "previewable")
        self.assertIn("automated browser interactions", profile["not_verified"])

    def test_android_and_full_stack_are_not_advertised_as_verified_builds(self):
        profile = next(row for row in PROFILES if row["id"] == "generic_source_draft")
        self.assertEqual(profile["state"], "unverified")
        self.assertIn("android", profile["languages"])
        self.assertIn("Do not advertise", profile["limits"])

    def test_react_profile_is_built_but_not_browser_verified(self):
        profile = next(row for row in PROFILES if row["id"] == "react_vite_build")
        self.assertEqual(profile["state"], "sandbox_build_on_macos")
        self.assertIn("offline npm ci", " ".join(profile["verified_steps"]))
        self.assertIn("browser runtime behavior", profile["not_verified"])
        self.assertIn("marked built, not browser-verified", profile["limits"])

    def test_dev_agent_profiles_mode_returns_the_same_status_matrix(self):
        self.assertEqual(dev_agent({"mode": "profiles"}), describe_profiles())


if __name__ == "__main__":
    unittest.main()
