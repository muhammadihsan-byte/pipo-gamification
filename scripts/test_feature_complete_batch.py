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

    def test_ephemeral_staging_debug_configuration(self):
        from scripts.prepare_feature_complete_project import prepare, ORIGINAL, SCOPED
        source = (ROOT / "Pipo.xcodeproj/project.pbxproj").read_text()
        patched = prepare(source)
        self.assertEqual(patched.count(SCOPED), 1)
        self.assertEqual(patched.replace(SCOPED, ORIGINAL), source)
        with self.assertRaises(ValueError):
            prepare(patched)
        with self.assertRaises(ValueError):
            prepare(source.replace(ORIGINAL, ""))
        script = (ROOT / "scripts/feature_complete_native_qa.sh").read_text()
        self.assertIn("trap restore_project EXIT", script)
        self.assertIn("prepare_feature_complete_project.py", script)
        self.assertIn("testFeatureCompleteAdjustmentCommitPreservesOriginalHistoryAndRejectsStaleCloud", script)
        self.assertNotIn("SWIFT_ACTIVE_COMPILATION_CONDITIONS=", script)

    def test_synthetic_ui_fixture_never_constructs_live_client(self):
        root = (ROOT / "Pipo/App/RootView.swift").read_text()
        init = root.split("    init(", 1)[1].split("    var body:", 1)[0]
        branch = init.split("if qaSignedIn || args.contains", 1)[1].split("#endif", 1)[0]
        self.assertIn("_supabaseService = State(initialValue: nil)", branch)
        self.assertIn("_storeKitManager = State(initialValue: StoreKitManager())", branch)
        self.assertIn("return", branch)
        self.assertLess(init.index("if qaSignedIn ||"), init.index("SupabaseService.fromEnvironment()"))
        for fixture in ("-pipo-visual-qa", "-pipo-account-qa", "-pipo-onboarding-qa",
                        "-pipo-onboarding-qa-returning", "-pipo-dashboard-qa",
                        "-pipo-global-currency-qa", "-pipo-auth-qa"):
            self.assertIn(fixture, init)
        self.assertNotIn("SupabaseService.fromEnvironment()", branch)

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
        let a = UUID(), b = UUID()
        let session = PipoEntitlementV2Session()
        session.activate(owner:a)
        func verified(_ owner: UUID, _ revision: Int64, _ pro: Bool, _ paid: Int = 0) -> PipoVerifiedEntitlementSnapshot {
            let json: [String:Any] = ["user_id":owner.uuidString, "free_personal_slots":2,
                "free_group_creator_slots":1,"permanent_personal_slots":paid,
                "permanent_group_slots":0,"personal_lifetime_pro":pro,"revision":revision]
            return try! JSONDecoder().decode(PipoVerifiedEntitlementSnapshot.self,
                  from:JSONSerialization.data(withJSONObject:json))
        }
        let firstRefresh = session.beginRefresh(for:a)!
        precondition(session.accept([verified(a,1,true)],ownerID:a,refresh:firstRefresh,currentOwner:a))
        precondition(session.canCreateGoal(isGroup:false,activeCount:Int.max,currentOwner:a))
        precondition(!session.canCreateGoal(isGroup:true,activeCount:1,currentOwner:a))
        let stale = session.beginRefresh(for:a)!
        let newer = session.beginRefresh(for:a)!
        precondition(!session.canCreateGoal(isGroup:false,activeCount:2,currentOwner:a))
        precondition(!session.accept([verified(a,1,true)],ownerID:a,refresh:stale,currentOwner:a))
        precondition(session.accept([verified(a,2,false)],ownerID:a,refresh:newer,currentOwner:a))
        precondition(!session.canCreateGoal(isGroup:false,activeCount:2,currentOwner:a))
        let replay = session.beginRefresh(for:a)!
        precondition(!session.accept([verified(a,1,true)],ownerID:a,refresh:replay,currentOwner:a))
        let wrong = session.beginRefresh(for:a)!
        precondition(!session.accept([verified(b,3,true)],ownerID:a,refresh:wrong,currentOwner:a))
        let foreign = session.beginRefresh(for:a)!
        session.activate(owner:b)
        precondition(!session.accept([verified(a,3,true)],ownerID:a,refresh:foreign,currentOwner:b))
        precondition(!session.canCreateGoal(isGroup:false,activeCount:2,currentOwner:b))
        let invalid = session.beginRefresh(for:b)!
        precondition(!session.accept([verified(b,0,true)],ownerID:b,refresh:invalid,currentOwner:b))
        let empty = session.beginRefresh(for:b)!
        precondition(!session.accept([],ownerID:b,refresh:empty,currentOwner:b))
        precondition(!session.canCreateGoal(isGroup:false,activeCount:0,currentOwner:a))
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
        let now = date(2027,2,28,8)
        let staleForeign = PipoReminderPlan(identifier:"pipo.reminder.\(other.uuidString.lowercased()).\(goal.uuidString.lowercased())",fireDate:first.fireDate)
        let unrelated = PipoReminderPlan(identifier:"unrelated.notification",fireDate:first.fireDate)
        let unchanged = PipoReminderReconciliation.prepare(owner:owner,optedIn:true,permissionGranted:true,
            desired:[first,staleForeign],existing:[first,staleForeign,unrelated],now:now)
        precondition(unchanged.cancel == [staleForeign.identifier] && unchanged.schedule.isEmpty)
        let changed = PipoReminderPlan(identifier:first.identifier,fireDate:date(2027,3,31,9))
        let replacement = PipoReminderReconciliation.prepare(owner:owner,optedIn:true,permissionGranted:true,
            desired:[changed],existing:[first],now:now)
        precondition(replacement.cancel == [first.identifier] && replacement.schedule == [changed])
        for denied in [
            PipoReminderReconciliation.prepare(owner:nil,optedIn:true,permissionGranted:true,desired:[first],existing:[first,unrelated],now:now),
            PipoReminderReconciliation.prepare(owner:owner,optedIn:false,permissionGranted:true,desired:[first],existing:[first,unrelated],now:now),
            PipoReminderReconciliation.prepare(owner:owner,optedIn:true,permissionGranted:false,desired:[first],existing:[first,unrelated],now:now)
        ] {
            precondition(denied.cancel == [first.identifier] && denied.schedule.isEmpty)
        }
        precondition(PipoPaywallBenefit.availableBenefits(isGroup:true,lifetimeOwned:true) == [.groupExtraSlot])
        precondition(PipoPaywallBenefit.availableBenefits(isGroup:false,lifetimeOwned:false) == [.personalExtraSlot,.personalLifetimePro])
        precondition(PipoPaywallBenefit.availableBenefits(isGroup:false,lifetimeOwned:true).isEmpty)
        precondition(PipoGroupCreatorCapacity.consumes(status:"active"))
        precondition(PipoGroupCreatorCapacity.consumes(status:"paused"))
        precondition(!PipoGroupCreatorCapacity.consumes(status:"archived"))
        precondition(!PipoGroupCreatorCapacity.consumes(status:"completed"))
        precondition(PipoGroupCreatorCapacity.consumes(status:"unknown"))
        precondition(PipoPaywallBenefit.personalLifetimePro.referenceUSDCents == 2499)
        precondition(PipoPaywallBenefit.personalExtraSlot.referenceUSDCents == 399)
        precondition(PipoPaywallBenefit.groupExtraSlot.referenceUSDCents == 699)
        let suite = "pipo.reminder.preference.qa.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        precondition(PipoReminderPreferenceStore.load(for:owner,in:defaults) == .disabled)
        let pref = PipoReminderPreference(enabled:true,hour:18,minute:30)
        PipoReminderPreferenceStore.save(pref,for:owner,in:defaults)
        precondition(PipoReminderPreferenceStore.load(for:owner,in:defaults) == pref)
        precondition(PipoReminderPreferenceStore.load(for:other,in:defaults) == .disabled)
        PipoReminderPreferenceStore.delete(for:owner,in:defaults)
        precondition(PipoReminderPreferenceStore.load(for:owner,in:defaults) == .disabled)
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

    def test_money_out_recovery_and_restore_diff(self):
        import tempfile
        import shutil
        swiftc = shutil.which("swiftc")
        self.assertIsNotNone(swiftc)
        network = (ROOT / "Pipo/Core/Network/SupabaseService.swift").read_text()
        wire = "struct SavingLedgerCloudContribution" + network.split("struct SavingLedgerCloudContribution",1)[1].split("// MARK: - #80:",1)[0]
        contract = "enum SavingMoneyOutRequestError" + network.split("enum SavingMoneyOutRequestError",1)[1].split("struct GroupGoalProgressUpdate",1)[0]
        # SwiftData cannot compile on Linux. Use the real model fields and
        # initializers with only the SwiftData import and @Model removed.
        model = (ROOT / "Pipo/Models/SavingTransaction.swift").read_text().replace("import SwiftData\n","").replace("@Model\n","")
        harness = r'''
import Foundation
enum Timeout: Error { case expected }
@main struct Runner {
    @MainActor static func main() async throws {
        let a = UUID(), b = UUID(), g = UUID(), rid = UUID(), sid = UUID()
        let req = try SavingMoneyOutRPCRequest(requestID:rid,goalID:g,amount:20,note:nil,preference:"keep_date")
        let receipt = SavingMoneyOutRPCReceipt(id:rid,goalID:g,userID:a,kind:"money_out",amount:20,preference:"keep_date",note:nil)
        let date = "2026-11-20T00:00:00Z"
        let saved = SavingLedgerCloudContribution(id:sid,goalID:g,userID:a,amount:100,xpEarned:5,date:date)
        let out = SavingLedgerCloudAdjustment(id:rid,goalID:g,userID:a,kind:"money_out",amount:20,correctsEventID:nil,createdAt:date)
        let cloud = SavingLedgerCloudSnapshotEnvelope(goalID:g,userID:a,contributions:[saved],adjustments:[out])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let journal = MoneyOutIntentJournal(directory:folder)
        var owner: UUID? = a
        var writes = 0, reads = 0
        func run(_ failRead: Bool = false) async throws -> SavingLedgerSnapshot {
            try await MoneyOutSubmission.reconcile(request:req,ownerID:a,journal:journal,currentOwner:{owner},submit:{r in
                precondition(r.requestID == rid)
                precondition(try! journal.all(for:a).first?.state == .staged)
                writes += 1
                return receipt
            },read:{_ in
                reads += 1
                if failRead { throw Timeout.expected }
                return cloud
            })
        }
        do { _ = try await run(true); fatalError("Timeout accepted") } catch Timeout.expected {}
        precondition(writes == 1 && reads == 1)
        precondition(try! journal.all(for:a).first?.state == .acknowledged)
        let snap = try await run()
        precondition(snap.netRecorded == 80 && snap.earnedXP == 5)
        precondition(writes == 1 && reads == 2)
        precondition(try! MoneyOutIntentJournal(directory:folder).all(for:a).count == 1)
        owner = b
        do { _ = try await run(); fatalError("Foreign accepted") } catch SavingCloudRecoveryError.accountChanged {}
        precondition(writes == 1 && reads == 2)
        let time = ISO8601DateFormatter().date(from:date)!
        let localSame = SavingTransaction(id:sid,goalId:g,amount:100,amountMinorUnits:100,currencyCode:"IDR",xpEarned:5,date:time,userID:a)
        let unsynced = SavingTransaction(goalId:g,amount:15,amountMinorUnits:15,currencyCode:"IDR",xpEarned:2,date:time,userID:a)
        let diff = try SavingCloudRestoreDiff.prepare(goalID:g,ownerID:a,currency:"IDR",local:[localSame,unsynced],cloud:cloud)
        precondition(diff.verifiedRemote.netRecorded == 80 && diff.verifiedRemote.earnedXP == 5)
        precondition(diff.matched == [sid] && diff.localOnly == [unsynced.id] && diff.remoteOnly.isEmpty)
        let restore = try SavingCloudRestoreDiff.prepare(goalID:g,ownerID:a,currency:"IDR",local:[],cloud:cloud)
        precondition(restore.remoteOnly == [sid])
        localSame.amount = 99
        localSame.amountMinorUnits = 99
        do { _ = try SavingCloudRestoreDiff.prepare(goalID:g,ownerID:a,currency:"IDR",local:[localSame],cloud:cloud); fatalError("Conflict accepted") }
        catch SavingCloudRestoreDiffError.conflictingEvent {}
        do { _ = try SavingCloudRestoreDiff.prepare(goalID:g,ownerID:a,currency:"USD",local:[],cloud:cloud); fatalError("Unsupported currency accepted") }
        catch SavingCloudRestoreDiffError.unsupportedCurrency {}
        do { _ = try SavingCloudRestoreDiff.prepare(goalID:g,ownerID:b,currency:"IDR",local:[],cloud:cloud); fatalError("Foreign cloud accepted") }
        catch SavingCloudRecoveryError.invalidServerEntry {}
        let correctionID = UUID()
        let correction = try SavingMoneyOutCorrectionRequest(requestID:correctionID,goalID:g,originalID:rid,correctedAmount:10,note:" taxi ")
        let correctionRow = SavingLedgerCloudAdjustment(id:correctionID,goalID:g,userID:a,kind:"correction",amount:10,correctsEventID:rid,createdAt:date,correctedAmount:10,note:"taxi")
        try correction.verify(correctionRow,ownerID:a)
        do { try correction.verify(correctionRow,ownerID:b); fatalError("Foreign correction accepted") }
        catch SavingMoneyOutRequestError.mismatchedServerReceipt {}
        let payload = try JSONSerialization.jsonObject(with:JSONEncoder().encode(correction.rpc)) as! [String:Any]
        precondition(Set(payload.keys) == Set(["p_id","p_original_id","p_corrected_amount","p_note"]))
        let adjusted = SavingLedgerCloudSnapshotEnvelope(goalID:g,userID:a,contributions:[saved],adjustments:[out,correctionRow])
        let correctionJournal = MoneyOutCorrectionJournal(directory:folder.appendingPathComponent("correction"))
        owner = a
        var correctionWrites = 0
        func correct(fail: Bool = false) async throws -> SavingLedgerSnapshot {
            try await MoneyOutCorrectionDelivery.reconcile(request:correction,owner:a,journal:correctionJournal,
                currentOwner:{owner},submit:{req in
                    precondition(req == correction)
                    precondition(try! correctionJournal.all(for:a).first?.receipt == nil)
                    correctionWrites += 1
                    return correctionRow
                },read:{_ in
                    if fail { throw Timeout.expected }
                    return adjusted
                })
        }
        do { _ = try await correct(fail:true); fatalError("Read timeout accepted") }
        catch Timeout.expected {}
        precondition(try! correctionJournal.all(for:a).first?.receipt == correctionRow)
        let corrected = try await correct()
        precondition(corrected.netRecorded == 90 && corrected.earnedXP == 5 && correctionWrites == 1)
        owner = b
        do { _ = try await correct(); fatalError("Foreign correction accepted") }
        catch SavingCloudRecoveryError.accountChanged {}
        precondition(correctionWrites == 1)
        let next = try SavingAdjustmentRestorePlan.verifiedEvents(goalID:g,ownerID:a,previous:[out],cloud:adjusted)
        precondition(next.count == 2)
        do { _ = try SavingAdjustmentRestorePlan.verifiedEvents(goalID:g,ownerID:a,previous:next,cloud:cloud); fatalError("Stale snapshot accepted") }
        catch SavingCloudRestoreDiffError.conflictingEvent {}
        print("PASS: money-out receipt retention and non-destructive restore diff")
    }
}
'''
        with tempfile.TemporaryDirectory() as folder:
            root = pathlib.Path(folder)
            (root / "Ledger.swift").write_text("import Foundation\n" + wire + contract)
            (root / "Model.swift").write_text(model)
            (root / "Runner.swift").write_text(harness)
            binary = root / "ledger"
            result = subprocess.run([swiftc, "-swift-version", "5", "-parse-as-library", "-o", str(binary),
                str(root / "Ledger.swift"), str(root / "Model.swift"), str(root / "Runner.swift")],
                capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("PASS: money-out receipt retention", result.stdout)

    def test_group_cloud_contract(self):
        import tempfile
        import shutil
        swiftc = shutil.which("swiftc")
        self.assertIsNotNone(swiftc)
        group = (ROOT / "Pipo/Core/GroupSaving/GroupSavingManager.swift").read_text()
        harness = r'''
import Foundation
@main struct Runner {
    @MainActor static func main() async throws {
        let a=UUID(), b=UUID(), c=UUID(), g=UUID(), e=UUID()
        let ma: [String:Any] = ["user_id":a.uuidString,"role":"creator","state":"accepted"]
        let mb: [String:Any] = ["user_id":b.uuidString,"role":"member","state":"accepted"]
        let mc: [String:Any] = ["user_id":c.uuidString,"role":"member","state":"pending"]
        let entry: [String:Any] = ["id":e.uuidString,"member_id":b.uuidString,"amount_minor":150,"created_at":"2026-11-20T00:00:00.000Z"]
        let data: [String:Any] = ["id":g.uuidString,"title":"Trip","creator_id":a.uuidString,
            "currency_code":"IDR","target_minor":1000,"status":"active","recorded_minor":150,
            "members":[ma,mb],"contributions":[entry]]
        func decode(_ extra: [String:Any] = [:]) throws -> PipoGroupCloudSnapshot {
            try JSONDecoder().decode(PipoGroupCloudSnapshot.self,
                 from:JSONSerialization.data(withJSONObject:data.merging(extra){_,new in new}))
        }
        let valid = try decode()
        try valid.validate(planID:g,ownerID:a)
        try valid.validate(planID:g,ownerID:b)
        try decode(["members":[ma,mb,mc]]).validate(planID:g,ownerID:a)
        func reject(_ extra:[String:Any], _ owner:UUID) throws {
            do { try decode(extra).validate(planID:g,ownerID:owner); fatalError("Invalid group accepted") }
            catch PipoGroupCloudError.invalidSnapshot {}
        }
        try reject([:],c)
        try reject(["members":[ma,mb,mc]],b)
        try reject(["members":[ma,mb,mb]],a)
        try reject(["contributions":[entry,entry],"recorded_minor":300],a)
        try reject(["recorded_minor":151],a)
        try reject(["currency_code":"USD"],a)
        let request = try PipoGroupCreateRequest(id:g,title:" Trip ",targetMinor:1000)
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as! [String:Any]
        precondition(Set(wire.keys) == Set(["p_id","p_title","p_currency","p_target"]))
        precondition(wire["p_title"] as? String == "Trip")
        let contribution = try PipoGroupContributionRequest(planID:g,eventID:e,amountMinor:150)
        let contributionWire = try JSONSerialization.jsonObject(with:JSONEncoder().encode(contribution)) as! [String:Any]
        precondition(Set(contributionWire.keys) == Set(["p_plan","p_id","p_amount"]))
        do { _ = try PipoGroupContributionRequest(planID:g,eventID:e,amountMinor:-1); fatalError("Negative accepted") }
        catch PipoGroupCloudError.invalidRequest {}
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = PipoGroupContributionJournal(directory: folder)
        var current: UUID? = b
        var writes = 0, reads = 0
        enum Timeout: Error { case expected }
        func deliver(fail: Bool = false) async throws -> PipoGroupCloudSnapshot {
            try await PipoGroupContributionDelivery.reconcile(request: contribution, owner: b,
                journal: journal, currentOwner: { current }, submit: { req in
                    precondition(req == contribution)
                    precondition(try! journal.all(for: b).first?.acknowledged == false)
                    writes += 1
                    return e
                }, read: { _ in
                    reads += 1
                    if fail { throw Timeout.expected }
                    return valid
                })
        }
        do { _ = try await deliver(fail: true); fatalError("Timeout accepted") }
        catch Timeout.expected {}
        precondition(writes == 1 && reads == 1)
        precondition(try! PipoGroupContributionJournal(directory: folder).all(for: b).first?.acknowledged == true)
        let result = try await deliver()
        precondition(result == valid && writes == 1 && reads == 2)
        current = c
        do { _ = try await deliver(); fatalError("Foreign delivery accepted") }
        catch PipoGroupCloudError.accountChanged {}
        precondition(writes == 1 && reads == 2)
        precondition(try! journal.all(for: c).isEmpty)
        do {
            _ = try journal.stage(try PipoGroupContributionRequest(planID:g,eventID:e,amountMinor:151),owner:b)
            fatalError("Changed replay accepted")
        } catch PipoGroupDeliveryError.conflictingRequest {}
        print("PASS: group client permissions, wire and immutable aggregate")
    }
}
'''
        with tempfile.TemporaryDirectory() as folder:
            root = pathlib.Path(folder)
            (root / "Group.swift").write_text(group)
            (root / "Runner.swift").write_text(harness)
            binary = root / "group"
            result = subprocess.run([swiftc, "-swift-version", "5", "-parse-as-library", "-o", str(binary),
                str(root / "Group.swift"), str(root / "Runner.swift")],
                capture_output=True, text=True, timeout=90)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("PASS: group client permissions", result.stdout)
