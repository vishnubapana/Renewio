<div align="center">

<img src="docs/screenshots/icon.png" alt="Renewio app icon — amber renewal clock on dark slate" width="128" />

# Renewio

**Sideloaded apps die in 7 days. Renewio keeps them alive from your menu bar.**

Renew unsigned IPAs from GitHub for Apple TV, iPhone, and iPad —
resigned with your Xcode Personal Team, no developer account needed.

[![Latest release](https://img.shields.io/badge/release-v1.5.1-ffd21e?style=flat-square)](https://github.com/vishnubapana/Renewio/releases)
[![macOS](https://img.shields.io/badge/macOS-14%2B-1A1A24?style=flat-square)](https://github.com/vishnubapana/Renewio/releases)
[![Devices](https://img.shields.io/badge/Apple%20TV%20%7C%20iPhone%20%7C%20iPad-F59E0B?style=flat-square)](https://github.com/vishnubapana/Renewio/releases)

<br />

<a href="https://github.com/vishnubapana/Renewio/releases"><strong>Download for Mac — v1.5.1</strong></a>

<img src="docs/screenshots/popover.png" alt="Renewio menu-bar popover showing Nuvio TV Active 4d 1h and Aether TV Renew soon 1d 11h, with Renew all button" width="360" />

</div>

## How it works

1. **Download** — Renewio fetches an unsigned `.ipa` from a GitHub release, or from a file you drop in.
2. **Sign** — Your IPAs are resigned on your Mac with your free Xcode Personal Team (`xcodebuild`, `codesign`).
3. **Install** — The signed app is sent to your paired Apple TV, iPhone, or iPad (`devicectl`), then checked before it's signed.

Every app wears a live countdown. When one runs low, you renew in one click — or renew everything at once.

<div align="center">

<img src="docs/screenshots/app-card.png" alt="Close-up of a Nuvio TV app card showing Active 4 days 1 hour with a green progress bar and amber renew button" width="480" />

<img src="docs/screenshots/settings.png" alt="Renewio Settings showing a paired Living Room TV device and Xcode readiness" width="360" />

Add a device and an app once. No re-signing by hand, no calendar reminders.

</div>

## Install

Download the latest `.dmg` from [Releases](https://github.com/vishnubapana/Renewio/releases), open it, and drag **Renewio** into Applications.

Or build from source:

```bash
./scripts/install-renewio.sh
open -a Renewio
```

## Requirements

- macOS 14 or later
- Xcode with tvOS and/or iOS platforms installed
- Apple ID signed into Xcode (Settings → Accounts)
- Device paired (Xcode → Window → Devices and Simulators)

<details>
<summary><strong>Set up in 2 minutes</strong></summary>

1. Click the menu-bar icon, then the gear (Settings).
2. Confirm your Team ID (auto-detected when possible).
3. Add a paired device.
4. Click **+ Add app** and paste a GitHub HTTPS clone URL (e.g. `https://github.com/bobsupra/NuvioTVOS.git`) or drop a local `.ipa`.
5. Save. From then on, renew from the app card — or let Auto-renew handle it.

</details>

<details>
<summary><strong>What makes it different</strong></summary>

- **Live 7-day countdown** per app, per device, with local expiry notifications.
- **Renew all** — refresh every app on a device in one action.
- **Update badges** — when a newer release is available, the card shows the new version.
- **Security check before you sign** — each release is shared-scanned and vetted; nothing installs on a blocked report.

</details>

<details>
<summary><strong>Under the hood</strong></summary>

- `Renewio/` — SwiftUI `MenuBarExtra` app (360pt popover, 1:1 UI in the screenshots above).
- `scripts/renewio.sh` — download → provision → resign → `devicectl install`.
- `scripts/build-renewio.sh` — Release build into `dist/`.
- `scripts/install-renewio.sh` — build, install to `/Applications`, create DMG.
- Config: `~/Library/Application Support/Renewio/config.json`. Logs: `~/Library/Logs/Renewio/`.

Shared security reports (Supabase + GitHub Actions scanners) are summarized in [progress.md](progress.md). Signing credentials never leave your Mac.

</details>

<details>
<summary><strong>Troubleshooting</strong></summary>

- **“Setup needed”** — add a Team ID, a paired device, and at least one app from Settings.
- **Renew fails** — open the error log in the app card and copy it; check that Xcode is signed in and the device is paired and unlocked.
- **Stale builds** — rebuild with `./scripts/build-renewio.sh` and relaunch.

</details>

<details>
<summary><strong>License</strong></summary>

Personal / private use unless otherwise noted.

</details>

<div align="center">

Built for people who sideload to Apple TV and don't want to re-sign every week.

[Releases](https://github.com/vishnubapana/Renewio/releases) · [Issues](https://github.com/vishnubapana/Renewio/issues)

</div>
