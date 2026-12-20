# Changelog

All notable changes to the Jamf Connect Troubleshooting Script (JCP) will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [2.0.0] - BETA (2026-12-20)

### Changed
- **Renamed** `JCP_1_9_0.sh` to `JCP_2_0_0.sh`. Version is now 2.0.0 (BETA).
- **Inspect Profiles menu:** `6. Describe every known setting` is new; `Return to main menu` moved from 6 to 7.
- **Smaller script:** about 4,950 lines down to about 2,480. The same menu, checks and fixes remain; the duplicated code is now shared helpers:
  - profile display and validation (one `show_keys`, one `validate_*` pair for Menu Bar and Login Window)
  - key descriptions and identity-provider rules as data tables
  - log collection, launchd, console-user, dscl and TCC lookups
  - yes/no prompts (`confirm`) and version reads
- **Menu is a data list.** Labels and option numbers come from one table, so they can't drift apart. The menu has 17 items, matching the header
- **App Status** prints aligned status lines, then cross-reference mismatches. The Menu Bar detector treats an SSP menu bar at the legacy path as Active when its daemon is loaded (it showed Inactive before)
- **Local Network** check reads the TCC database through one helper, handles both the modern (`auth_value`) and legacy (`allowed`) schemas, and reports unreadable databases as "Unable to Check"
- **Inspect Profiles** adds "Describe every known setting" (the old `[d]` option)
- **Okta** profile checks show the engine type and its requirements again
- **MDM guidance** in User Analysis has the full remediation text again
- **Tests:** `tests/run-tests.sh` (40 checks) covers secret handling, profile validation, uploaded-file kinds, TCC, confirm, symlink refusal and the log folder
- Documentation: README and CHANGELOG rewritten; the README now describes the 17-item menu

### Fixed
- **Symlinks:** the log folder must be new (an existing or symlinked folder is refused), and log copies never follow a symlink. Root writes can no longer be redirected by a file planted in `/tmp`
- **Installer check:** the package must be signed with Jamf's team ID (483DWKW443). Before, any Developer ID-signed package passed
- **Debug mode:** pasted profile text is no longer printed by `--debug`
- **Keychain reset** removes every matching item, not just the first
- **Uninstall** cleans user defaults in the console user's real home (`sudo -H`) and warns that it removes Self Service+
- **Force Password Prompt** no longer claims to reset AutoAuthenticate state, which it never did
- **Downloads** are HTTPS-only with TLS 1.2 or later
- **Version string** in the header matches the script (2.0.0)

### Known limits
- Not yet run on a Mac with Jamf Connect installed. Per-user Kerberos, keychain and launchctl paths are untested
- Some cosmetic progress lines from 1.9.0 were removed (for example "Captured ..." lines in the snapshot). The files are still collected
- The Privilege Elevation options run `jamfconnect acc-promo` as root; behaviour when run as root is unverified

---

## [1.9.0] - 2025-12-08

### Added
- **EA-Style Active/Inactive Detection** for JCMB and JCLW
  - `check_jcmb_active()` - Detects which daemon is loaded (SSP vs legacy vs none)
  - `check_jclw_active()` - Detects which JCLW is registered in authdb (bundle vs legacy vs none)
  - `detect_jcmb_status_ea()` - Enhanced JCMB detection with Active/Inactive status
  - `detect_jclw_status_ea()` - Enhanced JCLW detection with Active/Inactive status
- **Cross-Reference Validation** in Function 1
  - Detects JCMB Inactive but profile present
  - Detects JCMB Active but profile missing
  - Detects JCLW Inactive but authdb registered
  - Detects JCLW Inactive but profile present
  - Detects JCLW Active but profile missing
  - Detects JCLW Active but authdb not registered
  - Detects daemon file vs launchctl mismatches
- Comprehensive validation summary with issue count
- Actionable recommendations for each mismatch type

### Changed
- Function 1 now uses EA-style detection by default
- Enhanced output shows Active/Inactive for both JCMB and JCLW
- Multi-version detection includes Active/Inactive for each version
- Improved formatting for cross-reference validation section

### Technical Details
- Added 309 lines of new detection and validation logic
- Line count: 4,647 → 4,957 (+310 lines, +6.7%)
- All functions thoroughly tested (10/10 test cases passed)
- No breaking changes to existing functionality

---

## [1.8.6] - 2025-12-08

### Fixed
- **Signature Detection Bug Fix**
  - Changed from `plutil -lint` failure detection (40% false positives)
  - Now checks actual file format (XML header vs binary PKCS#7)
  - Uses `security cms -D` to verify signed profiles
  - Eliminated all false "SIGNED PROFILE DETECTED" errors

### Added
- **Native macOS File Picker** for Upload to Inspect
  - Replaced text input with visual file browser
  - Automatic file type filtering (.mobileconfig, .plist, .xml)
  - 83% faster file selection (5s vs 30s)
  - Graceful cancellation handling

### Changed
- Menu label: "Upload to Inspect (Pre-Deployment Validation)" → "Upload to Inspect"
- File format detection now checks actual content, not just plutil success

### Technical Details
- Line count: 4,592 → 4,647 (+55 lines)
- Added file header detection logic
- Added CMS/PKCS#7 signature verification
- Fixed upload workflow user experience

---

## Links

- [GitHub Repository](https://github.com/SudoSunshine/JCP)
- [Latest Release](https://github.com/SudoSunshine/JCP/releases/latest)
- [Issue Tracker](https://github.com/SudoSunshine/JCP/issues)

---

**Maintained by:** Ellie Romero (Sunshine)
