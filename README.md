# Jamf Connect Pulse (JCP) - A Troubleshooting Script

![Status](https://img.shields.io/badge/status-BETA-orange.svg)
![Version](https://img.shields.io/badge/version-2.0.0-green.svg)
![License](https://img.shields.io/badge/license-MIT-blue.svg)
![Shell](https://img.shields.io/badge/shell-bash-yellow.svg)
![macOS](https://img.shields.io/badge/macOS-13.0+-blue.svg)
![Jamf Pro](https://img.shields.io/badge/Jamf%20Pro-10.32+-orange.svg)

> **BETA:** This script is under active development. Test it on a non-production Mac before relying on it.

**Troubleshooting and pre-deployment validation tool for Jamf Connect environments**

---

## 🎯 Overview

JCP is an interactive diagnostic tool for IT administrators who manage Jamf Connect. It shows what is installed and what is actually running, checks profiles before you deploy them, collects logs for support cases, and walks through common fixes.

### Key Features

- ✅ **Active/Inactive detection** - See which Menu Bar and Login Window components are running, not just installed
- ✅ **Cross-reference validation** - Finds mismatches between apps, daemons, profiles and the authorization database
- ✅ **Pre-deployment validation** - Check a profile file (picker or paste) before it reaches devices
- ✅ **Known product issue detection** - PI110629, PI134088, PI136610 and PI138376
- ✅ **Multi-version support** - Jamf Connect 2.x (Classic) and 3.x+ (Self Service+ / Stand-alone)
- ✅ **Okta analysis** - Identifies the Okta engine type and checks its OIDC settings
- ✅ **Diagnostics and fixes** - License, Kerberos, Local Network permission, log collection, keychain and auth database repair
- ✅ **User analysis** - Jamf Connect migration status, AD mobile accounts and MDM-managed user status

---

## 📥 Installation

```bash
# Download the script
curl -O https://raw.githubusercontent.com/SudoSunshine/JCP/main/JCP_2_0_0.sh

# Make it executable
chmod +x JCP_2_0_0.sh

# Run with sudo (required for most options)
sudo ./JCP_2_0_0.sh
```

Options:

| Option | Effect |
|--------|--------|
| `--help`, `-h` | Print usage and exit |
| `--debug`, `-d` | Print every command as it runs (`set -x`). Use only on a test machine: the trace includes decoded license data |

### Requirements

- macOS 13.0 or later (the script warns on older versions)
- Jamf Connect (any version)
- Administrator rights (`sudo`)
- Standard macOS tools only (`dig`, `sqlite3`, `xmllint`, `plutil`, `profiles`, `log`). Nothing to install

---

## 🚀 Quick Start

### First Run

1. Run `sudo ./JCP_2_0_0.sh`
2. Select **1** (Check App Status) for the Menu Bar, Login Window, daemon and authorization database state, with cross-reference results
3. Select **3** (Inspect Profiles), then **3** (Both installed) to check the deployed profiles

### Common Use Cases

**Login problems**
```
1 → Check App Status          (is the Login Window registered? is the daemon running?)
5 → Kerberos + Local Network   (domain reachable? Local Network permission granted?)
4 → Collect Logs               (option 1 for the last 30 minutes)
```

**Before deploying a profile**
```
3 → Inspect Profiles → 5 (Check a profile file) → pick the .mobileconfig or .plist, or paste the XML
```

**License questions**
```
2 → Validate License           (status, expiry date, grace period, client limit)
```

---

## 📋 Menu

| # | Option | What it does |
|---|--------|--------------|
| 1 | Check App Status | Menu Bar and Login Window versions and Active/Inactive state, LaunchAgent, PAM module, daemon, authorization database, Kerberos, cross-reference checks. Optional full authorization database dump |
| 2 | Validate License | Reads the LicenseFile, shows status (Active, Grace Period, Expired), expiry, licensee and client limit. Checks LicenseFile is stored as `<data>` |
| 3 | Inspect Profiles | Installed Menu Bar and Login Window settings with descriptions and checks; authchanger configuration; check a profile file before deploying; describe every known setting |
| 4 | Collect Logs | Official `jamfconnect logs`, Menu Bar or Login Window history (24 h), a full snapshot (logs, Kerberos and state files, profiles), or live log streaming |
| 5 | Kerberos + Local Network | Realm reachability (with PI138376 subdomain check), ticket status, shortname comparison, forced ticket fetch, and the Local Network permission (TCC) state |
| 6 | Restart Jamf Connect Services | Restarts the Menu Bar app and checks the daemon |
| 7 | Clear Kerberos Tickets | Destroys the console user's tickets |
| 8 | Reset Keychain Items | Removes Jamf Connect keychain items for the console user (asks first) |
| 9 | Force Password Prompt | Clears saved Jamf Connect credentials and restarts the app (asks first) |
| 10 | Fix Authorization Database | Checks the authorization database and resets it to macOS default, then re-enables Jamf Connect (asks first) |
| 11 | Modify Login Window | Enables or disables the Jamf Connect Login Window with authchanger |
| 12 | Privilege Elevation Control | Elevate or demote the current user, check admin status and promotion count, view elevation logs |
| 13 | User Analysis | Console user MDM status; Jamf Connect, not-migrated and AD mobile accounts with a migration percentage; MDM-managed user guidance |
| 14 | Documentation & Resources | Opens Jamf Connect docs, support pages and the GitHub repo (0 opens all) |
| 15 | Update Jamf Connect | Downloads the latest package, checks its signature, installs it |
| 16 | Uninstall Jamf Connect | Removes Jamf Connect apps, daemons, LaunchAgents, login components, profiles and user defaults. **Also removes Self Service+** |
| 17 | Exit | |

Destructive options (8, 9, 10, 16) ask for confirmation first. Ctrl-D at the main menu exits.

---

## 🔍 Profile Inspection

Inspection works on installed managed preferences and on files you choose:

- **Installed:** `/Library/Managed Preferences/com.jamf.connect.plist` (Menu Bar) and `com.jamf.connect.login.plist` (Login Window)
- **Upload:** pick a file (native file picker) or paste XML. Signed profiles and `.mobileconfig` wrappers are refused with the reason, because their settings can't be read. Upload the unsigned settings plist for the `com.jamf.connect` domain instead
- **Secrets:** client secrets are only reported as `[SET]`. Their values are never read or printed

Each setting is shown with a short description. The checks look for the keys the chosen identity provider requires, plus the known product issues below.

---

## 🔍 Known Product Issues (PI) Detection

### PI110629: LicenseFile Data Type Mismatch
**Issue:** LicenseFile using `<string>` instead of `<data>`
**Impact:** License not detected, trial mode or blocked usage
**Detection:** Menu Bar and Login Window profiles
**Fix:** Change XML tag from `<string>` to `<data>`

### PI136610: HelpURL + OIDCUsePassthroughAuth
**Issue:** Help web view loads on top of the authentication web view
**Impact:** Stacking web views, stranded users
**Detection:** Login Window profiles
**Fix:** Remove HelpURL if users report issues

### PI134088: ROPG First-Try Failure
**Issue:** Incorrect password on the first attempt causes verification failure
**Impact:** User must re-enter the password after successful IdP authentication
**Detection:** Login Window profiles with OIDCUsePassthroughAuth
**Recommendation:** Tell users to enter the correct password the first time

### PI138376: Subdomain Kerberos Realm
**Issue:** Jamf Connect queries the parent domain for a Kerberos realm that is a subdomain
**Symptom:** `OffDomain` errors while manual `kinit` works
**Detection:** Option 5 when the realm is a subdomain and its SRV record can't be found
**Status:** Under investigation by Jamf. Check Jamf Support for updates

---

## 🔐 Okta Analysis

When the identity provider is an Okta type, inspection reports the engine and its requirements:

- **Classic Engine** (`Okta`)
- **Identity Engine** (`OktaIdentityEngine`): Interaction Code grant, `okta.users.read` scope, Authentication policy allowing Password
- **OpenID Connect** (`Okta-OIDC`): Resource Owner Password grant for ROPG, Implicit (hybrid) grant for the login window, `okta.users.read` scope

Login Window checks also cover the redirect URI (`https://127.0.0.1/jamfconnect`) and that group-based access (OIDCAdmin, OIDCSecondaryAccess) has a `groups` scope.

---

## 🛡️ Safety Notes

- The script runs as root. Per-user items (Kerberos tickets, keychain, `open`, defaults) are run as the console user
- Logs and copied profile state can contain tokens and ticket data. The script uses `umask 077` and writes into a new folder in `/tmp` by default. Delete the folder after sharing it
- Uninstall (16) also removes Self Service+. Back up anything you need first
- Update (15) installs only a package signed with Jamf's team ID (483DWKW443)

---

## 📊 Version Support

| Version | Architecture | JCMB Location | JCLW Location | Detection |
|---------|--------------|---------------|---------------|-----------|
| ≤ 2.45.1 | Classic (unified) | /Applications/Jamf Connect.app | Same app | ✅ Full |
| 3.0+ | Modern (split) | Self Service+.app | SecurityAgentPlugins | ✅ Full |

macOS 13.0 or later.

---

## 🧪 Testing

```bash
bash tests/run-tests.sh
```

Runs 40 checks of the helpers and profile validation against `JCP_2_0_0.sh`, using the fixtures in `tests/fixtures/`. The manual test plan is in [JCP_v1_9_0_TEST_SUITE.md](JCP_v1_9_0_TEST_SUITE.md).

---

## 🤝 Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

---

## 📝 License

MIT License. See [LICENSE](LICENSE).

---

## 👥 Credits

**Author:** Ellie Romero (Sunshine)
**GitHub:** [@SudoSunshine](https://github.com/SudoSunshine)

---

## 📚 Documentation

- [Changelog](CHANGELOG.md): version history
- [Test Suite](JCP_v1_9_0_TEST_SUITE.md): manual test plan
- [Contributing](CONTRIBUTING.md)

---

**Current Version:** 2.0.0 (BETA)
**Last Updated:** December 20, 2026
