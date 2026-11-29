# Pipo V1 Feature Complete — integration register

Owner authorized batch development, offline QA, no Mac runner until all feature work is ready, and one final merge approval. Live preview is out of scope. Base main ff418e5; branch starts from PR #111 exact head 91bcb1c8. Incorporates 14 new files from stacked #90/#91 (review-only billing schema + Apple verifier), no deployment. Do not merge constituent PRs independently.

## Integrated
- #92/#94 already merged: dormant CAS, budget journal, immutable history, signed-bridge proofs. Reuse, not activate.
- #102/#103/#104/#108/#109 already merged: UI, auth and accessibility.
- #111 motion candidate included; native proof pending.
- #90/#91 billing source and isolated QA included; checkout disabled, catalog empty.
- Free personal capacity 2, group 1, overflow guard and tests. Lifetime Pro and separate purchases remain unwired.
- Personal Saving test updated to approved rhythm heading and explicit monthly selection.
- Single-build native QA harness: build-for-testing once, unit/UI test-without-building on same bundle, privacy manifest check, MP4 and xcresult. Draft updates skip macOS. Do not mark Ready until safe scope complete.

## Remaining acceptance
1. Core (#16/#29/#42/#80): wire staged receipt/readback, conflict UX, correction/reversal, verified restore and offline isolation. No live SQL or enabled Save/Money Out before production approval and compatible signed client.
2. Group (#17): invitations, creator/member permissions, atomic contribution/capacity, deletion and leave policy, offline sync. Local flow does not establish actual membership; joiners free. Currency and ownership transfer require product review.
3. Monetization (#28/#87): verified snapshot wiring, product IDs/types, refund/reclaim policy, paywall and restore. No paid activation.
4. Retention (#19/#22/#73/#78): opt-in reminders, permissions, timezone, widget privacy, completion loop. No notification authorization without UX approval.
5. Release (#8/#23/#24/#33/#86/#88): signed email/reset/deletion, analytics/privacy, design handoff, physical accessibility, TestFlight/App Store require separate Apple gates.

## Guard
Offline CI and disposable databases only. No production writes, secrets, real customers, App Store Connect, deployment or macOS during development. Keep master PR draft. No final merge until exact-head evidence and owner approval. A native failure may require a second build; skipped QA is not evidence.

## Group V1 review-only candidate
Added private group/member/contribution tables, owner-bound RPCs, addressed invitations (not delivered links), accepted-member-only snapshots, creator capacity serialized per owner, immutable minor-unit contributions and identical UUID replay, plus disposable SQL acceptance tests. Scope deliberately IDR-only to match existing local group UI. No direct client table access. No production migration or iOS wiring. The foreign keys deliberately RESTRICT account deletion pending approved group retention/erasure policy; this is a hard production blocker, not an acceptable release state. Still need authenticated JWT API tests, concurrent sessions, paid refund/capacity coordination, currency design, delivery/link UX, leave/removal/completion/archive and deletion rules.

Group local JWT test now shares the disposable Pay V2 Auth stack; it checks API-level create/invite/accept/revoke, denied anonymous/pending/non-member reads and writes, immutable replay, both members seeing the same aggregate, and free member join. SQL-only and JWT test results remain exact-head scoped. Pending/declined/revoked membership details are creator-only; accepted member list is shared.

## Core saving staging adapter
Budget V2 now has a staged async submission coordinator and a compile-flag-gated RPC adapter for apply plus fresh readback. Exact UUID is persisted before the call, acknowledged requests are read-only on recovery, conflict is explicit, and account identity/cancellation is checked before and after awaits. This intentionally does NOT mutate SwiftData or enable final Save. Existing test gates now assert that RPCs exist only inside the undefined staging compilation flag, not in normal production.

## Reminder foundation
Moved the existing widget due-date calculation into the shared Foundation schedule (same cadence rules). Added pure, account-bound opt-in reminder planning with selected local time, monthly short-month handling, past-date/same-day-save suppression, no Flexible reminders, stable request IDs. It does not request OS permission or schedule notifications. UI/preferences, cancellation/reconciliation and group reminders remain pending approved design. Swift/Linux executable tests exercise real capacity and date planning, plus async CAS recovery under timeout/account switch.

## Entitlement V2 client staging
Added exact owner-bound decoding and capacity evaluation for the Pay V2 server snapshot, plus a memory-only refresh session that rejects foreign, duplicate, malformed, downgraded revision, and stale responses. Lifetime Pro only affects personal capacity. Unverified/offline state permits free capacity only. Staging RPC adapter is behind the existing undefined flag and does not write the old local profile or activate checkout. Executable Swift/Linux regression now covers refund, old responses and account switching.

## Money Out and recovery staging
The Money Out journal no longer removes an acknowledged intent merely because a remote readback succeeded. The staged submission adapter retains its stable UUID, checks the active account after each await, and reads rather than writes after acknowledgement. The IDR-only restore preview separately identifies cloud-only, local-only and identical immutable contribution IDs; conflicts and foreign data fail closed. Verified remote balances/XP exclude unsynced local records. Neither adapter writes SwiftData or enables a production button. Swift/Linux tests compile the actual contracts and model fields with only SwiftData annotations removed; native persistence remains unverified. Correction RPC integration, terminal local reconciliation and multi-currency adjustment support are outstanding.

## Group client staging adapter
Added strongly typed create/contribution/invite-response wire contracts and account-checked staged RPCs for create, read, pending invitations, invite, respond, revoke and record. A returned group snapshot must match its requested ID, accepted owner/creator, unique membership/contributions, exact IDR totals and visibility rules; receipt readback checks the actual contribution ID and amount. Linux tests exercise malformed snapshots and wire fields. No app route calls these RPCs; invite discovery/delivery, durable delivery journal, group lifecycle and erasure still require implementation/approval. Do not treat a staged RPC as a real user invitation.

## Budget local commit candidate
Added a canonical owner-bound plan projection, durable reviewed baseline, terminal local-reconciliation tombstone, isolated SwiftData writer and fresh context proof. Only exact verified cloud budget snapshots can be applied; any intervening local edit or foreign breakdown UUID blocks mutation. Exact already-persisted plan can reconcile after interruption without another write. No schema changes or production UI activation. Native XCTest covers local conflict, existing breakdown identity/completion, history and XP preservation, terminal replay; Swift/Linux checks journal transitions. Existing local baseline must be explicitly staged before RPC; UI wiring and signed migration remain pending.

## Contribution-only local restore candidate
Adds isolated SwiftData persistence for existing owner-bound IDR personal goals with no cloud adjustments, explicit review, and exact local balance/history agreement. Only missing immutable event IDs are imported; unsynced local rows remain intact; repeated restore is idempotent. Fresh context readback verifies union and net recorded amount. Existing row XP is copied, not re-awarded to the profile. Full-account/new-device reconstruction, adjustment persistence, non-IDR recovery, aggregate profile XP/streak/achievement recovery and actual UI/production rollout remain gated. Native XCTest added, not executed during offline development.

## Adjustment reconciliation candidate
Adds exact correction request/receipt validation and immutable adjustment history replay. The optional `verifiedAdjustmentHistory` goal field is a local SwiftData schema migration candidate; the native suite must validate upgrade and persistence before merge. The staged commit saves verified history and the net IDR balance atomically, retains unsynced contributions, rejects stale/mutated adjustments and never grants XP again. Native regression tests cover replay and stale snapshots; offline contract tests cover correction payloads and ownership. Correction delivery journal/RPC wiring, account-wide recovery and actual UI remain gated. No production SQL, notification or payment activation.

## Group contribution recovery
The staged group contribution RPC now requires an owner-bound durable delivery journal. It persists the immutable UUID/payload before submission, retains the acknowledgement, checks account identity/cancellation after awaits, and uses readback-only recovery after acknowledgement. Linux regression simulates a read failure and confirms no second write. No local group cache is mutated; invite links/discovery, lifecycle, currency, group erasure, journal cleanup and UI remain release blockers.

Correction delivery now has an owner-scoped durable request/receipt journal and gated RPC adapter. It checks canonical payload and exact receipt after restart; readback retries never send a second correction. This does not enable the production confirmation button or conclude local terminal reconciliation. Linux test covers lost readback and account switch. The correction and Group journals retain receipts intentionally; bounded compaction and account-erasure cleanup must be reviewed before shipping.

## Reminder and offer reconciliation
Added a pure reminder replacement/cancellation plan: denied permission, opt-out, logout and account switches remove only Pipo-owned reminders; changed dates replace stale requests, unrelated notifications remain untouched. Queue is capped at 32 earliest candidate events as a conservative product limit. No system notification call or preference UI is enabled. Added the approved #87 benefit/offer contract with USD reference prices (not storefront display) and lifetime-vs-group separation. SKU IDs, StoreKit product types and the approved paywall frame remain separate gates. Added privacy-minimized metrics proposal in docs/PIPO_PRIVACY_PRODUCT_METRICS_V1.md, no telemetry collection or SDK.

## Integrated native QA scope correction
One future synthetic Debug build must compile the staged RPC contracts as well as local persistence. The harness temporarily scopes the existing `PIPO_ISSUE80_STAGING` flag to the project's Debug config using the already-reviewed #80 project-level approach (not xcodebuild command-line flags, which previously broke SPM BoringSSL). Restores the original project after build even on failure; both unit/UI tests reuse that single build. Requires named native persistence test execution, not only a green empty suite. This is **staging Debug QA, not a production Release build or signed live integration**. Production flags and real backend wiring remain disabled. If staging and production behavior diverge or native fails, additional validation is unavoidable.

## Correction RPC parity repair
Cross-layer audit found that the original review-only ledger snapshot omitted `corrected_amount` and `note`, even though the correction journal verifies them against the immutable RPC receipt. The owner-scoped SECURITY INVOKER snapshot now includes both existing fields; no permissions or new production schema are granted. Disposable PostgreSQL regression creates an actual correction, retries it, compares the exact receipt fields against snapshot JSON and rejects a different account. This closes a real recovery mismatch in the proposed schema; CI evidence required. No live migration.

## Recovery inventory and simulator isolation
Added a bounded owner-scoped metadata inventory to identify missing cloud goals, local-only goals and shared IDs, reusing existing exact-currency and schedule validation. Rejects duplicate IDs, foreign/ownerless/group collisions, owner change and over-limit responses. No automatic creation, replacement, deletion or profile recovery. The metadata list is not guaranteed to represent all remote history (API response caps and concurrent updates); full restore requires a verified snapshot/cursor contract and lifecycle/profile/budget recovery policy. Native tests still required. Also disabled creation of SupabaseService for all known synthetic UI QA modes in RootView DEBUG init, including auth fixture. No production behavior change. Static test ensures guard precedes service construction.

## Exact-currency recovery preview
The proposed atomic ledger snapshot now includes its immutable goal currency. Added a separate Decimal wire DTO and exact minor-unit contribution-only preview (owner/currency binding, duplicate IDs, exact XP history, local-only preservation, overflow/precision checks and whole-second timestamp parity). Existing IDR adjustment path is unchanged. The Swift/Linux harness checks USD cents, replay, conflicts, invalid precision and account switch; disposable PostgreSQL asserts the USD snapshot currency and one-cent amount. This preview never persists or triggers rewards, and deliberately refuses all adjustment-bearing snapshots until multi-currency adjustment replay is approved. Full reinstall restoration still requires coherent metadata/budget/lifecycle and local commit.

Exact-currency contribution-only persistence now has a separate native candidate and explicit staging adapter. It imports missing contributions into an existing personal goal only after owner, currency and local balance proof, rejects foreign IDs and non-round-trippable legacy view caches, preserves pending contributions, saves exact minor units and verifies a fresh context. It never awards profile XP. Required native XCTest covers USD cent replay and profile XP preservation. No full-account import, adjustment-currency activation or production UI change; native evidence remains pending.

## Functional local reminders candidate
Profile now has a functional opt-in toggle and local-time picker. Only the explicit toggle requests iOS permission. RootView reconciles one next scheduled reminder per active, non-Flexible personal goal on account, date, preference, goal/history and foreground changes. Serialized system notification writes prevent stale account jobs from winning; opt-out/sign-out/deletion clear managed notifications and deletion removes the device preference. Notification body is intentionally generic; no amount/title. Synthetic QA never touches OS notification permission or delivery. Native controls are a minimal implementation choice, not a claimed Figma-approved layout. Default time 09:00, configurable. Local-only one-shot reminders are refreshed when Pipo is opened; no guaranteed repeated alerts when app is never reopened, no group notifications/push delivery. Native scheduling/permission and timezone testing still required. No production backend change.

## Functional local group capacity
Group creation counts active/paused local group plans, releases capacity for archived/completed plans and rejects resuming an archived group when creator capacity is full. This is a conservative local implementation of #87, not production group membership or server entitlement rollout. Personal archived capacity remains unchanged pending distinct policy. Native UI QA pending.

Widget snapshots now reconcile automatically when the visible goal/progress/history/XP changes and when Dashboard foregrounds; the widget marks sensitive content for system redaction and distinguishes an expired scheduled plan from Flexible. Explicit reminder-permission errors remain visible across refresh and clear on account changes. Native widget and OS QA pending.

Native harness now requires the group capacity regression; synthetic UI XCTest checks Profile reminder controls render without requesting real notification permission. Dashboard preview receives its new subscription dependency. Actual system permission, notification delivery and visual polish still need device QA. No Mac run initiated.
