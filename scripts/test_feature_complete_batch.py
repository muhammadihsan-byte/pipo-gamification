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

    def test_real_swift_entitlement_and_reminder_contracts(self):
        import tempfile
        import shutil
        swiftc = shutil.which("swiftc")
        self.assertIsNotNone(swiftc)
        schedule = (ROOT / "Pipo/Features/PersonalSaving/PersonalSavingSchedule.swift").read_text()
        schedule = schedule.split("enum PersonalPlanFormatting", 1)[0]
        rhythm = (ROOT / "Pipo/Models/PersonalGoal.swift").read_text().split("enum SavingRhythm", 1)[1].split("enum GoalLifecycleState", 1)[0]
        capacity = (ROOT / "Pipo/Core/Paywall/SubscriptionManager.swift").read_text()
        harness = r'''
import Foundation
@main struct Runner {
    @MainActor static func main() {
        let manager = SubscriptionManager()
        precondition(manager.canCreateGoal(isGroup:false, activeCount:1))
        precondition(!manager.canCreateGoal(isGroup:false, activeCount:2))
        precondition(!manager.canCreateGoal(isGroup:true, activeCount:1))
        precondition(!manager.canCreateGoal(isGroup:false, activeCount:-1))
        manager.updateEntitlements(purchasedPersonalSlots:Int.max,purchasedGroupSlots:0)
        precondition(manager.canCreateGoal(isGroup:false, activeCount:Int.max))
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = TimeZone(identifier:"Asia/Jakarta")!
        func date(_ y:Int,_ m:Int,_ d:Int,_ h:Int = 0) -> Date {
            cal.date(from:DateComponents(year:y,month:m,day:d,hour:h))!
        }
        let owner = UUID(), other = UUID(), goal = UUID()
        func plan(_ rhythm: SavingRhythm = .monthly, _ enabled: Bool = true,
                  _ active: Bool = true, _ authenticated: UUID? = owner,
                  _ now: Date? = nil, _ last: Date? = nil) -> PipoReminderPlan? {
            PipoReminderPlan.next(ownerID:owner,authenticatedOwnerID:authenticated,goalID:goal,
               active:active,optedIn:enabled,rhythm:rhythm,targetMinor:100,
               startDate:date(2027,2,1),targetDate:date(2027,4,30),preferredDay:31,
               hour:9,minute:0,lastSavingDate:last,now:now ?? date(2027,2,28,8),calendar:cal)
        }
        let first = plan()!
        precondition(first.fireDate == date(2027,2,28,9))
        precondition(plan(.monthly,true,true,owner,date(2027,2,28,10))?.fireDate == date(2027,3,31,9))
        precondition(plan(.monthly,true,true,owner,date(2027,2,28,8),date(2027,2,28))?.fireDate == date(2027,3,31,9))
        precondition(plan(.monthly,true,true,owner,date(2027,2,28,8),date(2027,2,27)) == first)
        precondition(plan(.flexible) == nil)
        precondition(plan(.monthly,false) == nil)
        precondition(plan(.monthly,true,false) == nil)
        precondition(plan(.monthly,true,true,other) == nil)
        precondition(plan(.monthly,true,true,nil) == nil)
        precondition(plan(.monthly,true,true,owner,date(2027,5,1)) == nil)
        print("PASS: capacity and opt-in reminder dates")
    }
}
'''
        with tempfile.TemporaryDirectory() as folder:
            root = pathlib.Path(folder)
            (root / "Schedule.swift").write_text(schedule + "\nenum SavingRhythm" + rhythm)
            (root / "Capacity.swift").write_text(capacity)
            (root / "Runner.swift").write_text(harness)
            binary = root / "contract"
            result = subprocess.run([swiftc, "-swift-version", "5", "-parse-as-library", "-o", str(binary),
                str(root / "Schedule.swift"), str(root / "Capacity.swift"), str(root / "Runner.swift")],
                capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("PASS: capacity and opt-in reminder", result.stdout)
