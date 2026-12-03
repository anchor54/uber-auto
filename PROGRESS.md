# Spec rewrite progress (branch `spec-rewrite`)

Design docs: `/home/claude/specs/*.txt` (text of the 8 PDFs). HLD decisions: claude.ai project doc `claude/hld-decisions.md`.

Order: R1+D2 → D1 → R2+D3 → R3 → R4+D4 → R6+D6 → D5 → R5.
Per feature: backend (test-writer + implementer subagents, run here against Postgres) → apps (test-writer + implementer; verified via `gh workflow run` on this branch, Flutter can't install locally).

| Feature | Backend | Apps | Commit |
|---|---|---|---|
| R1+D2 Create a series, get a driver | done (30 integration tests green) | done (rider + driver CI green incl. emulator, APK, web) | done |
| D1 Driver registration and subscription | done (37 tests; 66 total green) | done (driver CI green, 179 tests, APK + web) | done |
| R2+D3 Daily ride | done (33 tests; 99 total green) | done (rider + driver CI green incl. emulator, APK, web) | done |
| R3 Skip, change, pause | done (41 tests; 140 total green) | done (rider CI green incl. emulator, APK, web) | done |
| R4+D4 Driver can't make it, time off | done (36 tests; 177 total green) | done (rider + driver CI green incl. emulator, APK, web) | done |
| R6+D6 One-time rides | done (38 tests; 215 total green) | done (rider + driver CI green incl. emulator, APK, web) | done |
| D5 Subscription renewal | done (28 tests; 243 total green) | done (driver CI green, APK + web) | done |
| R5 Account and cancelling | done (35 tests; 278 total green) | done (rider CI green incl. emulator, APK, web) | done |

## Token log (reported by subagents)
| Agent | Tokens |
|---|---|
| R1+D2 backend test writer | 139,073 |
| R1+D2 backend implementer | 331,786 |
| R1+D2 app test writer | 279,322 |
| R1+D2 app implementer | 493,884 |
| D1 backend test writer | 157,388 (post-cutoff part only) |
| D1 backend implementer | 231,403 (post-cutoff part only) |
| D1 app test writer | 261,379 |
| D1 app implementer | 330,991 |
| R2+D3 backend test writer | 166,555 |
| R2+D3 backend implementer | 279,492 |
| R2+D3 app test writer | 253,600 |
| R2+D3 app implementer | 437,108 |
| R3 backend test writer | 199,726 |
| R3 backend implementer | 316,524 |
| R3 app test writer | 287,087 |
| R3 app implementer | 343,982 |
| R4+D4 backend test writer | 203,351 (post-cutoff) |
| R4+D4 backend implementer | 315,183 (post-cutoff) |
| R4+D4 app test writer | 282,020 |
| R4+D4 app implementer | 471,815 |
| R6+D6 backend test writer | 222,036 (post-cutoff) |
| R6+D6 backend implementer | 311,075 (post-cutoff) |
| R6+D6 app test writer | 276,459 |
| R6+D6 app implementer | 553,211 |
| D5 backend test writer | 232,285 (post-cutoff) |
| D5 backend implementer | 279,175 (post-cutoff) |
| D5 app test writer | 212,733 |
| D5 app implementer | 306,468 |
| R5 backend test writer | 213,939 |
| R5 backend implementer | 276,468 |
| R5 app test writer | 180,852 (post-cutoff) |
| R5 app implementer | 337,316 (post-cutoff) |

Cutoff: 5-hour limit hit ~23:58 IST 23 Nov during R1+D2 apps; resumed 05:07 IST 24 Nov.

## Spec rulings (orchestrator)
- R6: no PIN for one-time rides either (HLD); start takes {}.
- R4: driver row lock is FOR NO KEY UPDATE (not FOR UPDATE) so new offers' FK checks on drivers don't deadlock; still one schedule change per driver at a time.
- R4: offer recipients also exclude drivers on leave or day off that date.
- D1: first payment period = today to month end; null day_off valid; wrong code may be invalid_code; rider phone → 409 phone_in_use_as_rider at signup.
- R1: the start date is the first chosen weekday from tomorrow on. R1-I1's "Mon 23 Nov" is treated as a spec error.
- R1: rides are created for 14 days counted from the start date (Backend section), not the R1-I3 row's dates.
- R2 (supersedes the sweep part): the generation window ends at max(start+13, today+14), per the R2 sweeper table. R1’s first batch is unchanged.
- Seed: Koramangala is (12.9352, 77.6245) and Whitefield is (12.9698, 77.7178).

Cutoff 2: 5-hour limit hit ~06:30 IST 24 Nov during D1 backend; resumed 10:08 IST.
Cutoff 3: weekly limit hit ~13:00 IST 24 Nov during R2+D3 apps; scheduled resume did not fire while idle; resumed manually 02:25 IST 3 Dec.
Cutoff 4: 5-hour limit ~04:30 IST 3 Dec during R2+D3 rider fixes; resumed 07:27 IST.
Known gaps to revisit: driver GPS plugin (location is simulated/no-op), rider Share trip copies to clipboard, no driver local reminder/offline cache.
Cutoff 5: 5-hour limit ~10:40 IST 3 Dec during R4+D4 backend; scheduled check resumed 12:29 IST.
Known gap (R4): rider 'Got it' dismissal of a failed ride is device-local (no backend endpoint); rides.week lacks is_cover.
Cutoff 6: 5-hour limit ~14:30 IST 3 Dec during R6+D6 backend; scheduled check resumed 17:31 IST.
Cutoff 7: 5-hour limit ~20:00 IST 3 Dec during D5 backend + R6 CI; scheduled check resumed 22:34 IST.
Product gap (D5, from tests): one-ride offers fail a held ride after 3 rounds, so the spec's 7-day 'held for you' promise can't hold for rides — needs a product decision.
Cutoff 8: 5-hour limit ~01:00 IST 4 Dec during R5 apps; scheduled check resumed 03:37 IST.

## Final pass (4 Dec 2026)
- Backend: go build, vet, unit tests and all 278 integration tests green with -race at 2a01661.
- Rider app CI green at 2a01661 (analyze, unit/widget, emulator integration, APK, web).
- Driver app CI green at 980b918 (no driver changes since).

## Open decisions for the owner
- D5 held rides: one-ride offers fail a lapsed driver's held rides after ~15 min, so the 7-day hold only protects slots. Keep held rides out of the offer pool until hold_until, or drop the promise for rides.
- Rider dismissal of a failed ride ("Got it") is device-local; rides.week lacks is_cover.
- Driver GPS plugin, share sheet, local notifications not added (location is simulated/fallback).
- Out of scope per R5 spec: account deletion, profile edits, saved-places API, notification settings.
- Hosting still Render (spec says Cloud Run + Supabase); storage is local behind an interface.
