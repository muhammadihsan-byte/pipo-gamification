import pathlib
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]

class FeatureCompleteBatch(unittest.TestCase):
    def test_one_build_two_test_passes(self):
        script = ROOT / "scripts/feature_complete_native_qa.sh"
        subprocess.run(["bash", "-n", str(script)], check=True)
        source = script.read_text()
        self.assertEqual(source.count("build-for-testing"), 1)
        self.assertEqual(source.count("test-without-building"), 2)
        self.assertIn("-only-testing:PipoTests", source)
        self.assertIn("-only-testing:PipoUITests", source)
        self.assertIn('test "$unit_status" -eq 0 && test "$ui_status" -eq 0', source)
        self.assertNotIn("cloudflared", source)

    def test_free_tier_and_disabled_checkout(self):
        capacity = (ROOT / "Pipo/Core/Paywall/SubscriptionManager.swift").read_text()
        storekit = (ROOT / "Pipo/Core/Paywall/StoreKitManager.swift").read_text()
        self.assertIn("freePersonalSlots = 2", capacity)
        self.assertIn("freeGroupSlots = 1", capacity)
        self.assertIn("purchasesEnabled = false", storekit)
        self.assertIn("guard activeCount >= 0", capacity)

    def test_draft_offline_guard(self):
        workflow = (ROOT / ".github/workflows/ios-build.yml").read_text()
        self.assertIn("github.event.pull_request.draft == false", workflow)
        self.assertIn("github.event.action != 'synchronize'", workflow)
        self.assertIn("github.head_ref != 'integration/pipo-v1-feature-complete'", workflow)
        self.assertIn("scripts/feature_complete_native_qa.sh", workflow)
        live = (ROOT / ".github/workflows/live-auth-smoke.yml").read_text()
        self.assertIn("github.head_ref != 'integration/pipo-v1-feature-complete'", live)
