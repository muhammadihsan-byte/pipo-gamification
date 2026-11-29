# Pipo V1 — Privacy-first product metrics (proposal, issue #23)

## Goal and scope
Measure whether a manual saving tracker helps people start and sustain a habit. Global launch; do not collect financial amounts, currency, goal titles, notes, email, names, invitation handles, device identifiers, advertising identifiers, precise location, or payment receipts for product analytics. No SDK, event transport, real-user logging or production data has been introduced.

## Candidate event allowlist
| Event | Trigger | Allowed properties |
| --- | --- | --- |
| onboarding_completed | First completion of approved onboarding | none |
| first_goal_created | First persisted owner-bound goal | goal_mode (personal/group) |
| first_saving_recorded | First successful manual saving event | none |
| saving_recorded | Successful new immutable saving event | rhythm (daily/weekly/biWeekly/monthly/flexible) |
| goal_completed | First transition to completed | goal_mode |
| reminder_opt_in_changed | Explicit preference action | enabled (boolean) |

Never trigger on opening a screen, tapping an uncommitted Save, an idempotent retry, restoring prior history, mock/simulator fixtures, or a rejected server mutation. Do not include free-form attributes, raw model payloads, request UUIDs or account IDs in event data.

## Scorecard definitions
Activation: cohort of new users who complete onboarding and create a first goal; measure first successful manual save within seven days. Repeated saving: activated users recording a distinct successful save within 14 days. Week-1 retention: activated users returning to an actionable saving flow on days 7–13. Goal completion: share of goals reaching completion among eligible goals; do not interpret a missed contribution as financial failure.

Metrics requiring cross-session or user-level cohort matching are NOT computable from anonymous aggregate counts alone. Before implementing those metrics, approve an appropriate minimal rotating pseudonymous scheme, user consent/opt-out, deletion, retention and data processor location. Never silently substitute email or auth UUID for telemetry identity.

## Release gate
Default off until approved privacy notice, purpose limitation, retention, consent and deletion behavior are defined. Proposed initial aggregate review cadence weekly; suppress small cells. Do not ship client telemetry until event allowlist, deduplication, opt-out, account deletion, synthetic QA exclusions, App Privacy declaration and any vendor data handling are verified. In-app feedback is a separate explicit user-submitted interaction; never attach financial history automatically.
