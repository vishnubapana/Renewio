# Renewio

Status: **implemented** (updated 2026-12-03). **v1.5.1** ships silent anonymous security auth (no login UI), anonymous auth hardening (edge-only grants, global scan quotas, GHA input binding), CI on macOS 15, IPA cache retention (keep 2), work-scratch cleanup, and scrollable security review details. **v1.5.0** introduced the shared pre-install security gate (Supabase + GHA), per-app Auto-update, and pinned-tag age overrides. Native macOS menu bar app that downloads unsigned IPAs from configurable GitHub repos (or local `.ipa` files), refreshes free/paid Xcode Personal Team profiles with Apple CLI tools, resigns apps, and installs them on paired Apple TV / iPhone / iPad devices via `devicectl`. Tracks each app per device with real provisioning profile expiry countdowns and local expiry notifications.

## Rebrand (2026-12-03) — pseudonym account

Repos transferred to the pseudonym account; commit authors rewritten to the canonical `wis3monk3y <364703814+wis3monk3y@users.noreply.github.com>` via `git filter-repo` (header-only pass missed `Co-authored-by` trailers with the owner identity on 4 Cursor Agent commits `bafac40`/`1624f21`/`a5c0a5f`/`e62997e` — second message-callback pass replaced those trailers, which is what `Contributors #3` and the hover tooltip were fed by); `v1.5.0` orphan ref rewritten + force-pushed; 7 stale `cursor/*` branches deleted locally and remotely; `origin` repointed to `git@github.com:wis3monk3y/Renewio.git`; README badge/Release/Issues URLs repointed. Scanner repo `wis3monk3y/renewio-security-scanners` transferred, single `Initial Renewio security scanners bundle` commit rewritten to the canonical email and force-pushed, tree verified clean. Verified: `git log origin/main --format='%H %s%n%b'` sweep returns zero old-identity hits, tracked-tree grep returns zero hits, and Contributors APIs show only `wis3monk3y + cursoragent`. Old account to be deleted/renamed by owner last.

## Security scanner verified (2026-12-04)

- **Per-install failure logs (fixed 2026-12-04):** failure cards used the global `RenewRunner.logTail` ("last run anywhere"), so e.g. a TV security-cooldown failure showed the previous iPhone install's log. Fix: `RenewRunner.logByInstallID` mirrors output into the active install's bucket (reset at `start`, cleared on dismiss), `surfacePreflightFailure` seeds a self-describing preflight log for its install, and `AppInstallCard.errorLog` prefers the per-install bucket with global/recent fallbacks. 27 tests, 0 failures; pushed `0430ada`.
- **Bug fixed:** `security-scanners/scripts/run-local.sh` built `artifact.json` with both `${PUBLISHED:+...}` and `${PUBLISHED:-null}` firing, duplicating the date and crashing `normalize_report.py` with `JSONDecodeError` on every dry-run. Fixed with explicit `PUBLISHED_JSON` conditional; mirrored to `renewio-security-scanners`.
- **Tested locally** (native tools via Homebrew: gitleaks 8.30.1, semgrep 1.188.0, osv-scanner 2.7.1; adapters download Linux binaries and are unusable on macOS): insecure fixture + synthetic IPA → `review_required` (gitleaks `github-pat` at `Secrets.swift:6`, ipa_light ATS + beacon URL); hash mismatch → exit 1 fail-closed before normalize; clean source + clean IPA → `checks_passed` with report digest. All 7 adapters ran; `incomplete` returned when tools failed.
- GHA (ubuntu) path unaffected — it uses the same scripts where Linux binaries work.

## App icon + README pitch (2026-12-03)

- **Icon:** full-bleed opaque 1024 master in [`Renewio/Resources/renewio-icon-1024.png`](Renewio/Resources/renewio-icon-1024.png) — slate gradient (#1C1C27 → #0E0E15), amber renewal ring + clock hand/dot (#F59E0B), 8% white hairline. No baked squircle (old PNG had pure-white corners at 255,255,255 — the "white sides" in Launchpad); glyph fills ~70% of safe area and stays legible at 16px. Regenerated into `AppIcon.iconset/`, `Assets.xcassets/AppIcon.appiconset/`, and `AppIcon.icns` (rebuilt via embedded-PNG `icns` writer; `iconutil` rejects this iconset on macOS 27 with "Invalid Iconset"). Menu-bar normal state switched to `arrow.clockwise.circle` to echo the single-loop tile.
- **README:** rewritten as a visual elevator pitch — new icon hero → real 1:1 popover screenshot → 3-step How it works → app-card + settings close-ups → Install → 4 collapsed `<details>` sections. Visible copy ~200 words (target <350). Technical/security detail above the fold is intentionally absent; see Security section below + [README.md](README.md) details.
- **Screenshots (real app, fake demo config):** [`docs/screenshots/popover.png`](docs/screenshots/popover.png) (Living Room TV · Nuvio TV Active 4d 1h · Aether TV Renew soon 1d 11h · Renew all), [`docs/screenshots/app-card.png`](docs/screenshots/app-card.png), [`docs/screenshots/settings.png`](docs/screenshots/settings.png) (top section only; discovered-device rows cropped to avoid real names/UDIDs), [`docs/screenshots/icon.png`](docs/screenshots/icon.png) (256px README hero). Demo config used `DEMO_TEAM_ID` / `demo-tv-01` / `com.demo.*`; real `~/Library/Application Support/Renewio/config.json` backed up first and restored byte-identical after capture (sha256 `5c53d10a...` before and after).

## Shared security verification (Supabase + GHA)

Pre-install gate (when **Require security review** is on):

1. Download the **original** GitHub IPA into the local cache (or use local path).
2. Compute **SHA-256** of that exact file.
3. Authenticated `request-scan` → Supabase dedupes by artifact identity and dispatches public GHA scanners.
4. Poll `check-eligibility` until a report exists (or fail closed).
5. UI: Checks Passed / Review Required / Blocked / Scanning / Scan Failed.
6. On allow (or Proceed after recording per-user approval), **re-verify hash**, then resign/install via existing `renewio.sh` using `--ipa` to the assessed file.

Signing credentials never leave the Mac. Shared reports are keyed by unsigned IPA hash + policy/scanner versions.

### Layout

- [`security-scanners/`](security-scanners/) — GHA workflow + adapters (identity, age, Semgrep, Gitleaks, OSV, IPA light) + Phase 5 stubs (MobSF, VT, release diff, AI)
- [`supabase/`](supabase/) — Postgres migration, Edge Functions (`request-scan`, `submit-report`, `check-eligibility`, `record-approval`, `revoke-approval`, `scan-status`, `recheck-vulns`)
- [`Renewio/Sources/Security/`](Renewio/Sources/Security/) — client, hasher, eligibility, approvals, IPA download

Configure `RenewioSupabaseURL` + `RenewioSupabaseAnonKey` in Info.plist (or env). The app uses **silent anonymous auth** (no login UI) — enable **Anonymous** under Supabase Auth → Providers on the Security-Scanner project. Create a **dedicated** Supabase project; do not apply migrations to unrelated apps. Prefer Pro (or keepalive) to avoid Free-tier pause.

**Anonymous auth security posture** (migrations `20261201000000_anonymous_auth_hardening` + `20261202000000_edge_only_and_abuse_guards`):
- Clients never use PostgREST — `anon`/`authenticated` have **zero** table grants; all access is via Edge Functions (`service_role`) with JWT or HMAC/cron secrets.
- RLS ownership policies remain as defense in depth (`auth.uid()` for private rows).
- `consume_scan_quota` enforces per-user daily + global hourly/daily caps (service_role only).
- `request-scan` validates GitHub identity, verifies the public release before dispatch, and sanitizes errors; scanner workflow binds inputs via `env:` (no shell interpolation) and uses GitHub API `published_at` for age policy.
- Client 401 recovery refreshes the Keychain refresh token before minting a new anonymous user.

Offline same-artifact renew: 72h grace if last local assessment was Checks Passed (or Review Required with a stored approval). Upgrades fail closed when the backend is unreachable.

## Install it

```bash
./scripts/install-renewio.sh
open -a Renewio
```

## Multi-device / multi-source model

Config v2 at `~/Library/Application Support/Renewio/config.json`:

- `devices[]`, `installs[]` (optional `lastIpaSha256`, `lastReportId`, `lastAssessmentStatus`, …)
- `autoRenewEnabled` — global master switch
- `installs[].autoUpdateEnabled` — per-app opt-in (default true)
- `securityReviewEnabled` — default on; gates on shared reports when configured

## What Renew does after security allow

`Contents/Resources/renewio.sh`: device check → use `--ipa` or fetch → provision → resign → `devicectl install`.

## License

Personal / private use unless otherwise noted.
