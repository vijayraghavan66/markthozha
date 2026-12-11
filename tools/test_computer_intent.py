import unittest

from core.computer_intent import explicit_text_target, simple_app_launch


class SimpleAppLaunchTests(unittest.TestCase):
    def test_explicit_single_app_launch_is_routed_locally(self):
        self.assertEqual(simple_app_launch("Open Calculator"), "Calculator")
        self.assertEqual(simple_app_launch("Please launch TextEdit."), "TextEdit")
        self.assertEqual(simple_app_launch("start Spotify"), "Spotify")

    def test_compound_or_non_launch_requests_stay_on_normal_tool_path(self):
        self.assertIsNone(simple_app_launch("Open YouTube and play some songs"))
        self.assertIsNone(simple_app_launch("Switch to Calculator"))
        self.assertIsNone(simple_app_launch("Open https://example.com"))
        self.assertIsNone(simple_app_launch("Calculate 27 times 13"))

    def test_explicit_target_is_recovered_from_textedit_typing_request(self):
        self.assertEqual(
            explicit_text_target(
                "Type this sentence in TextEdit: This is a harmless test."),
            "TextEdit",
        )
        self.assertIsNone(explicit_text_target("Type Hello there."))
        self.assertIsNone(explicit_text_target("Type a sentence in TextEdit and open Chrome"))


if __name__ == "__main__":
    unittest.main()
