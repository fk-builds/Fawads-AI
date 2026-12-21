#!/usr/bin/env sh
# secret-scan.sh — scan a tree (or a built APK) for credentials BEFORE anything is committed.
# POSIX sh, no dependencies beyond find/grep/sed/xargs (all in Termux coreutils+grep).
# No network. Writes only the file given by --report.
#
#   sh scripts/secret-scan.sh [PATH] [--report FILE] [--apk FILE] [--quiet]
#
# Exit: 0 = clean, 1 = hard secret or forbidden filename found, 2 = usage/IO error.
# "hard"  = an unambiguous credential -> the commit must not happen.
# "review"= a secret-shaped assignment -> a human looks at it (often a false positive).

set -u
TARGET="."
REPORT=""
APK=""
QUIET=0
SHOW=6

while [ $# -gt 0 ]; do
  case "$1" in
    --report) REPORT="${2:-}"; shift 2 ;;
    --apk)    APK="${2:-}"; shift 2 ;;
    --quiet)  QUIET=1; shift ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    --*) echo "unknown option: $1" >&2; exit 2 ;;
    *) TARGET="$1"; shift ;;
  esac
done
[ -d "$TARGET" ] || { echo "not a directory: $TARGET" >&2; exit 2; }
TARGET="${TARGET%/}"; [ -n "$TARGET" ] || TARGET="."

# ------------------------------------------------------------------ patterns
HARD='AIza[0-9A-Za-z_-]{20,}'
HARD="${HARD}|sk-[A-Za-z0-9_-]{24,}"
HARD="${HARD}|gh[pours]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{16,}"
HARD="${HARD}|xox[baprs]-[A-Za-z0-9-]{10,}"
HARD="${HARD}|AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}"
HARD="${HARD}|-----BEGIN[[:space:]][-A-Z ]*PRIVATE KEY-----"
HARD="${HARD}|eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"
HARD="${HARD}|SG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}"
HARD="${HARD}|glpat-[A-Za-z0-9_-]{20,}"
HARD="${HARD}|ya29\.[0-9A-Za-z_-]{40,}"
HARD="${HARD}|//apisix|hooks\.slack\.com/services/T[A-Z0-9]{8,}"

SOFT='(api[_-]?key|apikey|access[_-]?token|auth[_-]?token|secret|passwd|password|client[_-]?secret|private[_-]?key)[[:space:]]*["'"'"']?[[:space:]]*[=:][[:space:]]*["'"'"']?[^[:space:],;<>"'"'"']{8,}'
SOFT="${SOFT}|(postgres|postgresql|mysql|mongodb\\+srv|mongodb|redis|amqp)://[^[:space:]\"']+:([^@/:[:space:]]){6,}@"

BADNAME='\.keystore$|\.jks$|\.p12$|\.pfx$|\.pem$|\.key$|\.pkcs12$|\.mobileprovision$'
BADNAME="${BADNAME}|(^|/)id_rsa$|(^|/)id_ed25519$|authorized_keys$"
BADNAME="${BADNAME}|(^|/)\.env([.^/]|$)|\.npmrc$|\.netrc$|\.pypirc$"
BADNAME="${BADNAME}|(^|/)local\.properties$|(^|/)keystore\.properties$"
BADNAME="${BADNAME}|google-services\.json$|GoogleService-Info\.plist$"
BADNAME="${BADNAME}|service-account.*\.json$|(^|/)credentials\.json$|client_secret.*\.json$"
BADNAME="${BADNAME}|(^|/)secrets?([.-/]|$)|tokens?\.json$|\.sqlite3?$|(^|/)\.ssh/|(^|/)\.aws/"

PRUNE='-name .git -prune -o -name build -prune -o -name .gradle -prune -o -name node_modules -prune -o'
PRUNE="${PRUNE} -name .venv -prune -o -name __pycache__ -prune -o -name dist -prune -o -name captures -prune -o"

# Scanner tooling and test fixtures legitimately contain secret-shaped strings. They are skipped and
# the skip is ALWAYS printed, so the exemption can never hide a real secret by accident.
is_exempt() {
  case "$1" in
    scripts/secret-scan.sh|*/scripts/secret-scan.sh) return 0 ;;
    scripts/p0-reconcile.sh|*/scripts/p0-reconcile.sh) return 0 ;;
    tests/fixtures/*|*/tests/fixtures/*) return 0 ;;
    *) return 1 ;;
  esac
}

line() { [ "$QUIET" -eq 1 ] || printf '%s\n' "$*"; }

ALL="$(eval "find \"$TARGET\" $PRUNE -type f -print" 2>/dev/null | sed "s#^$TARGET/##")"
EXEMPT_LIST=""; FILES_OK=""; SKIPPED=""
if [ -n "$ALL" ]; then
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if is_exempt "$f"; then
      SKIPPED="$SKIPPED
$f"
    else
      FILES_OK="$FILES_OK
$f"
    fi
  done <<EOF
$ALL
EOF
fi
FILES_OK="$(printf '%s\n' "$FILES_OK" | sed '/^$/d')"
SKIPPED="$(printf '%s\n' "$SKIPPED" | sed '/^$/d')"
TOTAL="$(printf '%s\n' "$FILES_OK" | sed '/^$/d' | wc -l | tr -d ' ')"

line "=================================================================="
line " secret-scan"
line "   target : $TARGET"
line "   files  : $TOTAL scanned$( [ -n "$SKIPPED" ] && printf ' (%d exempt)' "$(printf '%s\n' "$SKIPPED" | wc -l | tr -d ' ')" )"
line "   time   : $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
line "=================================================================="

[ -n "$SKIPPED" ] && printf '%s\n' "$SKIPPED" | sed 's/^/  EXEMPT (patterns by design) /'

# ---- [1] forbidden filenames
line ""
line "--- [1] files that must never be committed ---"
BAD=""
if [ -n "$FILES_OK" ]; then
  BAD="$(printf '%s\n' "$FILES_OK" | grep -Ei "$BADNAME" || true)"
fi
BAD_COUNT=0
if [ -n "$BAD" ]; then
  BAD_COUNT="$(printf '%s\n' "$BAD" | wc -l | tr -d ' ')"
  printf '%s\n' "$BAD" | sed 's/^/  BADFILE  /'
else
  line "  none"
fi

# ---- text-only file list (binaries skipped; APK handled by --apk)
TEXT=""
if [ -n "$FILES_OK" ]; then
  TEXT="$(printf '%s\n' "$FILES_OK" | grep -Ev '\.(jpg|jpeg|png|webp|gif|bmp|ico|jar|aar|zip|apk|aab|ap_|so|dex|ttf|otf|woff2?|mp3|ogg|wav|m4a|mp4|pdf|gz|xz|bz2|7z|bin|dat|pak|keystore|jks|pyc)$' || true)"
fi

# ---- [2] hard secrets
line ""
line "--- [2] hardcoded credentials in contents ---"
HARD_FILES=""
if [ -n "$TEXT" ]; then
  HARD_FILES="$(printf '%s\n' "$TEXT" | sed "s#^#$TARGET/#" | tr '\n' '\0' \
    | xargs -0 -n 32 grep -IlE "$HARD" 2>/dev/null | sed "s#^$TARGET/##" || true)"
fi
HARD_COUNT=0
if [ -n "$HARD_FILES" ]; then
  HARD_COUNT="$(printf '%s\n' "$HARD_FILES" | wc -l | tr -d ' ')"
  printf '%s\n' "$HARD_FILES" | while IFS= read -r f; do
    printf '  HARDCODE %s\n' "$f"
    grep -InE "$HARD" "$TARGET/$f" 2>/dev/null | head -n "$SHOW" \
      | sed -E 's/(AIza|sk-|ghp_|github_pat_|xox|AKIA|ASIA|glpat-|ya29\.|eyJ)[A-Za-z0-9_.-]{4,}/\1***REDACTED_IN_OUTPUT***/g; s/^/      line /' | cut -c1-170
  done
else
  line "  none"
fi

# ---- [3] review list
line ""
line "--- [3] review list: secret-shaped assignments (verify by eye) ---"
SOFT_HITS=""
if [ -n "$TEXT" ]; then
  SOFT_HITS="$(printf '%s\n' "$TEXT" | sed "s#^#$TARGET/#" | tr '\n' '\0' \
    | xargs -0 -n 32 grep -InE "$SOFT" 2>/dev/null | sed "s#^$TARGET/##" \
    | grep -viE 'REDACTED_BY_P0_RECONCILE|example|placeholder|your[-_ ]|change[-_]?me|xxxx|null|nullptr|BuildConfig|getenv|readEnv|prefs\.|KEY_API_KEY|api_key_name|apiKeyName|test|mock|dummy|fake|\.get\(|defaultValue' || true)"
fi
SOFT_COUNT=0
if [ -n "$SOFT_HITS" ]; then
  SOFT_COUNT="$(printf '%s\n' "$SOFT_HITS" | wc -l | tr -d ' ')"
  printf '%s\n' "$SOFT_HITS" | head -n 40 | cut -c1-170 | sed 's/^/  REVIEW   /'
  [ "$SOFT_COUNT" -gt 40 ] && line "  ... $((SOFT_COUNT - 40)) more (full list in --report)"
else
  line "  none"
fi

# ---- [4] optional APK
APK_HITS=""
if [ -n "$APK" ]; then
  line ""
  line "--- [4] built APK: $APK ---"
  if [ -f "$APK" ] && command -v unzip >/dev/null 2>&1; then
    APK_HITS="$(unzip -p "$APK" 'classes*.dex' 2>/dev/null | tr -cd '[:print:]\n' | grep -E "$HARD" | head -5 || true)"
    if [ -n "$APK_HITS" ]; then
      HARD_COUNT=$((HARD_COUNT + 1))
      printf '%s\n' "$APK_HITS" | cut -c1-90 | sed 's/^/  HARDCODE(apk) /'
    else
      line "  no credential pattern in dex strings"
    fi
  else
    line "  skipped (file missing or unzip unavailable — pkg install unzip)"
  fi
fi

# ---- verdict
RESULT=0
[ "$HARD_COUNT" -gt 0 ] && RESULT=1
[ "$BAD_COUNT" -gt 0 ] && RESULT=1
line ""
line "=================================================================="
line " RESULT: $( [ "$RESULT" -eq 0 ] && echo PASS || echo FAIL )"
line "   hard secrets  : $HARD_COUNT"
line "   bad filenames : $BAD_COUNT"
line "   review items  : $SOFT_COUNT"
line "   files scanned : $TOTAL"
line " $( [ "$RESULT" -eq 0 ] && echo 'No credential reached this scan output. Safe to review the file list.' \
     || echo 'DO NOT COMMIT. Remove every HARDCODE/BADFILE above, then re-run.' )"
line "=================================================================="

if [ -n "$REPORT" ]; then
  {
    echo "# secret scan report"
    echo "target:  $TARGET"
    echo "time:    $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    echo "result:  $( [ "$RESULT" -eq 0 ] && echo PASS || echo FAIL )"
    echo "counts:  hard=$HARD_COUNT badfiles=$BAD_COUNT review=$SOFT_COUNT scanned=$TOTAL"
    echo
    echo "## exempt paths (contain patterns by design)"
    [ -n "$SKIPPED" ] && printf '  %s\n' "$SKIPPED" || echo "  none"
    echo
    echo "## bad filenames"
    [ -n "$BAD" ] && printf '  %s\n' "$BAD" || echo "  none"
    echo
    echo "## files with hard secrets"
    [ -n "$HARD_FILES" ] && printf '  %s\n' "$HARD_FILES" || echo "  none"
    echo
    echo "## review list (up to 200)"
    [ -n "$SOFT_HITS" ] && printf '%s\n' "$SOFT_HITS" | head -200 || echo "  none"
    echo
    echo "## apk hits"
    [ -n "$APK_HITS" ] && printf '%s\n' "$APK_HITS" | cut -c1-120 || echo "  n/a"
  } > "$REPORT" 2>/dev/null && line "report written: $REPORT"
fi
exit "$RESULT"
