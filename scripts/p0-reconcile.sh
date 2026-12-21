#!/usr/bin/env sh
# p0-reconcile.sh — get the phone's working project into git WITHOUT leaking secrets and WITHOUT
# touching the original tree. Designed for Termux; POSIX sh; no network except the final push.
#
#   sh scripts/p0-reconcile.sh <command> [src-dir]
#
#   inspect   read-only: what exists, is there a .git, is a secret in history, sizes
#   backup    tar.gz the UNMODIFIED working tree into ~/p0-backups (local only)
#   stage     copy into ~/p0-staging with build outputs / secrets / binaries excluded
#   scrub     remove hardcoded credentials FROM THE STAGING COPY ONLY, log what was removed
#   scan      run scripts/secret-scan.sh on the staging copy
#   review    write MANIFEST.txt (path + sha256 + size) so the exact commit content is reviewable
#   init      git init in staging (fresh, orphan history — the phone's .git is never carried)
#   push      commit and push branch phone-sync to origin (refuses unless scan passed + review shown)
#   gate      print the evidence block to paste back for the approval gate
#
# Guarantees: SRC is never modified by this script. No `git add -A` on SRC. History is fresh, so a
# previously committed secret cannot ride along. Push targets one branch only.

set -u
SRC_DEFAULT="$HOME/Fawads-AI"
STAGE="${P0_STAGE:-$HOME/p0-staging}"
BACKUPS="${P0_BACKUPS:-$HOME/p0-backups}"
WORK="${P0_WORK:-$HOME/p0-sync}"
REPO_URL_DEFAULT="https://github.com/fk-builds/Fawads-AI.git"
BRANCH_PUSH="${P0_BRANCH:-phone-sync}"
SRC="${SRC_DEFAULT}"

CMD="${1:-}"; shift 2>/dev/null || true
case "${1:-}" in
  -h|--help|"") ;;
  *) SRC="$1" ;;
esac

mkdir -p "$WORK" "$BACKUPS" 2>/dev/null
LOG="$WORK/sync.log"
say() { printf '%s\n' "$*"; printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >> "$LOG"; }
verify() { printf '   VERIFY  %s\n' "$*"; printf 'VERIFY %s\n' "$*" >> "$LOG"; }
fail() { say "ABORT: $*"; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
sha() { if have sha256sum; then sha256sum "$1" | cut -c1-64; else shasum -a 256 "$1" | cut -c1-64; fi; }

# Paths that must never enter git. GNU tar matches --exclude patterns against any path component,
# so bare names work at any depth.
EXCLUDES="--exclude=.git --exclude=build --exclude=.gradle --exclude=.cxx --exclude=.externalNativeBuild
--exclude=*.apk --exclude=*.aab --exclude=*.ap_ --exclude=local.properties --exclude=keystore.properties
--exclude=*.keystore --exclude=*.jks --exclude=*.p12 --exclude=*.pfx --exclude=*.pem --exclude=*.key
--exclude=.env --exclude=.env.local --exclude=secrets --exclude=secrets.local.toml --exclude=*.db
--exclude=*.sqlite --exclude=*.log --exclude=*.hprof --exclude=__pycache__ --exclude=.venv
--exclude=node_modules --exclude=dist --exclude=.idea --exclude=.vscode --exclude=captures
--exclude=google-services.json --exclude=reports --exclude=service-account*.json"

# ------------------------------------------------------------------ helpers
count_files() { find "$1" -type f 2>/dev/null | wc -l | tr -d ' '; }

src_inventory() {
  # path + content hash of every file in a tree (git internals excluded)
  ( cd "$1" 2>/dev/null && find . -type f -not -path './.git/*' -print0 2>/dev/null \
      | sort -z | xargs -0 -n 24 sha256sum 2>/dev/null | sed 's#^#  #' )
}
du_h() { du -sh "$1" 2>/dev/null | cut -f1; }
free_h() { df -Ph "$HOME" 2>/dev/null | awk 'NR==2{print $4}'; }

secret_grep() {
  # Tooling files contain these patterns BY DESIGN (they are the scanner) — never scrub them.
  grep -rInE 'AIza[0-9A-Za-z_-]{20,}|sk-[A-Za-z0-9_-]{16,}|ghp_[A-Za-z0-9]{16,}|github_pat_|xox[baprs]-|AKIA[0-9A-Z]{16}|-----BEGIN .*PRIVATE KEY-----|eyJhbGciOi' "$1" \
    --exclude-dir=.git --exclude-dir=build --exclude-dir=.gradle --exclude-dir=fixtures \
    --exclude=secret-scan.sh --exclude=p0-reconcile.sh 2>/dev/null
}

# ------------------------------------------------------------------ commands
cmd_inspect() {
  say "=== inspect (read-only, nothing is changed) ==="
  [ -d "$SRC" ] || fail "project dir not found: $SRC"
  verify "source dir            : $SRC"
  verify "files in working tree : $(count_files "$SRC")"
  verify "size                  : $(du_h "$SRC")"
  verify "free space in \$HOME  : $(free_h)"

  if [ -e "$SRC/.git" ]; then
    say ""
    say "!! $SRC/.git EXISTS — this project already has a git repository."
    verify "current branch  : $(git -C "$SRC" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
    verify "HEAD commit     : $(git -C "$SRC" rev-parse --short HEAD 2>/dev/null || echo '?')"
    verify "commit count    : $(git -C "$SRC" rev-list --count --all 2>/dev/null || echo '?')"
    verify "remotes         : $(git -C "$SRC" remote -v 2>/dev/null | awk '{print $1" "$2}' | sort -u | tr '\n' ' ')"
    say ""
    HIT="$(git -C "$SRC" log --all --oneline -S 'AIzaSy' 2>/dev/null | head -5)"
    if [ -n "$HIT" ]; then
      say "!! LOCAL GIT HISTORY CONTAINS the key string — that history must NEVER be pushed:"
      printf '%s\n' "$HIT" | sed 's/^/   /'
    else
      verify "local history   : no commit contains 'AIzaSy' (checked with git log -S)"
    fi
    say ""
    say "   -> This script will NOT reuse that repo. It stages a clean copy with fresh history."
  else
    verify "local .git        : none (this tree is not a repo yet)"
  fi

  say ""
  say "--- secrets present in the working tree (as expected — this is why we stage) ---"
  SH="$(secret_grep "$SRC" | cut -c1-150 | head -20)"
  if [ -n "$SH" ]; then printf '%s\n' "$SH" | sed -E 's/(AIza|sk-|ghp_|github_pat_|xox|AKIA|ASIA|eyJ)[A-Za-z0-9_.-]{4,}/\1***VALUE_HIDDEN***/g' | sed 's/^/   /'; verify "hardcoded secret hits: $(printf '%s\n' "$SH" | wc -l | tr -d ' ') (secret values hidden in this output on purpose)"
  else verify "hardcoded secret hits: 0"; fi

  say ""
  say "--- files that must stay out of git ---"
  BADF="$(find "$SRC" -type f \( -name '*.keystore' -o -name '*.jks' -o -name 'local.properties' \
          -o -name 'keystore.properties' -o -name 'google-services.json' -o -name '.env*' \
          -o -name '*.apk' -o -name '*.aab' -o -name '*.db' -o -name '*.sqlite' \
          -o -name '*serviceaccount*.json' -o -name 'config.toml' -path '*supabase*' \) 2>/dev/null | head -30)"
  [ -n "$BADF" ] && printf '%s\n' "$BADF" | sed "s#^$SRC/#   #" || say "   none"

  say ""
  say "--- biggest 8 files ---"
  find "$SRC" -type f -size +2M -exec du -h {} + 2>/dev/null | sort -rh | head -8 | sed "s#$SRC/##"
  INV="$WORK/src-inventory.txt"
  src_inventory "$SRC" > "$INV" 2>/dev/null
  say ""
  verify "baseline inventory   : $INV ($(wc -l < "$INV" | tr -d ' ') hashes — used later by 'intact')"

  say ""
  say "Order: backup -> stage -> scrub -> scan -> review -> init -> push -> intact -> gate"
}

cmd_backup() {
  [ -d "$SRC" ] || fail "project dir not found: $SRC"
  STAMP="$(date -u +%Y%m%d-%H%M%S)"
  OUT="$BACKUPS/fawads-working-tree-$STAMP.tar.gz"
  say "=== backup (whole tree, UNMODIFIED, includes the API key — keep it LOCAL) ==="
  have tar || fail "tar not found (pkg install tar)"
  tar -C "$(dirname "$SRC")" -czf "$OUT" "$(basename "$SRC")" 2>>"$LOG" \
    || fail "tar failed — see $LOG"
  [ -s "$OUT" ] || fail "backup file is empty"
  verify "backup file   : $OUT"
  verify "backup size   : $(du_h "$OUT")"
  verify "backup sha256 : $(sha "$OUT")"
  verify "files inside  : $(tar -tzf "$OUT" 2>/dev/null | wc -l | tr -d ' ')"
  chmod 600 "$OUT" 2>/dev/null
  say ""
  say "This archive holds a live API key. Do not upload it to GitHub. Storing it on your own"
  say "encrypted device/Drive folder is fine; then rotate the key anyway."
  say "RESTORE with: tar -xzf $OUT -C /somewhere-empty"
}

cmd_stage() {
  [ -d "$SRC" ] || fail "project dir not found: $SRC"
  say "=== stage: clean copy in $STAGE (original untouched) ==="
  rm -rf "$STAGE" 2>/dev/null
  mkdir -p "$STAGE" || fail "cannot create $STAGE"
  # shellcheck disable=SC2086
  tar -C "$SRC" -cf - $EXCLUDES . 2>>"$LOG" | tar -C "$STAGE" -xf - 2>>"$LOG" || fail "copy failed — see $LOG"
  SRC_N=$(count_files "$SRC"); ST_N=$(count_files "$STAGE")
  verify "staged files  : $ST_N (source had $SRC_N; difference = excluded build/binary/secret paths)"
  verify "staged size   : $(du_h "$STAGE")"
  if [ -e "$STAGE/.git" ]; then fail ".git leaked into the staging copy - refusing to continue"; else verify ".git copied?  : no (fresh history guaranteed)"; fi
  if [ -e "$STAGE/local.properties" ]; then verify "local.properties: PRESENT (should have been excluded)"; else verify "local.properties: excluded"; fi
  if find "$STAGE" -name '*.keystore' -o -name '*.jks' -o -name '*.apk' 2>/dev/null | grep -q .; then
    verify "binaries in staging: PRESENT - check 'review' output"
  else
    verify "binaries in staging: none (no .keystore/.jks/.apk)"
  fi
  if [ ! -f "$STAGE/.gitignore" ]; then
    printf 'build/\n.gradle/\n*.cxx/\nlocal.properties\nkeystore.properties\n*.keystore\n*.jks\n*.apk\n*.aab\n*.log\n*.db\n*.sqlite\n.venv/\n__pycache__/\nnode_modules/\ndist/\n.idea/\n.cxx/\n*.env\n' > "$STAGE/.gitignore"
    verify "wrote a default .gitignore (no such file in your project)"
  else
    verify ".gitignore already exists in your project — left as is"
  fi
  say ""
  say "--- top-level entries in the staging copy ---"
  ls -1 "$STAGE" | sed 's/^/   /'
  say ""
  say "--- directories that exist (sanity: your modules must be here) ---"
  ( cd "$STAGE" && find . -maxdepth 1 -type d | sort | sed 's/^/   /' )
}

cmd_scrub() {
  [ -d "$STAGE" ] || fail "no staging copy — run 'stage' first"
  say "=== scrub: strip hardcoded credentials FROM THE STAGING COPY ONLY ==="
  REP="$WORK/scrub-report.txt"; : > "$REP"
  HITS="$(secret_grep "$STAGE" || true)"
  if [ -z "$HITS" ]; then verify "no hardcoded secret pattern found — nothing to scrub"; return 0; fi
  printf '%s\n' "$HITS" | cut -c1-140 | sed -E 's/(AIza|sk-|ghp_|github_pat_|xox|AKIA|ASIA|eyJ)[A-Za-z0-9_.-]{4,}/\1***VALUE_HIDDEN***/g' | sed 's/^/   BEFORE  /'
  # Replace the secret text with an empty string literal or a blank token, file by file.
  FILES="$(printf '%s\n' "$HITS" | cut -d: -f1 | sort -u)"
  for f in $FILES; do
    rel="${f#"$STAGE"/}"
    n="$(printf '%s\n' "$HITS" | grep -c "^$f:")"
    sed -E 's/AIza[0-9A-Za-z_-]{20,}/REDACTED_BY_P0_RECONCILE/g;
            s/sk-[A-Za-z0-9_-]{16,}/REDACTED_BY_P0_RECONCILE/g;
            s/ghp_[A-Za-z0-9]{16,}/REDACTED_BY_P0_RECONCILE/g;
            s/AKIA[0-9A-Z]{16}/REDACTED_BY_P0_RECONCILE/g' "$f" > "$f.new" 2>/dev/null || fail "sed failed on $rel"
    mv "$f.new" "$f"
    # Never write the secret into the report — only its hash and location.
    printf '%s\n' "$HITS" | grep "^$f:" | while IFS=: read -r fp ln rest; do
      printf 'file=%s line=%s sha256_of_line=%s\n' "$rel" "$ln" "$(printf '%s' "$rest" | (sha256sum 2>/dev/null || shasum -a 256) | cut -c1-16)"
    done >> "$REP"
    verify "scrubbed $rel ($n occurrence(s)) — original value NOT written to any report"
  done
  VERIFY_AFTER="$(secret_grep "$STAGE" || true)"
  if [ -n "$VERIFY_AFTER" ]; then
    printf '%s\n' "$VERIFY_AFTER" | cut -c1-120 | sed -E 's/(AIza|sk-|ghp_|AKIA|eyJ)[A-Za-z0-9_.-]{4,}/\1***VALUE_HIDDEN***/g' | sed 's/^/   STILL-THERE  /'
    fail "secrets remain in the staging copy"
  fi
  verify "post-scrub scan : clean"
  verify "report          : $REP"
  say ""
  say "Consequence you must accept: the staging copy builds and runs, but voice needs a key again."
  say "Put the new (rotated) key into the app's Settings screen on the phone. Never into a file that"
  say "git can see, and never into chat."
}

cmd_scan() {
  [ -d "$STAGE" ] || fail "no staging copy — run 'stage' first"
  SCANNER="$SRC/scripts/secret-scan.sh"
  [ -f "$SCANNER" ] || SCANNER="$(dirname "$0")/secret-scan.sh"
  [ -f "$SCANNER" ] || fail "secret-scan.sh not found next to this script or in $SRC/scripts"
  say "=== scan: full secret scan of the staging copy ==="
  sh "$SCANNER" "$STAGE" --report "$WORK/secret-scan.txt"
  R=$?
  verify "secret-scan exit code: $R ($( [ "$R" -eq 0 ] && echo PASS || echo FAIL ))"
  verify "report file          : $WORK/secret-scan.txt"
  [ "$R" -eq 0 ] || fail "scan FAILED — fix the listed files before review/push"
  say "PASS — safe to review and push."
}

cmd_review() {
  [ -d "$STAGE" ] || fail "no staging copy — run 'stage' first"
  say "=== review: exact content that would be committed ==="
  M="$WORK/MANIFEST.txt"
  ( cd "$STAGE" && find . -type f -print | sed 's#^\./##' | sort | while IFS= read -r f; do
      printf '%s  %s  %s\n' "$(sha "$STAGE/$f" | cut -c1-16)" "$(wc -c < "$STAGE/$f" | tr -d ' ')" "$f"
    done ) > "$M"
  N=$(wc -l < "$M" | tr -d ' ')
  verify "manifest entries : $N"
  verify "manifest file    : $M"
  say ""
  say "--- by extension ---"
  awk '{print $NF}' "$M" | awk -F. 'NF>1{print "."$NF} NF==1{print "(none)"}' | sort | uniq -c | sort -rn | head -18 | sed 's/^/   /'
  say ""
  say "--- largest 10 entries ---"
  sort -k2 -rn "$M" | head -10 | sed 's/^/   /'
  say ""
  say "--- any suspicious name in the manifest? ---"
  BADN="$(grep -Ei 'keystore|\.jks|local\.properties|google-services|\.env|secret|token|\.apk$|\.db$|credentials|serviceaccount' "$M" | grep -vE 'scripts/(secret-scan|p0-reconcile)\.sh' | head -10 || true)"
  [ -n "$BADN" ] && printf '%s\n' "$BADN" | sed 's/^/   CHECK  /' || verify "suspicious names: none"
  say ""
  say "Read $M (or: sed -n '1,80p' $WORK/MANIFEST.txt) and confirm every path should be public."
  say "Your GitHub repo is PUBLIC — assume the whole world reads this list."
}

cmd_init() {
  [ -d "$STAGE" ] || fail "no staging copy — run 'stage' first"
  [ -e "$STAGE/.git" ] && fail "staging already has .git — refusing to reuse history"
  have git || fail "git not found (pkg install git)"
  say "=== init: fresh orphan repo in the staging copy ==="
  git -C "$STAGE" init -q 2>>"$LOG" || fail "git init failed"
  git -C "$STAGE" symbolic-ref HEAD "refs/heads/$BRANCH_PUSH" 2>/dev/null || \
    git -C "$STAGE" checkout -q -b "$BRANCH_PUSH" 2>>"$LOG"
  [ -f "$STAGE/.gitignore" ] || say "NOTE: no .gitignore in staging (run 'stage' first)"
  git -C "$STAGE" add -A 2>>"$LOG" || fail "git add failed"
  CACHED=$(git -C "$STAGE" diff --cached --name-only | wc -l | tr -d ' ')
  MANIFEST_N=$( [ -f "$WORK/MANIFEST.txt" ] && wc -l < "$WORK/MANIFEST.txt" | tr -d ' ' || echo 0 )
  verify "branch (fresh)     : $BRANCH_PUSH"
  verify "staged for commit  : $CACHED files"
  verify "manifest said      : $MANIFEST_N files"
  [ "$MANIFEST_N" -eq 0 ] || [ "$CACHED" -eq "$MANIFEST_N" ] || \
    say "NOTE: count differs from MANIFEST ($CACHED vs $MANIFEST_N) — .gitignore excluded extras. Re-run 'review' if you want the lists identical."
  say ""
  say "--- what git will commit (first 40, sorted) ---"
  git -C "$STAGE" diff --cached --name-only | sort | head -40 | sed 's/^/   /'
}

cmd_push() {
  [ -d "$STAGE/.git" ] || fail "run 'init' first"
  say "=== pre-push gates ==="
  SCANLINE="$(grep -m1 '^result:' "$WORK/secret-scan.txt" 2>/dev/null || echo 'result: MISSING')"
  verify "scan report line   : $SCANLINE"
  case "$SCANLINE" in *PASS*) ;; *) fail "secret scan is not PASS — run 'scan' and fix hits" ;; esac
  git -C "$STAGE" diff --cached -U0 2>/dev/null | grep -E '^\+' | \
    grep -qE 'AIza[0-9A-Za-z_-]{20,}|sk-[A-Za-z0-9_-]{16,}|ghp_[A-Za-z0-9]{16,}' && \
    fail "a secret is still in the staged diff"
  verify "staged diff        : no secret pattern in added lines"
  [ -f "$WORK/MANIFEST.txt" ] || fail "run 'review' first — you must see the exact file list"
  verify "manifest reviewed  : $(wc -l < "$WORK/MANIFEST.txt" | tr -d ' ') files"

  say ""
  say "=== commit + push (branch '$BRANCH_PUSH' only) ==="
  git -C "$STAGE" -c user.name="${GIT_AUTHOR_NAME:-Fawad (phone sync)}" \
              -c user.email="${GIT_AUTHOR_EMAIL:-phone-sync@users.noreply.github.com}" \
              commit -q -m "sync: phone working project (secrets removed) — reconciliation source for Phase 0

Snapshot of the Android project as it exists on the device. No credentials included.
The device copy remains the working source of truth until the two trees are merged." 2>>"$LOG" \
    || fail "git commit failed — see $LOG"
  verify "new commit         : $(git -C "$STAGE" rev-parse --short HEAD)"
  verify "single commit total: $(git -C "$STAGE" rev-list --count HEAD) (orphan — no old history)"
  REMOTE="$(git -C "$STAGE" remote get-url origin 2>/dev/null || echo '')"
  if [ -z "$REMOTE" ]; then
    git -C "$STAGE" remote add origin "$REPO_URL_DEFAULT" 2>>"$LOG"
    REMOTE="$REPO_URL_DEFAULT"
  fi
  verify "remote origin      : $REMOTE"
  say ""
  say "Pushing needs write access. Use a fine-grained token (only this repo, Contents: Read/Write):"
  say "  export GIT_ASKPASS=/dev/null"
  say "  git -C $STAGE push --force-with-lease=false origin $BRANCH_PUSH"
  say "or run:  sh $0 push-now"
  if [ "${P0_DOPUSH:-0}" = "1" ]; then
    git -C "$STAGE" push -u origin "$BRANCH_PUSH" 2>>"$LOG" || fail "push failed — see $LOG"
    verify "remote branch sha  : $(git ls-remote origin "$BRANCH_PUSH" 2>/dev/null | cut -c1-40)"
    say "PUSHED. Now run 'gate' and paste the block back to the agent."
  else
    say "(not pushed yet — add P0_DOPUSH=1 to actually push)"
  fi
}

cmd_pushnow() { P0_DOPUSH=1 cmd_push; }

cmd_intact() {
  [ -d "$SRC" ] || fail "project dir not found: $SRC"
  [ -f "$WORK/src-inventory.txt" ] || fail "no baseline inventory — run 'inspect' first"
  say "=== intact: is the original working project untouched by all of this? ==="
  NOW="$WORK/src-inventory-now.txt"
  src_inventory "$SRC" > "$NOW"
  DIF="$(diff "$WORK/src-inventory.txt" "$NOW" 2>/dev/null | grep -c '^[<>]' || true)"
  verify "files in source now  : $(count_files "$SRC") (baseline $(wc -l < "$WORK/src-inventory.txt" | tr -d ' '))"
  verify "content differences  : $DIF"
  if [ "$DIF" = "0" ]; then
    say "PROOF: every file in your working project is byte-identical to the pre-sync baseline."
    say "Nothing in $SRC was modified, moved or deleted by backup/stage/scrub/scan/init/push."
  else
    say "!! differences vs baseline — inspect them before continuing:"
    diff "$WORK/src-inventory.txt" "$NOW" | head -10 | sed 's/^/   /'
    fail "source tree changed during sync - investigate"
  fi
}

cmd_gate() {
  say "=== gate evidence (paste this whole block back) ==="
  echo "PASTE_START"
  echo "date_utc: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  echo "src_dir: $SRC"
  echo "src_files: $(count_files "$SRC")   src_size: $(du_h "$SRC")"
  echo "backup_sha256: $(sha "$(ls -t "$BACKUPS"/fawads-working-tree-*.tar.gz 2>/dev/null | head -1)" 2>/dev/null || echo none)"
  if [ -d "$STAGE/.git" ]; then
    echo "branch: $(git -C "$STAGE" symbolic-ref --short HEAD 2>/dev/null || echo 'unknown')"
    echo "commit: $(git -C "$STAGE" rev-parse --verify -q HEAD 2>/dev/null || echo 'NOT COMMITTED YET (run push)')"
    echo "commit_count: $(git -C "$STAGE" rev-list --count HEAD 2>/dev/null || echo 0)"
  else
    echo "branch: not initialised (run 'init')"
    echo "commit: none"
    echo "commit_count: 0"
  fi
  echo "files_committed: $(git -C "$STAGE" ls-files 2>/dev/null | wc -l | tr -d ' ')"
  echo "remote_pushed_sha: $(git ls-remote origin "$BRANCH_PUSH" 2>/dev/null | cut -f1 || echo 'not pushed')"
  echo "src_files_now: $(count_files "$SRC")  baseline: $(wc -l < "$WORK/src-inventory.txt" 2>/dev/null | tr -d ' ')"
  TMPINV="$WORK/src-inventory-check.txt"; src_inventory "$SRC" > "$TMPINV" 2>/dev/null
  echo "src_content_diff_vs_baseline: $(diff "$WORK/src-inventory.txt" "$TMPINV" 2>/dev/null | grep -c '^[<>]')"
  echo "secrets_still_in_src(never committed): $(secret_grep "$SRC" | wc -l | tr -d ' ')"
  echo "--- committed file list (what GitHub received) ---"
  git -C "$STAGE" ls-files 2>/dev/null | head -200
  echo "--- secret scan ---"
  sed -n '/RESULT/,/=====/p' "$WORK/secret-scan.txt" 2>/dev/null | head -12 || echo "no scan report"
  echo "--- project structure (depth 2) ---"
  ( cd "$STAGE" 2>/dev/null && find . -maxdepth 2 -not -path './.git*' | sort | sed 's#^\./##' | head -80 )
  echo "PASTE_END"
}

case "$CMD" in
  inspect) cmd_inspect ;;
  backup)  cmd_backup ;;
  stage)   cmd_stage ;;
  scrub)   cmd_scrub ;;
  scan)    cmd_scan ;;
  review)  cmd_review ;;
  init)    cmd_init ;;
  push)    cmd_push ;;
  push-now) cmd_pushnow ;;
  intact)  cmd_intact ;;
  gate)    cmd_gate ;;
  *) sed -n '2,26p' "$0"; exit 2 ;;
esac
