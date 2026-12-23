#!/bin/bash
#
# JCP_2_0_0.sh
#
# Author:   Ellie Romero (https://github.com/SudoSunshine)
# Version:  2.0.0 (BETA)
# Updated:  2026-12-20
#
# Jamf Connect Pulse: an interactive troubleshooting menu for Jamf Connect. Checks
# the app and license, inspects profiles, collects logs and fixes common problems.
# BETA: test on a non-production Mac before relying on it.
#
# Run:      sudo ./JCP_2_0_0.sh     (add --debug or -d for trace output; --help shows usage)
# Requires: macOS 13.0 or later. Root is needed for most menu items.
#
# Menu (in order):
#    1.  Check App Status (JCMB/JCLW, LaunchAgent, PAM, Daemon, Login Window, Kerberos)
#    2.  Validate License (status, expiration, grace period, PI110629)
#    3.  Inspect Profiles (installed Menu Bar/Login Window, authchanger, check a file before deploying)
#    4.  Collect Logs (official command, Menu Bar, Login Window, full snapshot, live stream)
#    5.  Kerberos Troubleshooting (plus Local Network permission check)
#    6.  Restart Jamf Connect Services
#    7.  Clear Kerberos Tickets
#    8.  Reset Keychain Items
#    9.  Force Password Prompt
#   10.  Fix Authorization Database
#   11.  Modify Login Window (enable/disable)
#   12.  Privilege Elevation Control
#   13.  User Analysis (JC migration, mobile accounts, MDM status)
#   14.  Documentation & Resources
#   15.  Update Jamf Connect
#   16.  Uninstall Jamf Connect
#   17.  Exit
#
# Exit codes:
#   0  Normal exit, or --help
#   1  Not run as root
################################################################################
#   10.  Fix Authorization Database
#   11.  Modify Login Window (enable/disable)
#   12.  Privilege Elevation Control
#   13.  User Analysis (JC migration, mobile accounts, MDM status)
#   14.  Documentation & Resources
#   15.  Update Jamf Connect
#   16.  Uninstall Jamf Connect
#   17.  Exit

# ============================================================================
# 1. Settings
# ============================================================================
red='\033[0;31m'
green='\033[0;32m'
yellow='\033[1;33m'
purple='\033[0;35m'
cyan='\033[0;36m'
nc='\033[0m' # no color

readonly SCRIPT_VERSION="2.0.0"
readonly MIN_OS_VERSION="13.0"
DEBUG_MODE=0
umask 077  # logs and profile copies can contain tokens and ticket data

readonly JAMF_CONNECT_APP="/Applications/Jamf Connect.app"
readonly SSP_APP="/Applications/Self Service+.app"
readonly AUTHCHANGER_BIN="/usr/local/bin/authchanger"
readonly PAM_MODULE="/usr/local/lib/pam/pam_saml.so.2"

# Managed preference plists
readonly MENU_PLIST_DEF="/Library/Managed Preferences/com.jamf.connect.plist"
readonly LOGIN_PLIST_DEF="/Library/Managed Preferences/com.jamf.connect.login.plist"
readonly AUTHCHANGER_PLIST_DEF="/Library/Managed Preferences/com.jamf.connect.authchanger.plist"

# LaunchAgent/Daemon paths
readonly JC_LAUNCHAGENT="/Library/LaunchAgents/com.jamf.connect.plist"
readonly JC_DAEMON_CLASSIC="/Library/LaunchDaemons/com.jamf.connect.daemon.plist"
readonly JC_DAEMON_SSP="/Library/LaunchDaemons/com.jamf.connect.daemon.ssp.plist"

# Privilege Elevation logs
readonly PRIVILEGE_LOG="/Library/Logs/JamfConnect/UserElevationReasons.log"

# Log directory base
LOG_BASE="/tmp"
TIMESTAMP="$(date +"%Y-%m-%d_%H-%M-%S")"

# URLs
readonly JAMF_ACCOUNT_URL="https://account.jamf.com/"

readonly THRESHOLD="2.45.1"  # Classic cutoff - versions above this are SSP/Stand-alone

# ============================================================================
# 2. Helpers
# ============================================================================
# 2.1 version_gt: return 0 if version V1 is newer than version V2.
# Args: V1, V2.
version_gt() {
  # Returns true (0) if $1 > $2 using semantic version comparison
  local v1="$1" v2="$2"
  [ -z "$v1" ] && return 1
  if [ "$(printf '%s\n%s\n' "$v1" "$v2" | sort -V | head -n1)" != "$v1" ]; then
    return 0
  else
    return 1
  fi
}

# 2.2 get_ver: print the app version from a plist. Args: plist path.
get_ver() {
  # Safely read CFBundleShortVersionString from a plist if it exists
  local plist="$1"
  if [ -f "$plist" ]; then
    /usr/bin/defaults read "$plist" CFBundleShortVersionString 2>/dev/null
  fi
}

# 2.3 classify_jclw: print Stand-alone or Classic for a Login Window version. Args: version.
classify_jclw() {
  # Classify Jamf Connect Login Window as Stand-alone vs Classic using THRESHOLD
  # Versions > 2.45.1 are Stand-alone
  local v="$1"
  if version_gt "$v" "$THRESHOLD"; then
    echo "Stand-alone"
  else
    echo "Classic"
  fi
}

# Jamf Connect App / JCMB / JCLW Paths
# Menu Bar (JCMB)
# JC 3.0+ menu bar is embedded within Self Service+
readonly SSP_MB_PLIST="/Applications/Self Service+.app/Contents/MacOS/Jamf Connect.app/Contents/Info.plist"
# JC 2.x classic menu bar
readonly LEGACY_MB_PLIST="/Applications/Jamf Connect.app/Contents/Info.plist"

# Login Window (JCLW)
# JC 3.0+ uses dedicated bundle
readonly JCLW_BUNDLE_PLIST="/Library/Security/SecurityAgentPlugins/JamfConnectLogin.bundle/Contents/Info.plist"
# JC 2.x can also provide version info from the main app
readonly LEGACY_JC_PLIST="/Applications/Jamf Connect.app/Contents/Info.plist"

# 2.4 active_if: print Active if the two values match, otherwise Inactive. Args: actual, expected.
active_if() { [ "$1" = "$2" ] && echo Active || echo Inactive; }  # ACTUAL EXPECTED


# 2.5 check_jcmb_active: Check which JCMB LaunchDaemon is loaded (returns: "ssp", "legacy", or
#     "none")
check_jcmb_active() {
  # Check if SSP daemon is loaded
  if launchd_loaded com.jamf.connect.daemon.ssp; then
    echo "ssp"
    return
  fi
  
  # Check if Classic/legacy daemon is loaded
  if launchd_loaded com.jamf.connect.daemon; then
    echo "legacy"
    return
  fi
  
  # No JCMB daemon loaded
  echo "none"
}

# 2.6 check_jclw_active: Check which JCLW is registered in authorization database (returns:
#     "bundle", "legacy", or "none")
check_jclw_active() {
  # Get the full authdb mechanisms list
  local authdb_output
  authdb_output=$(security authorizationdb read system.login.console 2>/dev/null)
  
  # Check if JamfConnectLogin mechanism is present
  if echo "$authdb_output" | grep -qi "JamfConnectLogin"; then
    # Try to detect SecurityAgentPlugins path (modern bundle)
    if echo "$authdb_output" | grep -q "SecurityAgentPlugins"; then
      echo "bundle"
      return
    fi
    
    # Try to detect /Applications/Jamf Connect.app path (legacy)
    if echo "$authdb_output" | grep -q "Applications/Jamf Connect"; then
      echo "legacy"
      return
    fi
    
    # JamfConnectLogin present but can't determine exact path
    # This shouldn't happen, but default to bundle (modern standard)
    echo "bundle"
  else
    # No JamfConnectLogin registered at all
    echo "none"
  fi
}

# 2.7 detect_jcmb_status_ea: EA-Style JCMB detection with Active/Inactive status
# Menu Bar as "JCMB <SSP|Classic> <ver> (Active|Inactive)". Active means its own daemon is loaded.
detect_jcmb_status_ea() {
  local ssp_ver classic_ver legacy_ssp out daemon
  daemon="$(check_jcmb_active)"                 # ssp | legacy | none
  ssp_ver="$(get_ver "$SSP_MB_PLIST")"
  classic_ver="$(get_ver "$LEGACY_MB_PLIST")"
  legacy_ssp=""
  # Above THRESHOLD at the legacy path means an SSP menu bar, not Classic
  if [ -n "$classic_ver" ] && version_gt "$classic_ver" "$THRESHOLD"; then legacy_ssp="$classic_ver"; classic_ver=""; fi
  if [ -z "$ssp_ver" ] && [ -n "$legacy_ssp" ]; then ssp_ver="$legacy_ssp"; legacy_ssp=""; fi

  if [ -n "$ssp_ver" ]; then
    out="JCMB SSP $ssp_ver ($(active_if "$daemon" ssp))"
  elif [ -n "$classic_ver" ]; then
    out="JCMB Classic $classic_ver ($(active_if "$daemon" legacy))"
  else
    echo "JCMB: None detected"; return
  fi
  [ -n "$ssp_ver" ] && [ -n "$classic_ver" ] && out+=" (also found JCMB Classic $classic_ver - $(active_if "$daemon" legacy))"
  [ -n "$legacy_ssp" ] && out+=" (also found JCMB SSP $legacy_ssp at legacy path)"
  echo "$out"
}

# 2.8 detect_jclw_status_ea: EA-Style JCLW detection with Active/Inactive status
# Login Window as "JCLW <Stand-alone|Classic> <ver> (Active|Inactive)". Active means it is registered in the authdb.
detect_jclw_status_ea() {
  local bundle_ver legacy_ver loc out
  loc="$(check_jclw_active)"                    # bundle | legacy | none
  bundle_ver="$(get_ver "$JCLW_BUNDLE_PLIST")"
  legacy_ver="$(get_ver "$LEGACY_JC_PLIST")"
  # Above THRESHOLD at the legacy path is the SSP menu bar, not the login window
  if [ -n "$legacy_ver" ] && version_gt "$legacy_ver" "$THRESHOLD"; then legacy_ver=""; fi

  if [ -n "$bundle_ver" ]; then
    out="JCLW $(classify_jclw "$bundle_ver") $bundle_ver ($(active_if "$loc" bundle))"
    [ -n "$legacy_ver" ] && out+=" (also found JCLW $(classify_jclw "$legacy_ver") $legacy_ver - $(active_if "$loc" legacy))"
  elif [ -n "$legacy_ver" ]; then
    out="JCLW $(classify_jclw "$legacy_ver") $legacy_ver ($(active_if "$loc" legacy))"
  else
    out="JCLW: None detected"
  fi
  echo "$out"
}

# 2.9 days_between: print the whole days from one date to another. Args: start, end (YYYY-MM-DD).
days_between() {
  # days_between "YYYY-MM-DD" "YYYY-MM-DD" -> whole days from start to end
  # Plain date(1), not python3: on a stock Mac python3 can trigger the Command Line Tools prompt.
  # -u parses as UTC so DST days (23h/25h) can't shift the result by one.
  local s_epoch e_epoch
  s_epoch=$(date -j -u -f "%Y-%m-%d" "$1" "+%s" 2>/dev/null)
  e_epoch=$(date -j -u -f "%Y-%m-%d" "$2" "+%s" 2>/dev/null)
  if [ -z "$s_epoch" ] || [ -z "$e_epoch" ]; then
    return 1
  fi
  echo $(( (e_epoch - s_epoch) / 86400 ))
}

# 2.10 console_user: Console user (the person at the screen). Empty if nobody is logged in.
console_user() {
  scutil <<< "show State:/Users/ConsoleUser" | awk '/Name :/ && ! /loginwindow/ { print $3 }'
}

# 2.11 as_console_user: Per-user state (Kerberos tickets, keychain) belongs to the console user, not
#     root.
as_console_user() {
  local u
  u="$(console_user)"
  [ -n "$u" ] || return 1
  sudo -u "$u" "$@"
}

# 2.12 open_for_console: Opens a file or URL in the console user's GUI session. Plain `open` run as
#     root lands in no visible session.
open_for_console() {
  local u
  u="$(console_user)"
  if [ -z "$u" ]; then open "$@"; return; fi
  launchctl asuser "$(id -u "$u")" sudo -u "$u" /usr/bin/open "$@"
}

# 2.13 launchd_loaded: Is a launchd job loaded? (launchctl list columns: PID Status Label)
launchd_loaded() { launchctl list 2>/dev/null | awk -v l="$1" '$3 == l { found = 1 } END { exit !found }'; }

# 2.14 dscl_attr: One attribute of a local directory record. Keeps the whole value (awk '{print $2}'
#     cuts at the first space)
dscl_attr() { dscl . -read "/Users/$1" "$2" 2>/dev/null | sed -n "s/^$2: //p"; }

# 2.15 user_home_of: Home directory of a local user (awk '{print $2}' would cut paths that contain
#     spaces)
user_home_of() { dscl . -read "/Users/$1" NFSHomeDirectory 2>/dev/null | sed 's/^NFSHomeDirectory: //'; }

# 2.16 confirm: Yes/no prompt. Only y or Y counts as yes; Ctrl-D counts as no.
confirm() { local answer; read -r -p "$1" answer; [[ "$answer" =~ ^[Yy]$ ]]; }

# 2.17 prompt_log_dir: Asks where to save logs (blank = default). Prints the new folder, or fails.
prompt_log_dir() {
  local dir
  read -r -p "Directory to save logs (default: ${LOG_BASE}): " dir
  dir="${dir:-$LOG_BASE}"
  if [[ "$dir" != /* ]]; then
    echo -e "${red}Please enter an absolute path starting with /.${nc}" >&2
    return 1
  fi
  dir="${dir%/}/jamfconnect_logs_${TIMESTAMP}"
  # Parents may be new; the final folder must be new too (refuses a planted or symlinked folder)
  if ! { mkdir -p "${dir%/*}" && mkdir "$dir"; } 2>/dev/null; then
    echo -e "${red}Could not create ${dir}. Choose another folder.${nc}" >&2
    return 1
  fi
  echo "$dir"
}

# 2.18 remove_launchagent: Unloads a LaunchAgent in the console user's session (uid 0 = nobody
#     logged in), then deletes its plist
remove_launchagent() {  # PLIST UID
  [ -f "$1" ] || return 0
  echo "Removing $1..."
  [ "$2" -ne 0 ] && /bin/launchctl bootout "gui/$2" "$1" 2>/dev/null
  rm -f "$1"
}

# System accounts to exclude from user checks (customizable for your environment)
readonly SYSTEM_ACCOUNTS=("jamfManagement" "_mbsetupuser" "root" "daemon" "nobody")

# 2.19 is_system_account: return 0 if the user is a macOS system account. Args: user name.
is_system_account() {
  # Check if a user is a system/management account that should be excluded
  local user="$1"
  for sys_account in "${SYSTEM_ACCOUNTS[@]}"; do
    if [[ "$user" == "$sys_account" ]]; then
      return 0  # Is system account
    fi
  done
  return 1  # Not system account
}

# 2.20 check_jamf_connect_attributes: return 0 if the user has Jamf Connect attributes. Args: user
#     name.
# Also sets the JC_ATTR_* variables with the details.
check_jamf_connect_attributes() {
  # ENHANCED: Check ALL Jamf Connect attributes for comprehensive detection
  # Returns: 0 if user is JC user, 1 if not
  # Also sets global variables with attribute details
  local user="$1"
  
  # Check all possible JC attributes
  local network_user oidc_provider azure_user okta_user network_signin
  
  network_user=$(dscl_attr "$user" NetworkUser)
  oidc_provider=$(dscl_attr "$user" OIDCProvider)
  azure_user=$(dscl_attr "$user" AzureUser)
  okta_user=$(dscl_attr "$user" OktaUser)
  network_signin=$(dscl_attr "$user" NetworkSignIn)
  
  # Export findings for detailed reporting
  export JC_ATTR_NETWORK_USER="$network_user"
  export JC_ATTR_OIDC_PROVIDER="$oidc_provider"
  export JC_ATTR_AZURE_USER="$azure_user"
  export JC_ATTR_OKTA_USER="$okta_user"
  export JC_ATTR_NETWORK_SIGNIN="$network_signin"
  
  # User is a JC user if ANY of these attributes exist
  if [ -n "$network_user" ] || [ -n "$oidc_provider" ] || [ -n "$azure_user" ] || [ -n "$okta_user" ]; then
    return 0  # Is JC user
  else
    return 1  # Not JC user
  fi
}

# 2.21 get_user_aliases: print the record names of a user account. Args: user name.
get_user_aliases() {
  # Get all aliases for a user account (helpful for troubleshooting)
  local user="$1"
  local aliases
  
  aliases=$(dscl . read /Users/"$user" RecordName 2>/dev/null | tail -n +2 | tr '\n' ' ' | xargs)
  echo "$aliases"
}

# 2.22 check_mobile_account: return 0 if the account is a mobile (network or AD-bound) account.
#     Args: user name.
check_mobile_account() {
  # Check if user is a mobile/network account (AD-bound) using OriginalNodeName
  local user="$1"
  local original_node
  
  original_node=$(dscl_attr "$user" OriginalNodeName)
  
  if [ -n "$original_node" ]; then
    export MOBILE_ACCOUNT_NODE="$original_node"
    return 0  # Is mobile account
  else
    return 1  # Not mobile account
  fi
}

# 2.23 get_all_users_with_passwords: print the names of local accounts that have a password set.
get_all_users_with_passwords() {
  # Get list of all users who have passwords (excludes service accounts)
  dscl . list /Users Password | awk '$2 != "*" {print $1}'
}

TMP_DIR="$(mktemp -d)"  # private per-user dir; replaces predictable /tmp names
# 2.24 cleanup: delete the temporary folder. Runs on exit.
cleanup() {
  rm -rf "$TMP_DIR"
}

trap cleanup EXIT

if [[ "$1" == "--debug" || "$1" == "-d" ]]; then
  DEBUG_MODE=1
  set -x
fi

if [[ "$1" == "--help" || "$1" == "-h" ]]; then
  echo "Usage: sudo $0 [--debug|-d]"
  echo "Interactive Jamf Connect troubleshooting menu. Requires sudo."
  exit 0
fi

if [ "$EUID" -ne 0 ]; then
  echo -e "${red}This script requires root privileges for most functions.${nc}"
  echo -e "${yellow}Please run with: sudo $0${nc}"
  exit 1
fi

CURRENT_OS_VERSION="$(sw_vers -productVersion)"
if version_gt "$MIN_OS_VERSION" "$CURRENT_OS_VERSION"; then
  OS_STATUS_MSG="${yellow}Warning: macOS version ${CURRENT_OS_VERSION} is less than the minimum requirement of ${MIN_OS_VERSION}.${nc}"
else
  OS_STATUS_MSG="${green}macOS version ${CURRENT_OS_VERSION} meets the minimum requirement of ${MIN_OS_VERSION}.${nc}"
fi

# ============================================================================
# 3. Check App Status
# ============================================================================
# 3.1 status_line: One aligned status line
status_line() { printf "  %-30s %s\n" "$1" "$2"; }

# 3.2 mismatch: A cross-reference mismatch: TITLE, then detail lines. Counted in ISSUES.
mismatch() {
  local title="$1"; shift
  ISSUES=$((ISSUES + 1))
  echo -e "${yellow}⚠️  ${title}${nc}"
  printf "     %s\n" "$@"
  echo
}

# 3.3 check_app_status: menu 1. Check the app, LaunchAgent, PAM, daemon, login window and Kerberos
#     state.
# Reports any mismatch between them.
check_app_status() {
  local jcmb jclw jcmb_primary jclw_primary daemon_file daemon_label loaded reg realm tickets ssp_ver app_ver
# ============================================================================
# 4. Profile Inspection
# ============================================================================
  ISSUES=0
  echo -e "${purple}=== Check App Status ===${nc}"
  echo

  jcmb="$(detect_jcmb_status_ea)"; jclw="$(detect_jclw_status_ea)"
  status_line "Menu Bar" "$jcmb"
  status_line "Login Window" "$jclw"
  if [ -d "$SSP_APP" ]; then
    ssp_ver="$(get_ver "$SSP_APP/Contents/Info.plist")"
    status_line "Self Service+" "installed ${ssp_ver:+(v$ssp_ver)}"
  fi
  if [ -d "$JAMF_CONNECT_APP" ]; then
    app_ver="$(get_ver "$JAMF_CONNECT_APP/Contents/Info.plist")"
    status_line "Jamf Connect.app" "${app_ver:-version unknown}"
  else
    status_line "Jamf Connect.app" "not in /Applications"
  fi
  status_line "PAM module (pam_saml)" "$([ -f "$PAM_MODULE" ] && echo present || echo NOT present)"
  if [ -f "$JC_LAUNCHAGENT" ]; then
    status_line "LaunchAgent (PKG)" "$(launchd_loaded com.jamf.connect && echo running || echo not running)"
  else
    status_line "LaunchAgent (PKG)" "not installed"
  fi

  # Daemon: SSP (JC 3.0+) or Classic (JC 2.x)
  if [ -f "$JC_DAEMON_SSP" ]; then daemon_file=ssp; daemon_label=com.jamf.connect.daemon.ssp
  elif [ -f "$JC_DAEMON_CLASSIC" ]; then daemon_file=legacy; daemon_label=com.jamf.connect.daemon
  else daemon_file=none; daemon_label=""; fi
  loaded="$(check_jcmb_active)"
  if [ "$daemon_file" = none ]; then
    status_line "Daemon" "not installed"
  else
    status_line "Daemon ($daemon_file)" "$(launchd_loaded "$daemon_label" && echo running || echo not running)"
  fi

  if [ -x "$AUTHCHANGER_BIN" ]; then
    reg=disabled
    "$AUTHCHANGER_BIN" -print 2>&1 | grep -iq -- "-JamfConnect" && reg=enabled
  else
    reg=unknown
  fi
  status_line "Login window (authdb)" "Jamf Connect $reg"

  realm="$(plist_get "$MENU_PLIST_DEF" Kerberos:Realm)"
  if [ -n "$realm" ]; then
    tickets="$(as_console_user klist 2>/dev/null | grep -c krbtgt)"
    status_line "Kerberos realm" "$realm ($tickets ticket(s))"
  else
    status_line "Kerberos" "not configured"
  fi
  echo

  echo -e "${cyan}=== Cross-Reference Validation ===${nc}"
  echo
  # The "(also found ...)" suffix also contains Active/Inactive, so compare the primary part only
  jcmb_primary="${jcmb%% (also*}"; jclw_primary="${jclw%% (also*}"

  if [[ "$jcmb_primary" == *Inactive* ]] && [ -f "$MENU_PLIST_DEF" ]; then
    mismatch "Menu Bar is Inactive but its profile is deployed" \
      "Expected: the Menu Bar daemon running" "Action: check the LaunchDaemon or the profile deployment"
  fi
  if [[ "$jcmb_primary" == *Active* ]] && [ ! -f "$MENU_PLIST_DEF" ]; then
    mismatch "Menu Bar is Active but no Menu Bar profile is deployed" "Action: deploy the Menu Bar configuration profile"
  fi
  if [[ "$jclw_primary" == *Inactive* ]]; then
    [ "$reg" = enabled ] && mismatch "Login Window is Inactive but still registered in the authdb" \
      "Possible: a registration pointing at a removed component" "Action: run authchanger to update or remove it"
    [ -f "$LOGIN_PLIST_DEF" ] && mismatch "Login Window is Inactive but its profile is deployed" \
      "Action: run authchanger to enable it"
  fi
  if [[ "$jclw_primary" == *Active* ]]; then
    [ "$reg" = disabled ] && mismatch "Login Window is Active but not registered in the authdb" \
      "Action: investigate the installation or run authchanger"
    [ -f "$LOGIN_PLIST_DEF" ] || mismatch "Login Window is Active but no Login Window profile is deployed" \
      "Action: deploy the Login Window configuration profile"
  fi
  if [ "$daemon_file" != "$loaded" ]; then
    mismatch "Daemon file and running daemon disagree" "Daemon file: $daemon_file   Loaded: $loaded" \
      "Action: restart the Mac or load the LaunchDaemon"
  fi

  if [ "$ISSUES" -eq 0 ]; then
    echo -e "${green}✓ No configuration mismatches detected${nc}"
  else
    echo -e "${yellow}Found $ISSUES cross-reference issue(s). Review the actions above.${nc}"
  fi
  echo
  read -r -p "Show the full authorization database? (y/N): " ans
  if [[ "$ans" =~ ^[Yy]$ ]] && [ -x "$AUTHCHANGER_BIN" ]; then
    "$AUTHCHANGER_BIN" -print 2>&1
    echo
  fi
}

# ============================================================================
# 5. Validate License
# ============================================================================
# 5.1 validate_license: menu 2. Check the license in the menu bar profile: status, expiration and
#     grace period.
validate_license() {
  echo -e "${purple}=== Validate License ===${nc}"

  local plist="$MENU_PLIST_DEF"
  if [ ! -f "$plist" ]; then
    echo -e "${yellow}No Jamf Connect managed preferences found at ${plist}.${nc}"
    echo -e "${cyan}Note: Jamf Connect runs in trial mode without a license (30 days from release date).${nc}"
    echo
    return
  fi

  local license_encoded
  license_encoded=$(/usr/bin/defaults read "$plist" LicenseFile 2>/dev/null)

  if [ -z "$license_encoded" ]; then
    echo -e "${yellow}No LicenseFile key found in ${plist}.${nc}"
    echo -e "${cyan}Note: Jamf Connect is running in trial mode (30 days from release date).${nc}"
    echo
    return
  fi

  local license_decoded
  license_decoded=$(printf "%s" "$license_encoded" | /usr/bin/base64 --decode 2>/dev/null)
  if [ -z "$license_decoded" ]; then
    echo -e "${red}Failed to decode LicenseFile from ${plist}.${nc}"
    echo
    return
  fi

  # Validate XML structure
  if ! printf "%s" "$license_decoded" | /usr/bin/xmllint --noout - 2>/dev/null; then
    echo -e "${red}Invalid XML format in LicenseFile.${nc}"
    echo
    return
  fi

  # Extract fields from XML
  local issued email expires clients
  issued=$(printf "%s" "$license_decoded" | /usr/bin/xmllint --xpath 'string(//key[.="DateIssued"]/following-sibling::*[1])' - 2>/dev/null | sed 's/ .*$//')
  email=$(printf "%s" "$license_decoded" | /usr/bin/xmllint --xpath 'string(//key[.="Email"]/following-sibling::*[1])' - 2>/dev/null)
  expires=$(printf "%s" "$license_decoded" | /usr/bin/xmllint --xpath 'string(//key[.="ExpirationDate"]/following-sibling::*[1])' - 2>/dev/null | sed 's/ .*$//')
  clients=$(printf "%s" "$license_decoded" | /usr/bin/xmllint --xpath 'string(//key[.="NumberOfClients"]/following-sibling::*[1])' - 2>/dev/null)

  if [ -z "$expires" ]; then
    echo -e "${yellow}Jamf Connect License found, but expiration date could not be determined.${nc}"
    echo
    return
  fi

  local today days_remaining status_text status_color
  today="$(date +%Y-%m-%d)"
  if ! days_remaining="$(days_between "$today" "${expires:0:10}" 2>/dev/null)"; then
    echo -e "${red}Could not read the expiration date: ${expires}${nc}"
    echo
    return
  fi

  # Jamf Connect 2.43+ includes 14-day grace period
  if [ "$days_remaining" -ge 0 ]; then
    status_text="Active"
    status_color="$green"
  elif [ "$days_remaining" -ge -14 ]; then
    status_text="Grace Period"
    status_color="$yellow"
  else
    status_text="Expired"
    status_color="$red"
  fi

  echo "Jamf Connect License found."
  echo -e "Status: ${status_color}${status_text}${nc}"
  echo "Issued On: ${issued}"
  echo "Licensed To: ${email}"
  echo "Expires On: ${expires}"
  echo "Client Limit: ${clients}"
  echo "Days Remaining: ${days_remaining}"
  echo

  if [ "$status_text" = "Grace Period" ]; then
    echo -e "${yellow}License is in 14-day grace period (requires Jamf Connect 2.43+).${nc}"
    echo "Please renew your license soon to avoid service interruption."
    echo "Jamf Account URL: ${JAMF_ACCOUNT_URL}"
    echo
  elif [ "$status_text" = "Expired" ]; then
    echo -e "${red}License has expired beyond the grace period.${nc}"
    echo -e "${yellow}For assistance, log in to Jamf Account with your Jamf ID and click 'Get Help ?' in the top-right corner.${nc}"
    echo "Jamf Account URL: ${JAMF_ACCOUNT_URL}"
    echo
  fi
  
  echo -e "${cyan}=== License Configuration Validation ===${nc}"
  echo
  ISSUES=0
  check_license "$MENU_PLIST_DEF" "Menu Bar"
  check_license "$LOGIN_PLIST_DEF" "Login Window"
  [ "$ISSUES" -eq 0 ] && echo -e "${green}✓ No license configuration issues detected${nc}"
  echo
}


# ============================================================================
# 6. View Configured Profile Keys
# ============================================================================
# 6.1 idp_keys: Identity provider name | keys required in Menu Bar | keys required in Login Window
idp_keys() {  # IDP_NAME menu|login
  local col=2
  [ "$2" = login ] && col=3
  awk -F'|' -v k="$1" -v c="$col" '
    $1 == "*" { def = $c; next }
    $1 == k { hit = $c; ok = 1 }
    END { print (ok ? hit : def) }' <<'TABLE'
Custom|Provider ROPGID DiscoveryURL|OIDCProvider OIDCClientID OIDCRedirectURI OIDCDiscoveryURL OIDCROPGID
EntraID|Provider ROPGID TenantID|OIDCProvider OIDCClientID OIDCRedirectURI OIDCTenant OIDCROPGID
Entra|Provider ROPGID TenantID|OIDCProvider OIDCClientID OIDCRedirectURI OIDCTenant OIDCROPGID
GoogleID|Provider|OIDCProvider OIDCClientID OIDCClientSecret OIDCRedirectURI
Google|Provider|OIDCProvider OIDCClientID OIDCClientSecret OIDCRedirectURI
IBMCI|Provider ROPGID TenantID|OIDCProvider OIDCClientID OIDCTenant OIDCRedirectURI OIDCROPGID
IBM|Provider ROPGID TenantID|OIDCProvider OIDCClientID OIDCTenant OIDCRedirectURI OIDCROPGID
Microsoft|Provider ROPGID TenantID|OIDCProvider OIDCClientID OIDCRedirectURI OIDCTenant OIDCROPGID
Okta OpenID Connect|Provider TenantID ROPGID|OIDCProvider OIDCClientID OIDCTenant OIDCROPGID
Okta-OIDC|Provider TenantID ROPGID|OIDCProvider OIDCClientID OIDCTenant OIDCROPGID
OktaIdentityEngine|Provider TenantID OIDCClientID ROPGID|OIDCTenant OIDCClientID
Okta|Provider OktaAuthServer|OIDCProvider AuthServer
OneLogin|Provider ROPGID TenantID SuccessCodes|OIDCProvider OIDCClientID OIDCTenant ROPGSuccessCodes OIDCRedirectURI OIDCROPGID
PingFederate|Provider ROPGID DiscoveryURL|OIDCProvider OIDCClientID OIDCDiscoveryURL OIDCRedirectURI OIDCROPGID
*|Provider ROPGID TenantID|OIDCProvider OIDCClientID OIDCTenant OIDCROPGID
TABLE
}

# 6.2 key_table: Setting name|description (one row per key). Unknown keys fall back to the generic
#     line.
key_table() {
  cat <<'TABLE'
Provider|Specifies the name of your cloud identity provider
OktaAuthServer|Specifies your organization's Okta domain or custom authorization server
ROPGID|Client ID of Self Service+ app for password verification (ROPG workflow)
TenantID|Specifies the Tenant ID for your organization used for authentication
DiscoveryURL|Specifies your IdP's OpenID Connect discovery endpoint
ClientSecret|Specifies the client secret of your Self Service+ app in your IdP
SuccessCodes|Error codes from IdP to interpret as successful during ROPG password verification
ChangePasswordURL|URL that opens a web page where users may change their password
ResetPasswordURL|URL that opens a web page where users may reset their password if they forget it
Scopes|Custom OIDC scopes that return additional claims in user's ID token
LicenseFile|Contents of Jamf Connect license file encoded in Base64 format
OIDCAdminAttribute|Attribute to use for User Promotion Role setting in Privilege Elevation feature
AutoAuthenticate|Determines if Jamf Connect automatically signs in user with saved keychain credentials
AutoMFA|(Okta only) Automatically push MFA method from user's last sign-in attempt
AutoOpenAppAtLogin|Sets Jamf Connect as a login item for users
RequireSignIn|Keeps sign-in window open before users successfully authenticate
SignInLogo|File path to locally stored image to use as logo at sign-in
UsernameLabel|Custom text for the Username field in sign-in window
PasswordLabel|Custom text for the Password field in sign-in window
WindowTitle|Custom title for the sign-in window
MFARename|(Okta only) Custom names for each MFA option used with Okta authentication
MFAExcluded|(Okta only) List of MFA options that you do not want to display to users
OneTimePasswordMessage|(Okta only) Text displayed when user must enter OTP as MFA method
OfflineMFAReminder|Frequency (hours) to remind users to register device for offline MFA
ExpirationCountdownStartDay|Days remaining before password expiration countdown displays in menu bar
ExpirationManualOverrideDays|(Okta Classic) Days that user's Okta password is valid in your organization
ExpirationNotificationStartDay|Days remaining before user receives notifications about password expiration
NetworkCheck|Check-in frequency (minutes) to confirm network password matches local password
CheckOnNetworkChange|Whether Jamf Connect performs network check when computer's network status changes
SyncPasswordsMessage|Message displayed when local and network passwords are out of sync
PasswordSyncBlockList|Local macOS accounts excluded from password syncing (typically admin accounts)
PasswordChangeWorkflow|Whether users change passwords via Kerberos workflow or IdP web view
PolicyRequirements|Password complexity policy for users changing passwords
MandatoryPolicyRequirement|Mandatory password policy enforced even when other password policies are met
PolicyMessage|Message explaining configured password policy when requirements not met
Realm|Kerberos realm used to get Kerberos tickets (should be in ALL CAPS)
AutoRenewTickets|Determines if Kerberos tickets should be renewed
CacheTicketsOnNetworkChange|Whether Kerberos tickets are cached or destroyed during network status changes
ShortName|Custom short name to use to obtain Kerberos tickets
ShortNameAttribute|ID token attribute to use as short name for Kerberos
AskForShortName|Determines if user is asked to enter their Kerberos short name upon first sign in
AskForShortNameMessage|Message displayed when requesting user's Kerberos short name
Timeout|Delay (seconds) between obtaining network connection and attempting Kerberos ticket
MenubarIcon|File path to custom icon for Self Service+ menu bar icon (Light Mode)
MenubarIconDark|File path to custom icon for Self Service+ menu bar icon (Dark Mode, macOS 10.15 or earlier)
AlternateBranding|Use alternate app icon rather than default Jamf logo and company name
ShowWelcomeWindow|Display Welcome window each time Self Service+ is opened
HelpType|Type of help option used by Self Service+ (Bomgar, URL, or App)
HelpOptions|URL or file path users can access by clicking Get Help
SoftwarePath|File path for Self Service application other than Jamf or Munki
OIDCProvider|Specifies your cloud identity provider
AuthServer|(Okta Only) Your organization's Okta domain URL for authentication API
OIDCClientID|Client ID of Jamf Connect app in your IdP used to authenticate the user
OIDCRedirectURI|Redirect URI used by your Jamf Connect app in your IdP
OIDCClientSecret|Client secret used by Jamf Connect Login and your IdP
HiddenMenuItems|Menu Bar items hidden from users
CustomMenuItems|Custom items added to the Menu Bar
OIDCTenant|Tenant ID for your organization used for authentication
OIDCDiscoveryURL|IdP's OpenID metadata document that stores OpenID configuration information
OIDCUsePassthroughAuth|Securely send user's network password to Jamf Connect for local authentication
OIDCROPGID|Client ID for authenticating user's password via ROPG workflow
ROPGSuccessCodes|Error codes from IdP to interpret as successful during ROPG password verification
OIDCAccessClientID|OIDC application for users allowed to create an account or log in to computers
OIDCAdminClientID|OIDC application for users created as local administrators during account creation
OIDCSecondaryLoginClientID|OIDC application for users allowed to create additional users after first account
OIDCNewPassword|Prompts users to create new password for local account vs re-entering network password
CreateJamfConnectPassword|Automatically create keychain item for Jamf Connect during account creation
ROPGProvider|Specifies where Jamf Connect should attempt to sync passwords (Hybrid ID)
ROPGTenant|Tenant ID in your organization for password verification (Hybrid ID)
ROPGDiscoveryURL|OpenID Connect discovery endpoint for password syncing (Hybrid ID)
ROPGRedirectURI|Redirect URI used by application in AD FS or Microsoft Entra ID (Hybrid ID)
ROPGClientSecret|Client secret of Jamf Connect application (Hybrid ID)
ROPGScopes|Custom scopes that return additional claims in user's ID token (Hybrid ID)
DenyLocal|Determines if users can bypass network authentication and use local credentials
DenyLocalExcluded|Users who can still locally authenticate if DenyLocal is enabled
LocalFallback|Force authentication to IdP first, fall back to local if network unavailable
OIDCDefaultLocal|Use local authentication by default rather than network authentication
Migrate|Allow existing local accounts to be connected to network account
MigrateUsersHide|Local accounts excluded from migration process
CreateNewUserHide|Hide 'Create New User' option from users during account migration
DemobilizeUsers|Determines if existing Active Directory mobile accounts are demobilized
BackgroundImage|Path to locally stored image for login window background
LoginLogo|Path to locally stored image to use as logo during password validation
LoginWindowMessage|Custom message to display in lower-center of login window
LoginWindowSize|Resolution of webview in login window (Wide, Compact, or Max)
AllowNetworkSelection|Users can configure network connection preferences from login window
HelpURL|URL directing users to resource for onboarding or enrollment help
LocalHelpFile|Path to local file users can access via Help icon (if internet unavailable)
OIDCHideShutdown|Hide Shut down button from users at login window
OIDCHideRestart|Hide Restart button from users at login window
CreateAdminUser|Create all users as local administrators
OIDCAdmin|User roles/groups that become local administrators during account creation
OIDCIgnoreAdmin|Jamf Connect ignores roles in IdP, maintains current account status
OIDCSecondaryAccess|User roles/groups allowed to create additional users after first account
ExistingUsersHide|Local accounts to ignore when determining secondary access blocking
EnableFDE|Enable FileVault for first user that logs in to computer
EnableFDERecoveryKey|Store personal recovery key (PRK) in /var/db/NoMADFDE
EnableFDERecoveryKeyPath|Custom file path for PRK rather than default location
LAPSUser|Existing local admin account for Jamf Connect to change password to PRK
OIDCAuthServer|(Okta Only) Custom authorization server in Okta tenant for custom scopes/claims
OIDCIgnoreCookies|Ignore any cookies stored by login window application
OIDCScopes|Custom scopes that return additional claims in user's ID token
OIDCFullName|Single different claim for full name (overrides default attributes)
OIDCShortName|Claim from user's ID token to use as local macOS account name (short name)
OIDCROPGShortName|Claim from ID token to use as username during ROPG authentication flow
OIDCIDTokenPath|File path to store user's formatted ID token
OIDCIDTokenPathRaw|File path to store user's raw ID token
UseUserInfo|(PingFederate only) Allow Jamf Connect to request additional claims from user token
DisableUpdateWatcher|Login window remains installed during macOS updates (vs uninstall/reinstall)
TABLE
}

# 6.3 key_description: print the description of a Jamf Connect setting. Args: key name.
key_description() {  # KEY
  key_table | awk -F'|' -v k="$1" '
    $1 == k { sub(/^[^|]*\|/, ""); print; found = 1; exit }
    END { if (!found) print "Configuration setting for Jamf Connect" }'
}

# 6.4 show_all_descriptions: print the description of every known Jamf Connect setting.
show_all_descriptions() {
  echo -e "${purple}=== Known Jamf Connect settings ===${nc}"
  key_table | awk -F'|' '{ printf "  %-30s %s\n", $1, $2 }'
  echo
}

# Works on installed managed-preference plists and on uploaded plist files.
ISSUES=0
# 6.5 ok: print a passing check line. Args: message.
ok()   { echo -e "  ${green}✓${nc} $*"; }
# 6.6 warn: print a warning line and count it as an issue. Args: message.
warn() { echo -e "  ${yellow}⚠${nc}  $*"; ISSUES=$((ISSUES + 1)); }
# 6.7 fail: print a failed check line and count it as an issue. Args: message.
fail() { echo -e "  ${red}✗${nc} $*"; ISSUES=$((ISSUES + 1)); }

# 6.8 plist_has: return 0 if a key exists in a plist. Args: plist path, key path.
plist_has() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" >/dev/null 2>&1; }
# 6.9 plist_get: print the value of a key in a plist. Args: plist path, key path.
plist_get() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null; }
# 6.10 plist_is_true: PlistBuddy prints "true" for booleans; defaults prints "1"
plist_is_true() { case "$(plist_get "$1" "$2")" in true|1|YES) return 0 ;; *) return 1 ;; esac; }

# 6.11 display_value: Printable value for a key path. Secrets are only tested for presence, never
#     read,
# so they never reach a variable (and so never reach `set -x` output).
# Multi-line PlistBuddy output is an array or dict, which is summarised.
display_value() {  # FILE KEYPATH
  local key="${2##*:}" v
  if [[ "$key" == *Secret* ]]; then
    plist_has "$1" "$2" && echo "[SET]"
    return 0
  fi
  v="$(plist_get "$1" "$2")"
  case "$v" in
    "") ;;
    *$'\n'*) echo "(complex value)" ;;
    *) echo "$v" ;;
  esac
}

# 6.12 show_keys: print each configured key with its description. Args: file, key paths...
show_keys() {  # FILE KEYPATH...  prints each configured key with its description
  local file="$1" path v
  shift
  for path in "$@"; do
    v="$(display_value "$file" "$path")"
    if [ -n "$v" ]; then
      echo -e "  ${green}${path##*:}:${nc} ${v}"
      echo -e "    ${cyan}→${nc} $(key_description "${path##*:}")"
      echo
    fi
  done
}

# 6.13 top_level_keys: Top-level keys of a plist (Login Window settings are flat)
top_level_keys() { defaults read "$1" 2>/dev/null | awk '/^    [A-Za-z]/ { print $1 }'; }

MENU_KEY_PATHS=(
  IdPSettings:Provider IdPSettings:OktaAuthServer IdPSettings:ROPGID IdPSettings:TenantID
  IdPSettings:DiscoveryURL IdPSettings:OIDCClientID IdPSettings:ClientSecret IdPSettings:SuccessCodes
  SignIn:AutoAuthenticate SignIn:RequireSignIn SignIn:AutoMFA
  PasswordPolicies:NetworkCheck PasswordPolicies:ExpirationCountdownStartDay PasswordPolicies:PasswordChangeWorkflow
  Kerberos:Realm Kerberos:AutoRenewTickets
  Appearance:ShowWelcomeWindow Appearance:MenubarIcon HiddenMenuItems CustomMenuItems
)

# 6.14 okta_engine: print the display name of an Okta provider type. Args: provider name.
okta_engine() {  # IDP_NAME
  case "$1" in
    OktaIdentityEngine) echo "Identity Engine" ;;
    Okta-OIDC|"Okta OpenID Connect"|OktaOIDC) echo "OpenID Connect (OIDC)" ;;
    Okta) echo "Classic Engine" ;;
  esac
}

# 6.15 okta_requirements: print the setup requirements for an Okta provider. Args: provider name.
okta_requirements() {  # IDP_NAME
  case "$1" in
    OktaIdentityEngine)
      echo "  Requires: Interaction Code grant enabled, okta.users.read scope granted, Authentication policy allows Password" ;;
    Okta-OIDC|"Okta OpenID Connect"|OktaOIDC)
      echo "  Requires: Resource Owner Password grant for ROPG, Implicit (hybrid) grant for the login window, okta.users.read scope granted" ;;
  esac
}

# 6.16 check_license: PI110629: LicenseFile must be stored as <data>, not <string>
check_license() {  # FILE LABEL
  local file="$1" label="$2"
  [ -f "$file" ] && plist_has "$file" LicenseFile || return 0
  if [ "$(defaults read-type "$file" LicenseFile 2>/dev/null)" = "Type is string" ]; then
    fail "PI110629 ($label): LicenseFile is stored as <string>, must be <data>"
    echo "      Impact: license may not be detected (trial mode or blocked usage)"
    echo "      Fix: change <string> to <data> in the profile XML"
  else
    ok "$label LicenseFile is stored as <data>"
  fi
}

# 6.17 check_quoted_paths: report values wrapped in quotes, which stop branding from loading. Args:
#     file, label, key paths...
check_quoted_paths() {  # FILE LABEL KEY...
  local file="$1" label="$2" key v
  shift 2
  for key in "$@"; do
    v="$(plist_get "$file" "$key")"
    if [[ "$v" =~ ^\".*\"$ ]]; then
      fail "$label: $key is wrapped in quotes ($v). Branding will not load; remove the quotes."
    fi
  done
}

# 6.18 check_min_keys: report whether each required key is set. Args: file, key prefix,
#     space-separated key names.
check_min_keys() {  # FILE PREFIX "KEY ..."   PREFIX is IdPSettings: for Menu Bar, empty for Login Window
  local file="$1" prefix="$2" key
  for key in $3; do
    if [ -n "$(display_value "$file" "${prefix}${key}")" ]; then
      ok "$key is set"
    else
      fail "$key is not set (required for this identity provider)"
    fi
  done
}

# 6.19 validate_menu_profile: check the required keys for a Menu Bar profile. Args: file.
validate_menu_profile() {  # FILE
  local file="$1" idp
  idp="$(plist_get "$file" IdPSettings:Provider)"
  check_min_keys "$file" "IdPSettings:" "$(idp_keys "$idp" menu)"
  [[ "$idp" =~ [Oo]kta ]] && echo "  Okta engine: $(okta_engine "$idp")"
  check_license "$file" "Menu Bar"
  check_quoted_paths "$file" "Menu Bar" BackgroundImage BackgroundImagePath LoginLogo LoginLogoPath Icon IconPath
}

# 6.20 validate_login_profile: check the required keys for a Login Window profile. Args: file.
validate_login_profile() {  # FILE
  local file="$1" idp redirect scopes
  idp="$(plist_get "$file" OIDCProvider)"
  check_min_keys "$file" "" "$(idp_keys "$idp" login)"
  check_license "$file" "Login Window"
  check_quoted_paths "$file" "Login Window" BackgroundImage BackgroundImagePath LoginLogo LoginLogoPath

  if plist_is_true "$file" OIDCUsePassthroughAuth; then
    if [ -n "$(plist_get "$file" HelpURL)" ]; then
      fail "PI136610: HelpURL and OIDCUsePassthroughAuth together. The help web view can stack on the sign-in view. Consider removing HelpURL."
    fi
    warn "PI134088: OIDCUsePassthroughAuth is on. A wrong password on the first try makes ROPG verification fail."
  fi

  if [[ "$idp" =~ [Oo]kta ]]; then
    echo "  Okta engine: $(okta_engine "$idp")"
    okta_requirements "$idp"
    redirect="$(plist_get "$file" OIDCRedirectURI)"
    if [ -n "$redirect" ] && [ "$redirect" != "https://127.0.0.1/jamfconnect" ]; then
      warn "OIDCRedirectURI is $redirect (expected https://127.0.0.1/jamfconnect)"
    fi
    scopes="$(plist_get "$file" OIDCScopes)"
    if { plist_has "$file" OIDCAdmin || plist_has "$file" OIDCSecondaryAccess; } && [[ "$scopes" != *groups* ]]; then
      fail "Group-based access is configured but OIDCScopes has no 'groups' (needed: openid profile email groups)"
    fi
  fi
}

# 6.21 inspect_profile: Shows one profile's settings, then checks it. KIND is menu or login.
inspect_profile() {  # FILE KIND
  local file="$1" kind="$2" keys
  ISSUES=0
  if [ "$kind" = menu ]; then
    echo -e "${purple}Menu Bar configuration${nc} ($file)"
    echo
    show_keys "$file" "${MENU_KEY_PATHS[@]}"
    echo -e "${cyan}Checks:${nc}"
    validate_menu_profile "$file"
  else
    echo -e "${purple}Login Window configuration${nc} ($file)"
    echo
    keys="$(top_level_keys "$file")"
    show_keys "$file" "$keys"
    echo -e "${cyan}Checks:${nc}"
    validate_login_profile "$file"
  fi
  echo
  if [ "$ISSUES" -eq 0 ]; then
    echo -e "${green}✓ No issues found${nc}"
  else
    echo -e "${yellow}$ISSUES issue(s) found. Fix these before deploying.${nc}"
  fi
  echo
}

# 6.22 inspect_installed: inspect an installed profile, or say it is missing. Args: file, kind (menu
#     or login).
inspect_installed() {  # FILE KIND
  if [ -f "$1" ]; then
    inspect_profile "$1" "$2"
  else
    echo -e "${yellow}No $2 configuration found at $1${nc}"
    echo
  fi
}

# 6.23 inspect_uploaded: Validates a plist the user picked or pasted. Signed and .mobileconfig files
#     can't be checked.
inspect_uploaded() {  # FILE
  local file="$1" found=0
  if ! plutil -lint "$file" >/dev/null 2>&1; then
    if security cms -D -i "$file" >/dev/null 2>&1; then
      echo -e "${yellow}Signed profile detected.${nc} Upload the unsigned settings plist; signed content can't be checked."
    else
      echo -e "${red}Not a readable plist/XML file.${nc}"
    fi
    echo
    return 1
  fi
  if plist_has "$file" PayloadContent; then
    echo -e "${yellow}This is a .mobileconfig wrapper.${nc} Upload the settings plist for the com.jamf.connect domain instead."
    echo
    return 1
  fi
  if plist_has "$file" IdPSettings; then inspect_profile "$file" menu; found=1; fi
  if plist_has "$file" OIDCProvider || plist_has "$file" OIDCRedirectURI || plist_has "$file" AuthServer; then
    inspect_profile "$file" login; found=1
  fi
  if [ "$found" -eq 0 ]; then
    echo -e "${yellow}No Jamf Connect settings found in this file.${nc}"
    echo
  fi
}

# 6.24 upload_profile: get a profile from the user, by file picker or pasted XML, and save it in the
#     temp folder.
upload_profile() {
  local how line picked src="$TMP_DIR/upload.plist"
  echo "  1. Select file (opens file picker)"
  echo "  2. Paste XML/plist content (type END on its own line)"
  echo "  3. Return"
  echo
  read -r -p "Select option (1-3): " how
  echo
  case "$how" in
    1)
      picked="$(osascript -e '
        try
          set selectedFile to choose file with prompt "Select Jamf Connect settings (.plist or .xml)" of type {"plist", "xml", "public.xml", "public.data"}
          return POSIX path of selectedFile
        on error
          return ""
        end try
      ' 2>/dev/null)"
      [ -n "$picked" ] || { echo -e "${yellow}No file selected.${nc}"; echo; return; }
      cp "$picked" "$src" || return
      ;;
    2)
      : > "$src"
      { set +x; } 2>/dev/null  # keep pasted secrets out of --debug output
      while IFS= read -r line && [ "$line" != END ]; do printf '%s\n' "$line" >> "$src"; done
      [ "$DEBUG_MODE" -eq 1 ] && set -x
      [ -s "$src" ] || { echo -e "${red}No content received.${nc}"; echo; return; }
      ;;
    *) return ;;
  esac
  inspect_uploaded "$src"
}

# 6.25 inspect_profiles: menu 3. Choose an installed or uploaded profile to inspect.
inspect_profiles() {
  echo -e "${purple}=== Inspect Jamf Connect Profiles ===${nc}"
  echo "  1. Menu Bar (installed)"
  echo "  2. Login Window (installed)"
  echo "  3. Both (installed)"
  echo "  4. authchanger configuration"
  echo "  5. Check a profile file before deploying (select or paste)"
  echo "  6. Describe every known setting"
  echo "  7. Return to main menu"
  echo
  read -r -p "Select an option (1-7): " opt
  echo
  case "$opt" in
    1) inspect_installed "$MENU_PLIST_DEF" menu ;;
    2) inspect_installed "$LOGIN_PLIST_DEF" login ;;
    3) inspect_installed "$MENU_PLIST_DEF" menu; inspect_installed "$LOGIN_PLIST_DEF" login ;;
    4)
      if [ -f "$AUTHCHANGER_PLIST_DEF" ]; then
        echo "authchanger configuration:"
        /usr/bin/defaults read "$AUTHCHANGER_PLIST_DEF" 2>/dev/null || echo "Unable to read $AUTHCHANGER_PLIST_DEF"
      else
        echo -e "${yellow}No authchanger configuration at ${AUTHCHANGER_PLIST_DEF}.${nc}"
      fi
      echo
      ;;
    5) upload_profile ;;
    6) show_all_descriptions ;;
    7) return ;;
    *) echo -e "${red}Invalid option.${nc}"; echo ;;
  esac
}

# ============================================================================
# 7. Modify Login Window Settings
# ============================================================================
# 7.1 modify_login_window: menu 11. Turn the Jamf Connect login window on or off with authchanger.
modify_login_window() {
  echo -e "${purple}=== Modify Login Window Settings ===${nc}"

  if [ ! -x "$AUTHCHANGER_BIN" ]; then
    echo -e "${red}authchanger not found at ${AUTHCHANGER_BIN}.${nc}"
    echo
    return
  fi

  echo "   1. Enable Jamf Connect Login Window"
  echo "   2. Disable Jamf Connect Login Window (restore default macOS loginwindow)"
  echo "   3. Return to main menu"
  read -r -p "Select an option: " choice

  case "$choice" in
    1)
      if "$AUTHCHANGER_BIN" -reset -jamfconnect; then
        echo -e "${green}Jamf Connect Login Window has been enabled.${nc}"
      else
        echo -e "${red}Failed to enable Jamf Connect Login Window.${nc}"
      fi
      echo
      ;;
    2)
      if "$AUTHCHANGER_BIN" -reset; then
        echo -e "${green}Default macOS loginwindow has been restored.${nc}"
      else
        echo -e "${red}Failed to restore default macOS loginwindow.${nc}"
      fi
      echo
      ;;
    3)
      return
      ;;
    *)
      echo -e "${red}Invalid option.${nc}"
      echo
      ;;
  esac
}


# ============================================================================
# 8. Collect Historical Debug Logs
# ============================================================================
# 8.1 find_jamfconnect_command: print the path of the jamfconnect command-line tool, or nothing if
#     it is not found.
find_jamfconnect_command() {
  if [ -x "/usr/local/bin/jamfconnect" ]; then
    echo "/usr/local/bin/jamfconnect"
  elif [ -x "${JAMF_CONNECT_APP}/Contents/MacOS/jamfconnect_tool" ]; then
    echo "${JAMF_CONNECT_APP}/Contents/MacOS/jamfconnect_tool"
  else
    echo
  fi
}

# 8.2 jc_log: Historical unified log for one predicate: jc_log FILE PREDICATE SPAN (e.g. 1d, 1h)
jc_log() { log show --style compact --debug --last "$3" --predicate "$2" > "$1" 2>&1; }

PRED_MENU='subsystem == "com.jamf.connect"'
PRED_LOGIN='subsystem == "com.jamf.connect.login"'
PRED_PRIV='((subsystem == "com.jamf.connect.daemon") OR (subsystem == "com.jamf.connect")) && (category == "PrivilegeElevation")'
PRED_HEIMDAL='subsystem == "com.apple.Heimdal"'

# 8.3 copy_if_present: Copies a file into the log folder if it exists
copy_if_present() { [ -f "$1" ] && [ ! -L "$1" ] && cp "$1" "$2/" && echo "  ✓ Copied $(basename "$1")"; }

# 8.4 collect_official_logs: Official Jamf Connect collection (last 30 minutes)
collect_official_logs() {
  local cmd
  cmd="$(find_jamfconnect_command)"
  if [ -z "$cmd" ]; then
    echo -e "${red}jamfconnect command not found in /usr/local/bin or inside Jamf Connect.app.${nc}"
    echo
    return
  fi
  echo "Collecting logs with the official command (last 30 minutes)..."
  if "$cmd" logs; then
    echo -e "${green}Logs collected.${nc} Default location: /Library/Application Support/JamfConnect/Logs"
    echo "Tip: 'jamfconnect help logs' lists more options."
  else
    echo -e "${red}Failed to collect logs with jamfconnect.${nc}"
  fi
  echo
}

# 8.5 collect_full_snapshot: Full snapshot: unified logs, files, Kerberos and profile state
collect_full_snapshot() {
  local log_dir consoleUser homePath statePlist promo_count prefs
  log_dir="$(prompt_log_dir)" || return
  echo "Capturing all Jamf Connect logs and related state..."
  jc_log "$log_dir/JamfConnect_MenuBar.log" "$PRED_MENU" 1d
  jc_log "$log_dir/JamfConnect_LoginWindow.log" "$PRED_LOGIN" 1d
  jc_log "$log_dir/PrivilegeElevation_Combined.log" "$PRED_PRIV" 1h
  jc_log "$log_dir/Heimdal_Kerberos.log" "$PRED_HEIMDAL" 1h
  copy_if_present /private/tmp/jamf_login.log "$log_dir"
  copy_if_present "$PRIVILEGE_LOG" "$log_dir"

  as_console_user klist > "$log_dir/klist_current.txt" 2>&1 || echo "No Kerberos tickets" > "$log_dir/klist_current.txt"

  consoleUser="$(console_user)"
  if [ -z "$consoleUser" ]; then
    echo -e "  ${yellow}⚠ No console user detected. Skipping user-specific files.${nc}"
  else
    homePath="$(user_home_of "$consoleUser")"
    if [ -z "$homePath" ]; then
      echo -e "  ${yellow}⚠ Unable to determine the home directory of ${consoleUser}${nc}"
    else
      prefs="$homePath/Library/Preferences/com.jamf.connect.plist"
      statePlist="$homePath/Library/Preferences/com.jamf.connect.state.plist"
      copy_if_present "$statePlist" "$log_dir"
      promo_count="$(defaults read "$prefs" UserPromotionCount 2>/dev/null)"
      [ -n "$promo_count" ] && echo "User ${consoleUser} Promotion Count: ${promo_count}" > "$log_dir/UserPromotionCount.txt"
      defaults read "$prefs" OfflineMFA > "$log_dir/OfflineMFA.txt" 2>&1 || rm -f "$log_dir/OfflineMFA.txt"
      {
        echo "=== Kerberos Configuration ==="
        defaults read "$MENU_PLIST_DEF" Kerberos 2>&1
        echo
        echo "=== User Shortnames ==="
        defaults read "$statePlist" UserShortName 2>&1
        defaults read "$statePlist" CustomShortName 2>&1
      } > "$log_dir/Kerberos_Info.txt"
    fi
  fi

  [ -x "$AUTHCHANGER_BIN" ] && "$AUTHCHANGER_BIN" -print > "$log_dir/authchanger_print.txt" 2>&1
  profiles -C -o stdout > "$log_dir/profiles_stdout.txt" 2>&1
  echo -e "${green}Snapshot saved to: ${log_dir}${nc}"
  echo
}

# 8.6 stream_logs: show live logs for one Jamf Connect component until Ctrl-C. Part of menu 4.
stream_logs() {
  echo -e "${cyan}=== Live Log Streaming (Ctrl-C to stop) ===${nc}"
  echo "  1. Menu Bar   2. Login Window   3. All Jamf Connect   4. Kerberos (Heimdal)   5. Privilege Elevation"
  read -r -p "Select an option (1-5): " which
  echo
  case "$which" in
    1) log stream --style compact --predicate "$PRED_MENU" --debug ;;
    2) log stream --style compact --predicate "$PRED_LOGIN" --debug ;;
    3) log stream --style compact --predicate 'subsystem CONTAINS "com.jamf.connect"' --debug ;;
    4) log stream --style compact --predicate "$PRED_HEIMDAL" --debug ;;
    5) log stream --style compact --predicate "$PRED_PRIV" --debug ;;
    *) echo -e "${red}Invalid option.${nc}" ;;
  esac
  echo
}

# 8.7 collect_logs: menu 4. Collect logs in the chosen form and save them to a folder.
collect_logs() {
  local log_dir opt
  echo -e "${purple}=== Collect Logs ===${nc}"
  cat <<'MENU'
  1. Official Jamf Connect collection (last 30 min, recommended)
  2. Menu Bar logs (last 24h)
  3. Login Window logs (last 24h)
  4. Full snapshot (all components + state)
  5. Stream live logs
  6. Return to main menu
MENU
  echo
  read -r -p "Select an option (1-6): " opt
  echo
  case "$opt" in
    1) collect_official_logs ;;
    2) log_dir="$(prompt_log_dir)" || return; jc_log "$log_dir/JamfConnect_MenuBar.log" "$PRED_MENU" 1d; echo -e "${green}Logs saved to: ${log_dir}${nc}"; echo ;;
    3) log_dir="$(prompt_log_dir)" || return; jc_log "$log_dir/JamfConnect_LoginWindow.log" "$PRED_LOGIN" 1d; echo -e "${green}Logs saved to: ${log_dir}${nc}"; echo ;;
    4) collect_full_snapshot ;;
    5) stream_logs ;;
    6) return ;;
    *) echo -e "${red}Invalid option.${nc}"; echo ;;
  esac
}

# ============================================================================
# 9. Documentation and Resources
# ============================================================================
# Documentation links: "=== Section ===" headers and "Label|URL" rows
DOC_LINKS=(
  "=== Jamf Connect documentation ==="
  "Known issues|https://learn.jamf.com/en-US/bundle/jamf-connect-release-notes/page/Known_Issues.html"
  "Minimum authentication settings per IdP|https://learn.jamf.com/en-US/bundle/jamf-connect-documentation-current/page/Authentication_Settings.html"
  "Login Window settings|https://learn.jamf.com/en-US/bundle/jamf-connect-documentation-current/page/Login_Window_Preferences.html"
  "Menu Bar settings|https://learn.jamf.com/en-US/bundle/jamf-connect-documentation-current/page/Menu_Bar_App_Preferences.html"
  "=== Support ==="
  "Jamf Nation community|https://community.jamf.com/"
  "Jamf feature request portal|https://ideas.jamf.com"
  "Jamf Support portal|https://account.jamf.com"
  "=== Other ==="
  "Microsoft Entra error codes (AADSTS)|https://learn.microsoft.com/en-us/entra/identity-platform/reference-error-codes"
  "Jamf Connect GitHub repository|https://github.com/jamf/jamfconnect"
)

# 9.1 open_docs: menu 14. Open a documentation link from the list.
open_docs() {
  local entry n=0 choice found=0
  echo -e "${purple}=== Documentation & Resources ===${nc}"
  for entry in "${DOC_LINKS[@]}"; do
    case "$entry" in
      "=== "*) echo; echo -e "${cyan}${entry}${nc}" ;;
      *) n=$((n + 1)); printf "  %2d. %s\n" "$n" "${entry%%|*}" ;;
    esac
  done
  echo
  echo "   0. Open all    b. Back"
  echo
  read -r -p "Enter your choice: " choice
  echo
  case "$choice" in
    [Bb]) return ;;
    0)
      for entry in "${DOC_LINKS[@]}"; do
        case "$entry" in "=== "*) continue ;; esac
        open_for_console "${entry#*|}"; sleep 1
      done
      echo -e "${green}All documentation links opened.${nc}" ;;
    *)
      n=0
      for entry in "${DOC_LINKS[@]}"; do
        case "$entry" in "=== "*) continue ;; esac
        n=$((n + 1))
        if [ "$choice" = "$n" ]; then open_for_console "${entry#*|}"; found=1; break; fi
      done
      [ "$found" -eq 1 ] || echo -e "${red}Invalid option.${nc}" ;;
  esac
  echo
  read -r -p "Press Enter to continue..."
  echo
}

# ============================================================================
# 10. Check Local Network Permission
# ============================================================================
# 10.1 tcc_status: TCC status of the Local Network permission in one database. Prints Allowed,
#     Denied,
# Not Configured, Unknown, or Unable to Check (the database can't be read, usually no Full Disk Access)
tcc_status() {  # DB BUNDLE_ID
  local db="$1" bundle="$2" schema row
  [ -f "$db" ] || { echo "Not Configured"; return; }
  schema="$(sqlite3 "$db" "PRAGMA table_info(access);" 2>&1)"
  if [ -z "$schema" ] || [[ "$schema" == *rror* ]]; then echo "Unable to Check"; return; fi
  if echo "$schema" | awk -F'|' '$2 == "auth_value" { found = 1 } END { exit !found }'; then
    row="$(sqlite3 "$db" "SELECT auth_value FROM access WHERE client='$bundle' AND service='kTCCServiceLocalNetwork' ORDER BY client_type ASC, last_modified DESC LIMIT 1;" 2>/dev/null)"
    case "$row" in 2) echo "Allowed" ;; 0) echo "Denied" ;; "") echo "Not Configured" ;; *) echo "Unknown" ;; esac
  else
    row="$(sqlite3 "$db" "SELECT allowed FROM access WHERE client='$bundle' AND service='kTCCServiceLocalNetwork' ORDER BY last_modified DESC LIMIT 1;" 2>/dev/null)"
    case "$row" in 1) echo "Allowed" ;; 0) echo "Denied" ;; "") echo "Not Configured" ;; *) echo "Unknown" ;; esac
  fi
}

# 10.2 check_local_network: check the Local Network permission for Jamf Connect apps (macOS 14 and
#     later).
# Part of menu 5.
check_local_network() {
  local bundle cuser user_home user_s sys_s overall
  echo -e "${purple}=== Local Network Permission Check ===${nc}"
  echo "Since macOS 14, apps need permission to reach local network resources such as domain"
  echo "controllers and file servers. Without it, Kerberos and network shares can fail."
  echo

  bundle=""
  [ -f "$SSP_MB_PLIST" ] && bundle="$(defaults read "$SSP_MB_PLIST" CFBundleIdentifier 2>/dev/null)"
  [ -z "$bundle" ] && [ -d "$JAMF_CONNECT_APP" ] && bundle="$(defaults read "${JAMF_CONNECT_APP}/Contents/Info" CFBundleIdentifier 2>/dev/null)"
  bundle="${bundle:-com.jamf.connect}"
  [[ "$bundle" =~ ^[A-Za-z0-9.-]+$ ]] || bundle="com.jamf.connect"  # interpolated into SQL below

  cuser="$(console_user)"
  user_home=""
  [ -n "$cuser" ] && user_home="$(user_home_of "$cuser")"
  user_s="Not Configured"
  [ -n "$user_home" ] && user_s="$(tcc_status "$user_home/Library/Application Support/com.apple.TCC/TCC.db" "$bundle")"
  sys_s="$(tcc_status "/Library/Application Support/com.apple.TCC/TCC.db" "$bundle")"
  [ "$sys_s" = "Unable to Check" ] && sys_s="Not Configured"  # the system database is optional to read

  if [ "$user_s" = "Unable to Check" ]; then overall="Unable to Check"
  elif [ "$user_s" = "Allowed" ] || [ "$sys_s" = "Allowed" ]; then overall="Allowed"
  elif [ "$user_s" = "Denied" ] || [ "$sys_s" = "Denied" ]; then overall="Denied"
  elif [ "$user_s" = "Not Configured" ] && [ "$sys_s" = "Not Configured" ]; then overall="Not Configured"
  else overall="Unknown"
  fi

  echo -e "${cyan}App:${nc} Jamf Connect ($bundle)"
  [ -n "$cuser" ] && echo -e "${cyan}Current user:${nc} $cuser"
  echo -e "${cyan}Status:${nc} $overall   (user database: $user_s, system database: $sys_s)"
  echo

  case "$overall" in
    Allowed) echo -e "${green}✓ Local network access is enabled.${nc}" ;;
    Denied)
      echo -e "${red}✗ Local network access is DENIED.${nc}"
      echo "  Impact: domain controllers, network shares and Kerberos may fail."
      echo "  Fix: System Settings > Privacy & Security > Local Network > turn on Jamf Connect" ;;
    "Not Configured")
      echo -e "${yellow}⚠ Not configured yet.${nc}"
      echo "  macOS prompts the user the first time Jamf Connect reaches the local network."
      echo "  Recommendation: pre-approve it with a configuration profile, or enable it manually." ;;
    "Unable to Check")
      echo -e "${red}✗ Could not read the permission database.${nc}"
      echo "  Fix: grant Full Disk Access to Terminal (or the app running this script), then run this check again." ;;
    *) echo -e "${yellow}⚠ Unrecognised permission state. Check System Settings manually.${nc}" ;;
  esac
  echo

  if [ "$overall" = "Allowed" ] || [ "$overall" = "Denied" ] || [ "$overall" = "Not Configured" ]; then
    if confirm "Open System Settings > Local Network now? (y/n): "; then
      open_for_console "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
      echo "Turn on Jamf Connect under Local Network, then press Enter."
      read -r
    fi
  fi
  echo
}

# ============================================================================
# 11. Kerberos Troubleshooting
# ============================================================================
# 11.1 kerberos_troubleshooting: run Kerberos diagnostics for Jamf Connect. Part of menu 5.
kerberos_troubleshooting() {
  echo -e "${purple}=== Kerberos Troubleshooting ===${nc}"
  echo "Advanced Kerberos diagnostics for Jamf Connect"
  echo
  echo -e "${cyan}Kerberos is required for:${nc}"
  echo "  • Password expiration (except pure Okta with ExpirationManualOverrideDays)"
  echo "  • Network file shares"
  echo "  • User certificates"
  echo
  
  # Check if Kerberos is configured
  local realm
  realm="$(plist_get "$MENU_PLIST_DEF" Kerberos:Realm)"
  
  if [ -z "$realm" ]; then
    echo -e "${yellow}No Kerberos realm configured in Jamf Connect.${nc}"
    echo "Kerberos configuration not found in: $MENU_PLIST_DEF"
    echo
    return
  fi
  
  echo "Detected Kerberos Realm: ${realm}"
  echo
  
  # Step 1: Check domain reachability
  echo -e "${cyan}Step 1: Checking domain reachability...${nc}"
  
  # Check if realm is a subdomain (has more than 2 dot-separated components)
  local is_subdomain=false
  if [[ "$realm" =~ ^[^.]+\.[^.]+\..+$ ]]; then
    is_subdomain=true
    echo -e "${cyan}ℹ️  Subdomain detected: $realm${nc}"
    echo
  fi
  
  local ldap_servers
  ldap_servers=$(dig +short -t SRV "_ldap._tcp.${realm}" 2>/dev/null)
  
  if [ -z "$ldap_servers" ]; then
    echo -e "${red}✗ Cannot reach domain ${realm}${nc}"
    
    # PI138376: Enhanced subdomain detection
    if [ "$is_subdomain" = true ]; then
      echo
      echo -e "${red}⚠️  PI138376 DETECTED:${nc}"
      echo "Subdomain Kerberos configuration with DNS resolution failure"
      echo
      
      # Test parent domain
      local parent_domain
      parent_domain=$(echo "$realm" | awk -F. '{print $(NF-1)"."$NF}')
      echo "Testing parent domain SRV record..."
      local parent_srv
      parent_srv=$(dig +short -t SRV "_ldap._tcp.${parent_domain}" 2>/dev/null)
      
      if [ -n "$parent_srv" ]; then
        echo -e "${yellow}✗ Subdomain SRV: Not found${nc}"
        echo -e "${green}✓ Parent domain SRV: Found${nc}"
        echo "  Parent: $parent_domain"
        echo
        echo "Problem: Jamf Connect may be querying parent domain instead of subdomain"
        echo "Impact: Kerberos ticket acquisition fails with 'OffDomain' error"
        echo "Evidence:"
        echo "  • Manual 'kinit' works (uses correct subdomain)"
        echo "  • Jamf Connect fails (may query wrong domain)"
        echo
        echo "Known Issue: PI138376 (Jamf Product Issue)"
        echo "Status: Under investigation"
        echo
        echo "Workarounds:"
        echo "  1. Manually run 'kinit' before using Jamf Connect features"
        echo "  2. Use parent domain in Kerberos configuration if supported"
        echo "  3. Contact Jamf Support referencing PI138376"
        echo
      else
        echo -e "${red}✗ Subdomain SRV: Not found${nc}"
        echo -e "${red}✗ Parent domain SRV: Not found${nc}"
        echo "  Parent: $parent_domain"
        echo
        echo "This may indicate DNS misconfiguration rather than PI138376"
        echo
      fi
    fi
    
    echo "  Possible causes:"
    echo "    - Not on VPN"
    echo "    - DNS misconfigured"
    echo "    - Network connectivity issues"
    echo "    - Local Network permission not granted (macOS 14+)"
    
    if [ "$is_subdomain" = true ]; then
      echo "    - Subdomain SRV records not configured (PI138376)"
    fi
    
    echo
    echo -e "${yellow}Note:${nc} Kerberos error \"OffDomain\" can result from:"
    echo "  • Jamf Connect not having Local Network permission (System Settings)"
    echo "    Check: System Settings → Privacy & Security → Local Network"
    
    if [ "$is_subdomain" = true ]; then
      echo "  • Subdomain DNS configuration issues (PI138376)"
    fi
    
    echo
    return
  else
    echo -e "${green}✓ Domain ${realm} is reachable${nc}"
    echo "LDAP Servers:"
    echo "$ldap_servers" | head -n3
    echo
  fi
  
  # Step 2: Check for existing tickets
  echo -e "${cyan}Step 2: Checking for existing Kerberos tickets...${nc}"
  if ! as_console_user klist &>/dev/null; then
    echo -e "${yellow}✗ No Kerberos tickets found${nc}"
    echo
    if confirm "Would you like to attempt manual ticket acquisition? (y/n): "; then
      echo "Run: kinit"
      echo "Then retry this function"
    fi
    echo
    return
  else
    echo -e "${green}✓ Kerberos tickets found${nc}"
    as_console_user klist
    echo
  fi
  
  # Step 3: Check com.jamf.connect.state plist
  echo -e "${cyan}Step 3: Checking com.jamf.connect.state plist...${nc}"
  local consoleUser homePath statePlist
  consoleUser=$(console_user)
  
  if [ -z "$consoleUser" ]; then
    echo -e "${yellow}No console user detected${nc}"
    echo
    return
  fi
  
  homePath=$(user_home_of "$consoleUser")
  if [ -z "$homePath" ]; then
    echo -e "${yellow}Unable to determine home directory${nc}"
    echo
    return
  fi
  
  statePlist="${homePath}/Library/Preferences/com.jamf.connect.state.plist"
  if [ ! -f "$statePlist" ]; then
    echo -e "${red}✗ State plist not found at ${statePlist}${nc}"
    echo
    return
  fi
  
  echo -e "${green}✓ State plist found${nc}"
  echo
  
  # Extract shortnames from state plist
  local userShortName customShortName
  userShortName=$(defaults read "$statePlist" UserShortName 2>/dev/null)
  customShortName=$(defaults read "$statePlist" CustomShortName 2>/dev/null)
  
  echo "Shortname Information:"
  if [ -n "$userShortName" ]; then
    echo "  UserShortName: ${userShortName}"
  fi
  if [ -n "$customShortName" ]; then
    echo "  CustomShortName: ${customShortName}"
    echo -e "  ${cyan}(CustomShortName takes precedence)${nc}"
  fi
  echo
  
  # Step 4: Compare shortname from ticket vs state plist
  echo -e "${cyan}Step 4: Comparing Kerberos ticket principal with state plist...${nc}"
  local ticket_principal ticket_shortname ticket_realm
  ticket_principal=$(as_console_user klist 2>/dev/null | grep "Principal:" | awk '{print $2}')
  ticket_shortname=$(echo "$ticket_principal" | cut -d'@' -f1)
  ticket_realm=$(echo "$ticket_principal" | cut -d'@' -f2)
  
  echo "From Kerberos Ticket:"
  echo "  Principal: ${ticket_principal}"
  echo "  Shortname: ${ticket_shortname}"
  echo "  Realm: ${ticket_realm}"
  echo
  
  # Determine which shortname JC will use
  local jc_shortname
  if [ -n "$customShortName" ]; then
    jc_shortname="$customShortName"
  elif [ -n "$userShortName" ]; then
    jc_shortname="$userShortName"
  else
    jc_shortname="Unknown"
  fi
  
  echo "Jamf Connect will use: ${jc_shortname}"
  echo
  
  # Validate match
  if [ "$ticket_shortname" = "$jc_shortname" ]; then
    echo -e "${green}✓ Shortnames MATCH - Kerberos should work${nc}"
  else
    echo -e "${red}✗ SHORTNAME MISMATCH DETECTED${nc}"
    echo
    echo -e "${yellow}Fix Required:${nc}"
    echo "The shortname in your Kerberos ticket (${ticket_shortname}) does not match"
    echo "what Jamf Connect is using (${jc_shortname})."
    echo
    echo "Solutions:"
    echo "  1. Add 'AskForShortName' key to Kerberos configuration"
    echo "  2. Set 'ShortName' key to: ${ticket_shortname}"
    echo "  3. Reset state plist:"
    echo "     defaults delete ${statePlist} CustomShortName"
    echo "     defaults delete ${statePlist} DisplayName"
    echo
  fi
  
  # Step 5: Check Kerberos configuration keys
  echo -e "${cyan}Step 5: Checking Kerberos configuration...${nc}"
  local kerb_keys=("Realm" "AutoRenewTickets" "CacheTicketsOnNetworkChange" "AskForShortName" "ShortName")
  
  for key in "${kerb_keys[@]}"; do
    local value
    value="$(plist_get "$MENU_PLIST_DEF" "Kerberos:${key}")"
    if [ -n "$value" ]; then
      echo -e "  ${green}${key}:${nc} ${value}"
    else
      echo -e "  ${yellow}${key}:${nc} Not configured"
    fi
  done
  echo
  
  # Step 6: Offer to test ticket acquisition
  echo -e "${cyan}Step 6: Test Jamf Connect ticket acquisition${nc}"
  if confirm "Force Jamf Connect to fetch tickets? (y/n): "; then
    echo "Destroying existing tickets..."
    as_console_user kdestroy 2>/dev/null
    
    echo "Triggering Jamf Connect ticket fetch..."
    open_for_console "jamfconnect://gettickets"
    
    sleep 3
    echo
    echo "Checking for new tickets..."
    if as_console_user klist &>/dev/null; then
      echo -e "${green}✓ Tickets successfully acquired!${nc}"
      as_console_user klist
    else
      echo -e "${red}✗ Failed to acquire tickets${nc}"
      echo
      echo "Troubleshooting steps:"
      echo "  1. Check Heimdal logs:"
      echo "     log stream --style compact --predicate 'subsystem == \"com.apple.Heimdal\"'"
      echo "  2. Check Jamf Connect logs:"
      echo "     log stream --style compact --predicate 'subsystem == \"com.jamf.connect\"'"
      echo "  3. Verify network connectivity to domain"
      echo "  4. Ensure Jamf Connect keychain item exists"
    fi
  fi
  
  echo
  echo -e "${cyan}Useful Commands:${nc}"
  echo "  kinit                          - Manually fetch Kerberos tickets"
  echo "  klist                          - List current Kerberos tickets"
  echo "  kdestroy                       - Destroy all Kerberos tickets"
  echo "  dig +short -t SRV _ldap._tcp.${realm} - Check LDAP servers"
  echo "  open jamfconnect://gettickets  - Force JC to fetch tickets"
  echo
}

# ============================================================================
# 12. Privilege Elevation Control
# ============================================================================
# 12.1 privilege_elevation: menu 12. Control privilege elevation from the command line.
privilege_elevation() {
  echo -e "${purple}=== Privilege Elevation Control ===${nc}"
  echo "Control privilege elevation via command line"
  echo
  echo "  1. Elevate current user"
  echo "  2. Demote current user" 
  echo "  3. Check elevation status"
  echo "  4. View elevation logs"
  echo "  5. Return to main menu"
  read -r -p "Select an option: " choice
  
  case "$choice" in
    1)
      jc_cmd="$(find_jamfconnect_command)"
      if [ -z "$jc_cmd" ]; then
        echo -e "${red}jamfconnect command not found.${nc}"
        echo "Make sure Jamf Connect is installed."
        echo
        return
      fi
      
      echo "Sending elevation request..."
      if "$jc_cmd" acc-promo --elevate; then
        echo -e "${green}Elevation request sent successfully.${nc}"
        echo "Check Jamf Connect menu for authentication prompts."
      else
        echo -e "${red}Elevation failed. Check logs for details.${nc}"
      fi
      ;;
    2)
      jc_cmd="$(find_jamfconnect_command)"
      if [ -z "$jc_cmd" ]; then
        echo -e "${red}jamfconnect command not found.${nc}"
        echo
        return
      fi
      
      echo "Demoting user to standard..."
      if "$jc_cmd" acc-promo --demote; then
        echo -e "${green}User demoted to standard successfully.${nc}"
      else
        echo -e "${red}Demotion failed.${nc}"
      fi
      ;;
    3)
      echo "Checking current elevation status..."
      echo
      
      # Check if user is admin
      local consoleUser
      consoleUser=$(console_user)
      
      if [ -z "$consoleUser" ]; then
        echo "No console user detected."
        echo
        return
      fi
      
      if id -Gn "$consoleUser" | grep -qw admin; then
        echo -e "${green}User ${consoleUser} currently has ADMIN privileges${nc}"
      else
        echo -e "${yellow}User ${consoleUser} currently has STANDARD privileges${nc}"
      fi
      echo
      
      # Check promotion count
      local homePath promo_count
      homePath=$(user_home_of "$consoleUser")
      if [ -n "$homePath" ]; then
        promo_count=$(defaults read "${homePath}/Library/Preferences/com.jamf.connect.plist" UserPromotionCount 2>/dev/null)
        if [ -n "$promo_count" ]; then
          echo "Promotion count this month: ${promo_count}"
        fi
      fi
      ;;
    4)
      echo "Recent elevation events:"
      echo
      if [ -f "$PRIVILEGE_LOG" ]; then
        tail -n 20 "$PRIVILEGE_LOG"
      else
        echo "No elevation log found at $PRIVILEGE_LOG"
        echo
        echo "Checking unified logs for recent elevations..."
        log show --style compact --predicate '((subsystem == "com.jamf.connect.daemon") OR (subsystem == "com.jamf.connect")) && (category == "PrivilegeElevation")' --last "1h" 2>&1 | tail -n 20
      fi
      ;;
    5)
      return
      ;;
    *)
      echo -e "${red}Invalid option.${nc}"
      ;;
  esac
  echo
}

# ============================================================================
# 13. Update Jamf Connect
# ============================================================================
# 13.1 update_jamf_connect: menu 15. Download and install the latest Jamf Connect, after
#     confirmation.
update_jamf_connect() {
  echo -e "${purple}=== Update Jamf Connect ===${nc}"
  if ! confirm "This will download and install the latest Jamf Connect. Proceed? (y/n): "; then
    echo -e "${yellow}Update cancelled. Returning to main menu.${nc}"
    echo
    return
  fi

  local dmg="${TMP_DIR}/JamfConnect.dmg"
  echo "Downloading Jamf Connect DMG..."
  if ! curl -fsSL --proto "=https" --tlsv1.2 "https://files.jamfconnect.com/JamfConnect.dmg" -o "$dmg"; then
    echo -e "${red}Failed to download JamfConnect.dmg.${nc}"
    echo
    return
  fi

  echo "Mounting DMG..."
  local mountpoint
  mountpoint=$(hdiutil attach -nobrowse -quiet "$dmg" | grep '/Volumes/' | awk -F'\t' '{print $3}' | head -n1)
  if [ -z "$mountpoint" ]; then
    echo -e "${red}Failed to mount JamfConnect.dmg.${nc}"
    rm -f "$dmg"
    echo
    return
  fi

  # This runs as root: refuse to install anything that is not Apple-signed
  if ! pkgutil --check-signature "${mountpoint}/JamfConnect.pkg" 2>/dev/null | grep -q "(483DWKW443)"; then
    echo -e "${red}Package signature check failed. Not installing.${nc}"
    hdiutil detach "$mountpoint" -quiet
    rm -f "$dmg"
    echo
    return
  fi

  echo "Installing Jamf Connect package..."
  if ! /usr/sbin/installer -pkg "${mountpoint}/JamfConnect.pkg" -target / >"$TMP_DIR/installer.log" 2>&1; then
    echo -e "${red}Jamf Connect installation failed. Last installer output:${nc}"
    tail -n 5 "$TMP_DIR/installer.log"
    hdiutil detach "$mountpoint" -quiet
    rm -f "$dmg"
    echo
    return
  fi

  hdiutil detach "$mountpoint" -quiet
  rm -f "$dmg"

  # Verify installation (check both locations for JC 2.x and 3.x)
  local installed_ver=""
  if [ -d "$JAMF_CONNECT_APP" ]; then
    installed_ver="$(get_ver "$JAMF_CONNECT_APP/Contents/Info.plist")"
  elif [ -d "/Library/Security/SecurityAgentPlugins/JamfConnectLogin.bundle" ]; then
    installed_ver=$(get_ver "$JCLW_BUNDLE_PLIST")
  fi
  
  if [ -n "$installed_ver" ]; then
    echo -e "${green}Jamf Connect ${installed_ver} installed successfully!${nc}"
  else
    echo -e "${yellow}Installation completed. Please verify Jamf Connect components.${nc}"
  fi
  echo
}

# ============================================================================
# 14. User Analysis and MDM Status
# ============================================================================
# 14.1 is_admin_user: return 0 if the user is in the admin group. Args: user name.
is_admin_user() { dsmemberutil checkmembership -U "$1" -G admin 2>/dev/null | grep -q "user is a member"; }

# 14.2 print_jc_user: print one Jamf Connect user, with identity provider and admin status. Args:
#     user name.
print_jc_user() {  # USER: a Jamf Connect account with its identity attributes
  local idp="Unknown" pair label var
  check_jamf_connect_attributes "$1"
  if [ -n "$JC_ATTR_AZURE_USER" ]; then idp="Azure/Entra"
  elif [ -n "$JC_ATTR_OKTA_USER" ]; then idp="Okta"
  elif [ -n "$JC_ATTR_OIDC_PROVIDER" ]; then idp="OIDC"
  fi
  echo -e "${green}✓${nc} $1 $(is_admin_user "$1" && echo "[Admin]" || echo "[Standard]") $(check_mobile_account "$1" && echo "[Mobile+JC]" || echo "[Local+JC]") ($idp)"
  for pair in "AzureUser:JC_ATTR_AZURE_USER" "OktaUser:JC_ATTR_OKTA_USER" "NetworkUser:JC_ATTR_NETWORK_USER" \
              "OIDCProvider:JC_ATTR_OIDC_PROVIDER" "Last Network SignIn:JC_ATTR_NETWORK_SIGNIN"; do
    label="${pair%%:*}"; var="${pair#*:}"
    [ -n "${!var}" ] && echo "  └─ $label: ${!var}"
  done
  [ -n "$(get_user_aliases "$1")" ] && echo "  └─ Aliases: $(get_user_aliases "$1")"
  echo
}

# 14.3 print_unmigrated_user: print one local account not yet migrated to Jamf Connect. Args: user
#     name.
print_unmigrated_user() {  # USER
  local tag
  tag="$(check_mobile_account "$1" && echo "[Mobile]" || echo "[Local]")"
  echo -e "${yellow}✗${nc} $1 $(is_admin_user "$1" && echo "[Admin]" || echo "[Standard]") $tag"
  echo
}

# 14.4 print_mobile_user: print one mobile account, and whether it has Jamf Connect. Args: user
#     name.
print_mobile_user() {  # USER: AD mobile account, to demobilize before unbinding
  local jc
  jc="$(check_jamf_connect_attributes "$1" && echo "${green}[Has JC]${nc}" || echo "${yellow}[No JC]${nc}")"
  echo -e "${cyan}⚠${nc} $1 $(is_admin_user "$1" && echo "[Admin]" || echo "[Standard]") $jc"
  echo "  └─ AD Node: $(dscl_attr "$1" OriginalNodeName)"
  echo "  └─ UID: $(id -u "$1" 2>/dev/null)"
  echo
}

# 14.5 print_group: print a titled list of users, using a function for each one. Args: title,
#     function, users...
print_group() {
  local title="$1" fn="$2" u
  shift 2
  [ "$#" -gt 0 ] || return 0
  echo -e "${purple}${title} ($#)${nc}"
  echo
  for u in "$@"; do "$fn" "$u"; done
}

# 14.6 user_analysis: menu 13. Group users by Jamf Connect status and show MDM status.
user_analysis() {
  local consoleuser user_enrollment total=0 u pct=0 filled
  local -a jc_list=() unmigrated_list=() mobile_list=()
  echo -e "${purple}=== User Analysis & MDM Status ===${nc}"
  echo "Migration status for local accounts, AD mobile accounts, and the console user's MDM status."
  echo

  consoleuser="$(console_user)"
  if [ -z "$consoleuser" ]; then
    echo -e "${yellow}No console user detected. Skipping MDM status.${nc}"
  else
    echo -e "${green}Console user:${nc} $consoleuser"
    sudo -u "$consoleuser" profiles status -type enrollment 2>/dev/null
    user_enrollment="$(sudo -u "$consoleuser" profiles list -user "$consoleuser" 2>/dev/null | grep -i enrollment | head -1)"
    [ -n "$user_enrollment" ] && echo -e "${green}✓ User has an enrollment profile${nc}" || echo -e "${yellow}✗ No user enrollment profile${nc}"
    sudo -u "$consoleuser" defaults domains 2>/dev/null | grep -q com.apple.mdm \
      && echo -e "${green}✓ User has MDM managed preferences${nc}" \
      || echo -e "${yellow}✗ No MDM managed preferences (user-level profiles may not work)${nc}"
  fi
  echo

  echo "Scanning user accounts..."
  while IFS= read -r u; do
    is_system_account "$u" && continue
    [ "$(id -u "$u" 2>/dev/null || echo 0)" -ge 500 ] || continue
    total=$((total + 1))
    check_mobile_account "$u" && mobile_list+=("$u")
    if check_jamf_connect_attributes "$u"; then jc_list+=("$u"); else unmigrated_list+=("$u"); fi
  done < <(get_all_users_with_passwords)

  echo
  echo "Total accounts:   $total"
  echo -e "${green}Jamf Connect:     ${#jc_list[@]}${nc}"
  echo -e "${yellow}Not migrated:     ${#unmigrated_list[@]}${nc}"
  echo -e "${cyan}Mobile (AD):      ${#mobile_list[@]}${nc}"
  [ "$total" -gt 0 ] && pct=$(( ${#jc_list[@]} * 100 / total ))
  filled=$(( pct / 5 ))
  printf "Migration: [%s%s] %d%%\n" "$(printf '%*s' "$filled" '' | tr ' ' '=')" "$(printf '%*s' $((20 - filled)) '' | tr ' ' '-')" "$pct"
  echo

  read -r -p "View account details? (y/n/b to go back): " ans
  case "$ans" in
    [Bb]) return ;;
    [Yy])
      print_group "Jamf Connect users" print_jc_user "${jc_list[@]}"
      print_group "Not migrated" print_unmigrated_user "${unmigrated_list[@]}"
      if [ "${#mobile_list[@]}" -gt 0 ]; then
        print_group "Mobile accounts (AD demobilization)" print_mobile_user "${mobile_list[@]}"
        echo -e "${yellow}Action required:${nc}"
        echo "  1. Enable DemobilizeUsers in the Jamf Connect Login configuration"
        echo "  2. Have users sign in with Jamf Connect to demobilize their accounts"
        echo "  3. Unbind from AD only after every mobile account is demobilized"
        echo
      fi
      ;;
  esac

  if [ "${#unmigrated_list[@]}" -gt 0 ] || [ "${#mobile_list[@]}" -gt 0 ]; then
    echo -e "${purple}Recommendations${nc}"
    [ "${#unmigrated_list[@]}" -gt 0 ] && echo -e "${yellow}• ${#unmigrated_list[@]} user(s) need Jamf Connect configuration${nc}"
    [ "${#mobile_list[@]}" -gt 0 ] && echo -e "${cyan}• ${#mobile_list[@]} mobile account(s) must be demobilized before AD unbinding${nc}"
    [ -n "$consoleuser" ] && [ -z "$user_enrollment" ] && echo -e "${yellow}• Console user is not MDM-managed; consider device-level profiles${nc}"
    echo
  fi

  read -r -p "View MDM-managed user details and remediation? (y/n/b to go back): " ans
  case "$ans" in
    [Yy])
      cat <<'TXT'

What is an MDM-managed user?
  An MDM-managed (or MDM-capable/MDM-enabled) user can receive:
    - User-level configuration profiles
    - User-scoped certificates
    - User-specific MDM commands

How users become MDM-managed:
  1. First user created by Setup Assistant during Automated Device Enrollment
  2. Administrator initiates user enrollment via enrollment URL
  3. Mobile accounts (bound to directory) with token registration

Jamf Connect limitation:
  Jamf Connect creates local accounts AFTER MDM enrollment completes.
  These accounts are NOT MDM-managed by default.
    X User-level configuration profiles will NOT work
    X User-scoped certificates cannot be deployed
    X Some MDM features will be unavailable

Recommendation:
  Treat macOS like iOS/iPadOS - scope all profiles and certificates to
  the device level (computer groups) instead of user level.

Remediation options
  Option 1: Use device-level profiles (recommended)
    - Scope all configuration profiles to computer groups
    - Scope certificates to device level
    - This is the Apple-recommended approach for modern macOS

  Option 2: Create managed users from the start
    Use Enrollment Customizations (macOS 10.15+):
    1. Configure SSO in Jamf Pro
    2. Create Enrollment Customization with SSO payload
    3. Configure PreStage with:
       - Enrollment Customization
       - Pre-fill primary account (device owner's details)
       - Lock primary account information
    4. Deploy Jamf Connect AFTER enrollment to sync passwords

  Option 3: Convert existing user to managed
    WARNING: Requires user interaction and may affect workflows
    Requirements:
      - User must be an administrator
      - Machine must be in Apple Business/School Manager
      - Machine must be assigned to a PreStage
      - User needs MDM enrollment permissions
    Command (run as the user):  sudo profiles renew -type enrollment
    This will:
      - Prompt user to re-enroll via System Settings
      - Require MDM credentials if SSO is enabled
      - Make the user MDM-managed upon completion

Note about demobilization (if migrating from Active Directory mobile accounts):
  - Demobilization removes MDM-capable status
  - Transition to device-level profiles BEFORE demobilizing
  - See Jamf Pro documentation for migration procedures

Additional resources
  - Jamf Tech Thoughts: MDM-capable users
    https://community.jamf.com/tech-thoughts-180/mdm-capable-mdm-enabled-or-mdm-managed-users-why-to-not-use-user-level-configuration-profiles-53431
  - Apple: Enabling MDM for local user accounts
    https://support.apple.com/guide/deployment/enabling-mdm-for-local-user-accounts
  - Jamf Pro: Enrollment Customizations
    https://learn.jamf.com/bundle/jamf-pro-documentation/page/Enrollment_Customizations.html
TXT
      ;;
  esac
  echo
}

# ============================================================================
# 15. Uninstall Jamf Connect
# ============================================================================
# 15.1 uninstall_jamf_connect: menu 16. Remove Jamf Connect, after confirmation.
uninstall_jamf_connect() {
  echo -e "${purple}=== Uninstall Jamf Connect ===${nc}"
  if ! confirm "This will remove Jamf Connect apps, login components, related data, and Self Service+ (/Applications/Self Service+.app). Proceed? (y/n): "; then
    echo -e "${yellow}Uninstall cancelled. Returning to main menu.${nc}"
    echo
    return
  fi

  # Quit processes using pkill
  echo "Stopping Jamf Connect processes..."
  pkill 'UnlockToken' 2>/dev/null || true
  pkill 'Jamf Connect' 2>/dev/null || true
  pkill 'Self Service+' 2>/dev/null || true

  /usr/bin/logger 'Killing Jamf Connect processes'

  # Removing unlock pair
  sc_auth unpair 2>/dev/null || true
  rm -rf "/Library/Caches/com.jamf.connect.unlock"
  /usr/bin/logger 'Jamf unlock pair removed'

  pkgutil --regexp --forget 'com.jamf.connect.*' 2>/dev/null || true

  rm -rf "/Library/Managed Preferences/com.jamf.connect.login.plist"
  rm -rf "/Library/Managed Preferences/com.jamf.connect.plist"
  rm -rf "/Library/Managed Preferences/com.jamf.connect.authchanger.plist"
  rm -rf "/Library/Managed Preferences/admin/com.jamf.connect.login.plist"
  rm -rf "/Library/LaunchAgents/com.jamf.connect.unlock.login.plist"

  /usr/bin/logger 'starting uninstall script'

  # Paths for launchd items and apps
  local SyncLA VerifyLA Connect2LA DaemonLD DaemonSSP
  SyncLA='/Library/LaunchAgents/com.jamf.connect.sync.plist'
  VerifyLA='/Library/LaunchAgents/com.jamf.connect.verify.plist'
  Connect2LA="$JC_LAUNCHAGENT"
  DaemonLD="$JC_DAEMON_CLASSIC"
  DaemonSSP="$JC_DAEMON_SSP"

  local SyncApp VerifyApp ConfigApp ConnectApp DaemonDir EvaluationAssets ChromeExtensions
  SyncApp='/Applications/Jamf Connect Sync.app/'
  VerifyApp='/Applications/Jamf Connect Verify.app/'
  ConfigApp='/Applications/Jamf Connect Configuration.app/'
  ConnectApp='/Applications/Jamf Connect.app/'
  DaemonDir='/Library/Application Support/JamfConnect'

  EvaluationAssets='/Users/Shared/JamfConnectEvaluationAssets/'
  ChromeExtensions='/Library/Google/Chrome/NativeMessagingHosts/'

  # Console user - with validation
  local consoleuser uid
  consoleuser=$(console_user)
  
  if [ -z "$consoleuser" ]; then
    echo -e "${yellow}No console user detected. Skipping user-specific LaunchAgent unloading.${nc}"
    uid=0
  else
    if ! id "$consoleuser" >/dev/null 2>&1; then
      echo -e "${yellow}Console user ${consoleuser} not found. Skipping user-specific operations.${nc}"
      uid=0
    else
      uid=$(/usr/bin/id -u "$consoleuser" 2>/dev/null || echo 0)
      /usr/bin/logger "Console user is ${consoleuser}, UID: ${uid}"
    fi
  fi

  # Per-user unlock token files live in the console user's home, not root's $HOME
  if [ -n "$consoleuser" ]; then
    local user_home
    user_home="$(user_home_of "$consoleuser")"
    if [ -n "$user_home" ]; then
      rm -rf "${user_home}/Library/Containers/com.jamf.connect.unlock.login.token" \
             "${user_home}/Library/Application Scripts/com.jamf.connect.unlock.login.token"
    fi
  fi

  # Disable and remove LaunchAgents
  remove_launchagent "$SyncLA" "$uid"
  remove_launchagent "$VerifyLA" "$uid"
  remove_launchagent "$Connect2LA" "$uid"

  # Remove Classic Daemon (JC 2.x)
  if [ -f "$DaemonLD" ]; then
    echo "Jamf Connect Launch Daemon (Classic/JC 2.x) is present. Unloading and removing..."
    /bin/launchctl unload "$DaemonLD" 2>/dev/null || true
    rm -f "$DaemonLD"
  fi

  # Remove SSP Daemon (JC 3.0+)
  if [ -f "$DaemonSSP" ]; then
    echo "Jamf Connect Launch Daemon (SSP/JC 3.0+) is present. Unloading and removing..."
    /bin/launchctl bootout system "$DaemonSSP" 2>/dev/null || true
    rm -f "$DaemonSSP"
  fi

  # Remove daemon directory
  if [ -d "$DaemonDir" ]; then
    rm -rf "$DaemonDir"
  fi

  echo "Jamf Connect LaunchAgents and Daemons removed"
  rm -f "/usr/local/bin/jamfconnect"

  # Reset authentication database
  if [ -f "$AUTHCHANGER_BIN" ]; then
    "$AUTHCHANGER_BIN" -reset 2>/dev/null || true
    echo "Default macOS loginwindow has been restored"
    rm -f "$AUTHCHANGER_BIN"
    rm -f "$PAM_MODULE"
    rm -rf "/Library/Security/SecurityAgentPlugins/JamfConnectLogin.bundle"
    echo "Jamf Connect Login components have been removed"
  else
    echo "Jamf Connect Login not installed; can't delete login components"
  fi

  # Remove Jamf Connect applications
  [ -d "$SyncApp" ] && rm -rf "$SyncApp"
  [ -d "$VerifyApp" ] && rm -rf "$VerifyApp"
  [ -d "$ConfigApp" ] && rm -rf "$ConfigApp"
  [ -d "$ConnectApp" ] && rm -rf "$ConnectApp"
  [ -d "$SSP_APP" ] && rm -rf "$SSP_APP"

  echo "Jamf Connect Applications have been removed"

  # Remove evaluation assets
  if [ -d "$EvaluationAssets" ]; then
    rm -rf "$EvaluationAssets"
    echo "Jamf Connect Evaluation Assets have been removed"
  fi

  # Remove Chrome extensions
  if [ -d "$ChromeExtensions" ]; then
    rm -rf "$ChromeExtensions"
    echo "Jamf Connect Chrome extensions have been removed"
  fi

  # Remove Jamf Connect evaluation profiles
  local profilesArray=()
  local counter=0
  
  while IFS= read -r line; do
    if [[ "$line" =~ attribute:\ profileIdentifier:\ ([^\ ]+) ]]; then
      profilesArray+=("${BASH_REMATCH[1]}")
      ((counter++))
    fi
  done < <(profiles list 2>/dev/null | grep -i com.jamf.connect)

  if [ "$counter" -eq 0 ]; then
    echo "There were 0 Jamf Connect Profiles found. Continuing..."
  else
    echo "There were ${counter} Jamf Connect Profiles found. Removing..."
  fi

  for id in "${profilesArray[@]}"; do
    echo "Removing the profile ${id}..."
    /usr/bin/profiles -R -p "$id" 2>/dev/null || true
  done

  # Remove user defaults
  if [ -n "$consoleuser" ] && id "$consoleuser" >/dev/null 2>&1; then
    echo "Cleaning Jamf Connect user defaults for ${consoleuser}..."
    sudo -u "$consoleuser" -H bash <<'EOFDEFAULTS'
      defaults delete ~/Library/Group\ Containers/483DWKW443.jamf.connect/Library/Preferences/483DWKW443.jamf.connect 2>/dev/null || true
      defaults delete com.jamf.connect 2>/dev/null || true
      defaults delete com.jamf.connect.state 2>/dev/null || true
      security delete-generic-password -l "Jamf Connect" 2>/dev/null || true
      defaults delete ~/Library/Group\ Containers/group.com.jamf.connect/Library/Preferences/group.com.jamf.connect 2>/dev/null || true
EOFDEFAULTS
  else
    echo -e "${yellow}Cannot clean user defaults: console user not detected or invalid${nc}"
  fi

  echo
  [ "$counter" -gt 0 ] && echo "${counter} Jamf Connect Profiles have been removed."
  echo "All Jamf Connect components have been removed."
  echo
}

# ============================================================================
# 16. Restart Services
# ============================================================================
# 16.1 restart_services: menu 6. Restart the Jamf Connect services.
restart_services() {
  echo -e "${purple}=== Restart Jamf Connect Services ===${nc}"
  echo
  echo "This will restart all Jamf Connect processes:"
  echo "  - Jamf Connect Menu Bar (JCMB)"
  echo "  - Jamf Connect Daemon"
  echo "  - Related authentication processes"
  echo
  if ! confirm "Are you sure you want to restart services? (y/N): "; then
    echo "Operation cancelled."
    echo
    return
  fi
  
  echo "Stopping Jamf Connect processes..."
  
  # Kill Jamf Connect Menu Bar
  if pgrep -x "Jamf Connect" >/dev/null 2>&1; then
    killall "Jamf Connect" 2>/dev/null
    echo "  ✓ Stopped Jamf Connect Menu Bar"
  else
    echo "  - Jamf Connect Menu Bar not running"
  fi
  
  # Kill Jamf Connect Daemon
  if pgrep -x "JamfConnectDaemon" >/dev/null 2>&1; then
    killall "JamfConnectDaemon" 2>/dev/null
    echo "  ✓ Stopped Jamf Connect Daemon"
  else
    echo "  - Jamf Connect Daemon not running"
  fi
  
  sleep 2
  
  echo
  echo "Starting Jamf Connect processes..."
  
  # Start Jamf Connect Menu Bar if installed
  if [ -d "$JAMF_CONNECT_APP" ]; then
    open_for_console "$JAMF_CONNECT_APP"
    echo "  ✓ Started Jamf Connect Menu Bar"
  else
    echo "  - Jamf Connect Menu Bar not installed"
  fi
  
  # Daemon will auto-restart via LaunchDaemon
  sleep 2
  if pgrep -x "JamfConnectDaemon" >/dev/null 2>&1; then
    echo "  ✓ Jamf Connect Daemon restarted automatically"
  else
    echo "  ! Jamf Connect Daemon did not restart (check LaunchDaemon)"
  fi
  
  echo
  echo -e "${green}Services restart complete.${nc}"
  echo
}

# ============================================================================
# 17. Clear Kerberos Tickets
# ============================================================================
# 17.1 clear_kerberos: menu 7. Destroy the current user's Kerberos tickets, after confirmation.
clear_kerberos() {
  echo -e "${purple}=== Clear Kerberos Tickets ===${nc}"
  echo
  echo "This will destroy all Kerberos tickets for the current user."
  echo "User will need to re-authenticate to obtain new tickets."
  echo
  
  # Check if user has tickets
  if ! as_console_user klist >/dev/null 2>&1; then
    echo -e "${yellow}No Kerberos tickets found for current user.${nc}"
    echo
    return
  fi
  
  echo "Current Kerberos tickets:"
  as_console_user klist 2>/dev/null | head -10
  echo
  
  if ! confirm "Are you sure you want to clear all Kerberos tickets? (y/N): "; then
    echo "Operation cancelled."
    echo
    return
  fi
  
  echo "Clearing Kerberos tickets..."
  if as_console_user kdestroy 2>/dev/null; then
    echo -e "${green}✓ All Kerberos tickets cleared successfully.${nc}"
  else
    echo -e "${red}✗ Failed to clear Kerberos tickets.${nc}"
  fi
  echo
}

# ============================================================================
# 18. Reset Keychain Items
# ============================================================================
# 18.1 reset_keychain: menu 8. Reset the Jamf Connect keychain items, after confirmation.
reset_keychain() {
  echo -e "${purple}=== Reset Keychain Items ===${nc}"
  echo
  echo "This will reset Jamf Connect-related keychain items:"
  echo "  - Jamf Connect password items"
  echo "  - Network authentication items"
  echo "  - Cached credentials"
  echo
  echo -e "${yellow}Note: User will need to re-enter credentials.${nc}"
  echo
  
  if ! confirm "Are you sure you want to reset keychain items? (y/N): "; then
    echo "Operation cancelled."
    echo
    return
  fi
  
  echo "Searching for Jamf Connect keychain items..."
  
  # Search the console user's keychain (root's keychain has none of these items)
  local items_found=0 item flag label
  for item in "-l Jamf Connect" "-l JamfConnect" "-s com.jamf.connect"; do
    flag="${item%% *}"    # -l or -s
    label="${item#* }"    # the item name
    while as_console_user security find-generic-password "$flag" "$label" >/dev/null 2>&1; do
      echo "  Found: ${label}"
      as_console_user security delete-generic-password "$flag" "$label" >/dev/null 2>&1 || break
      echo "    ✓ Removed"
      items_found=$((items_found + 1))
    done
  done
  
  echo
  if [ "$items_found" -eq 0 ]; then
    echo -e "${yellow}No Jamf Connect keychain items found.${nc}"
  else
    echo -e "${green}Reset $items_found keychain item(s).${nc}"
    echo "User will be prompted for credentials on next sign-in."
  fi
  echo
}

# ============================================================================
# 19. Force Password Prompt
# ============================================================================
# 19.1 force_password_prompt: menu 9. Make Jamf Connect ask for the password at the next sign-in.
force_password_prompt() {
  echo -e "${purple}=== Force Password Prompt ===${nc}"
  echo
  echo "This will force Jamf Connect to prompt for password on next sign-in by:"
  echo "  - Clearing saved credentials"
  echo "  - Forcing fresh authentication"
  echo
  
  if ! confirm "Are you sure you want to force password prompt? (y/N): "; then
    echo "Operation cancelled."
    echo
    return
  fi
  
  # Clear keychain items (reuse function)
  echo "Clearing saved credentials..."
  as_console_user security delete-generic-password -l "Jamf Connect" 2>/dev/null && echo "  ✓ Cleared Jamf Connect credentials"
  as_console_user security delete-generic-password -l "JamfConnect" 2>/dev/null
  
  # Kill Jamf Connect to force fresh start
  echo
  echo "Restarting Jamf Connect..."
  killall "Jamf Connect" 2>/dev/null
  sleep 1
  
  if [ -d "/Applications/Jamf Connect.app" ]; then
    open_for_console "/Applications/Jamf Connect.app"
    echo "  ✓ Jamf Connect restarted"
  fi
  
  echo
  echo -e "${green}Password prompt will appear on next sign-in attempt.${nc}"
  echo
}

# ============================================================================
# 20. Fix Authorization Database
# ============================================================================
# 20.1 fix_authdb: menu 10. Repair the authorization database with authchanger.
fix_authdb() {
  echo -e "${purple}=== Fix Authorization Database ===${nc}"
  echo
  
  if [ ! -x "$AUTHCHANGER_BIN" ]; then
    echo -e "${red}authchanger not found at ${AUTHCHANGER_BIN}.${nc}"
    echo "Cannot verify or repair authorization database."
    echo
    return
  fi
  
  echo "This will verify and optionally repair the authorization database."
  echo
  
  # Check current state
  echo "Checking authorization database..."
  local auth_output
  auth_output=$("$AUTHCHANGER_BIN" -print 2>&1)
  
  # Check if JamfConnect mechanism is present
  if echo "$auth_output" | grep -q "JamfConnectLogin:"; then
    echo -e "${green}✓ Jamf Connect Login mechanism is properly configured${nc}"
    echo
    
    echo "Current mechanisms:"
    echo "$auth_output" | awk '
      /Entry[[:space:]]+system\.login\.console/ { in_block=1; next }
      /^Entry[[:space:]]+/ { in_block=0 }
      in_block && /mechanisms/ { in_mech=1; next }
      in_block && in_mech {
        if ($1 ~ /^[[:space:]]*$/) next
        if ($1 ~ /^shared$/ || $1 ~ /^created$/ || $1 ~ /^modified$/) in_mech=0
        else print "  " $0
      }
    '
    echo
    
    if ! confirm "Authorization database appears healthy. Reset anyway? (y/N): "; then
      echo "No changes made."
      echo
      return
    fi
  else
    echo -e "${yellow}! Jamf Connect Login mechanism not found${nc}"
    echo
    echo "This may indicate:"
    echo "  - Jamf Connect Login not installed"
    echo "  - Authorization database corruption"
    echo "  - Manual authchanger reset needed"
    echo
    
    if ! confirm "Attempt to repair authorization database? (y/N): "; then
      echo "Operation cancelled."
      echo
      return
    fi
  fi
  
  echo "Resetting authorization database..."
  
  # Reset to macOS default
  if "$AUTHCHANGER_BIN" -reset 2>&1; then
    echo -e "${green}✓ Reset to macOS default${nc}"
  else
    echo -e "${red}✗ Failed to reset${nc}"
    echo
    return
  fi
  
  # Re-enable Jamf Connect if mechanism exists
  if [ -f "/Library/Security/SecurityAgentPlugins/JamfConnectLogin.bundle/Contents/MacOS/JamfConnectLogin" ]; then
    echo
    echo "Re-enabling Jamf Connect Login mechanism..."
    if "$AUTHCHANGER_BIN" -JamfConnect 2>&1; then
      echo -e "${green}✓ Jamf Connect Login mechanism enabled${nc}"
    else
      echo -e "${yellow}! Could not enable Jamf Connect Login${nc}"
      echo "You may need to reinstall Jamf Connect Login."
    fi
  fi
  
  echo
  echo -e "${green}Authorization database repair complete.${nc}"
  echo
}

# 20.2 exit_script: exit the script with status 0.
exit_script() {
  echo -e "${red}Exiting JCP v${SCRIPT_VERSION}...${nc}"
  exit 0
}

# ============================================================================
# 21. Menu
# ============================================================================
# Menu: "=== Section ===" headers and "Label|function" items. Numbers follow the order here.
MENU_ITEMS=(
  "=== Information & Diagnostics ==="
  "Check App Status (JCMB/JCLW, components, Kerberos, AuthDB)|check_app_status"
  "Validate License (expiration, grace period)|validate_license"
  "Inspect Profiles (installed, or a file before deploying)|inspect_profiles"
  "Collect Logs (official, manual, live)|collect_logs"
  "Kerberos + Local Network diagnostics|kerberos_and_network"
  "=== Remediation ==="
  "Restart Jamf Connect Services|restart_services"
  "Clear Kerberos Tickets|clear_kerberos"
  "Reset Keychain Items|reset_keychain"
  "Force Password Prompt|force_password_prompt"
  "Fix Authorization Database|fix_authdb"
  "=== Configuration & Management ==="
  "Modify Login Window (enable/disable)|modify_login_window"
  "Privilege Elevation Control|privilege_elevation"
  "User Analysis (migration, mobile accounts, MDM)|user_analysis"
  "=== Resources ==="
  "Documentation & Resources|open_docs"
  "=== Advanced (use with caution) ==="
  "Update Jamf Connect|update_jamf_connect"
  "Uninstall Jamf Connect|uninstall_jamf_connect"
  "Exit|exit_script"
)

# 21.1 kerberos_and_network: run the Kerberos and Local Network checks. This is menu 5.
kerberos_and_network() { kerberos_troubleshooting; check_local_network; }

# 21.2 print_menu: show the menu and run the item the user picks.
print_menu() {
  local entry n=0 choice
  echo -e "${purple}Jamf Connect Troubleshooting v${SCRIPT_VERSION} ${yellow}[BETA]${nc}"
  echo
  [ "$DEBUG_MODE" -eq 1 ] && echo -e "${red}[DEBUG MODE: ON]${nc}"
  echo -e "${OS_STATUS_MSG}"
  echo
  for entry in "${MENU_ITEMS[@]}"; do
    case "$entry" in
      "=== "*) echo; echo -e "${cyan}${entry}${nc}" ;;
      *) n=$((n + 1)); printf "  %2d. %s\n" "$n" "${entry%%|*}" ;;
    esac
  done
  echo
  read -r -p "Select an option: " choice || { echo; exit 0; }  # Ctrl-D exits instead of looping
  echo
  n=0
  for entry in "${MENU_ITEMS[@]}"; do
    case "$entry" in "=== "*) continue ;; esac
    n=$((n + 1))
    if [ "$choice" = "$n" ]; then
      "${entry#*|}"
      return
    fi
  done
  echo -e "${red}Invalid option. Try again.${nc}"
  echo
}

# ============================================================================
# 22. Main
# ============================================================================
# Main loop
while true; do
  print_menu
done
