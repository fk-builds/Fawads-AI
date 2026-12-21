# PHONE-SYNC — safe reconciliation of the phone project before Phase 0

Goal: get the working Android project from your phone into git **without** publishing any key or
credential, **without** modifying or overwriting the phone project, and with **evidence** at every
step instead of assumptions.

Written after the safety review of 2026-10-16. The earlier one-liner I suggested
(`git init && git add -A && git push`) is **withdrawn** — it would have pushed the hardcoded Gemini
key, `local.properties`, `keystore.properties`, the keystore itself and the built APKs, and if your
phone folder already has a `.git`, it would have pushed that history too (history is permanent —
even deleting the branch later does not remove a committed secret from a public repo).

Tooling: `scripts/secret-scan.sh` + `scripts/p0-reconcile.sh` (both verified in this session against
a synthetic project containing a fabricated key, a fake keystore, an APK and a poisoned git history).

---

## Rules these steps enforce

| Your requirement | How it is enforced |
|---|---|
| Key removed before any push | `scrub` rewrites the staged copy, then a **post-scrub grep must return zero hits** or the script aborts |
| Secrets/config/local files excluded | `stage` copies with 30+ tar excludes (`.git`, `build`, `.gradle`, `*.apk/aab`, `local.properties`, `keystore.properties`, `*.keystore/jks/pem/p12/key`, `.env*`, `*.db/sqlite`, `google-services.json`, `service-account*.json`, `*.log`) |
| Complete secret scan | `scripts/secret-scan.sh`: dangerous filenames + 11 hard credential patterns + a human review list; **exit 1 = no commit allowed**; `--apk` also greps the built APK's dex strings |
| Existing git history / remotes checked | `inspect` prints branch, HEAD, commit count, `remote -v`, and runs `git log --all -S 'AIzaSy'` — if the key is in local history, it says so and **that repo is abandoned** (staging starts a fresh orphan repo) |
| Exact files reviewed | `review` writes `MANIFEST.txt` (sha256 + size + path for every file) and prints the suspicious-name list; `init` then compares `git diff --cached` count against it |
| Original project intact | the phone tree is **never written to**; `intact` re-hashes every file and diffs against the baseline captured by `inspect` — it must print `content differences : 0` |
| No overwrite of the GitHub version | push targets **one branch only** (`phone-sync`). `main` and `arena/65b52796-fawads-ai` are untouched; I merge afterwards, and the phone's files win unless we agree otherwise |
| Verification, not assumption | every step prints `VERIFY` lines; `gate` prints a block to paste back; I then confirm the same facts **from GitHub's side** |

---

## Before you start: rotate the key

Do this first, from a browser: **Google AI Studio → API keys → delete/regenerate** the key that starts
with `AIzaSyA9M`. Then the value that is sitting in `MainActivity.kt` is worthless — no leak, no
recovery problem. Put the **new** key only into the app's Settings screen later. Never paste a key
into chat, into a file that git can see, or into a commit message.

## Procedure (copy each block, run, read the VERIFY lines, then continue)

```bash
# 0 — get the two scripts onto the phone (read-only sparse clone; VERIFIED to work with git)
cd ~ && rm -rf p0tools
git clone -q --depth 1 -b arena/65b52796-fawads-ai --no-checkout https://github.com/fk-builds/Fawads-AI.git p0tools
cd p0tools && git checkout -q arena/65b52796-fawads-ai -- scripts/secret-scan.sh scripts/p0-reconcile.sh
cp scripts/*.sh ~/ && cd ~ && rm -rf p0tools
sh -n ~/secret-scan.sh && sh -n ~/p0-reconcile.sh && echo "SCRIPTS PARSE OK"
sha256sum ~/secret-scan.sh ~/p0-reconcile.sh
```
Expected hashes (from commit `77bacd2`):
```
b8bff528171b18d4736289bcfb1218ba9a60d7528391ddd68187a334b53d5fbd  secret-scan.sh
f2e7d8dc9a4c23ccf3b68a4ce5d6b8aa4eb7f49b4e7990b07eea899f5119c3e3  p0-reconcile.sh
```
If the hashes differ, do not run them — paste `git -C ~/p0tools log --oneline -1` back to me.
(Alternative, not verified from my side: `curl -fL -o ~/secret-scan.sh
https://raw.githubusercontent.com/fk-builds/Fawads-AI/77bacd2694d90dece540dce1a144269d64c6f50f/scripts/secret-scan.sh`
— my sandbox cannot reach raw.githubusercontent.com, so I could not test that URL; the clone path above
I did test.)

```bash
# 1 — INSPECT: read-only. Prints tree size, existing .git, branch/HEAD/remotes,
#     whether the key is in local history, secret hits (values hidden), excluded-file list.
sh ~/p0-reconcile.sh inspect ~/Fawads-AI
```

```bash
# 2 — BACKUP: tar.gz of the UNMODIFIED tree into ~/p0-backups (chmod 600), with sha256.
#     This is your recovery point. Keep it on the phone / your own encrypted Drive. Never on GitHub.
sh ~/p0-reconcile.sh backup ~/Fawads-AI
```

```bash
# 3 — STAGE: clean copy in ~/p0-staging (build outputs, binaries, secrets excluded, .git never copied)
# 4 — SCRUB: replaces credential literals in the STAGING COPY ONLY, logs file+line+hash (not the value)
sh ~/p0-reconcile.sh stage ~/Fawads-AI
sh ~/p0-reconcile.sh scrub ~/Fawads-AI
```

```bash
# 5 — SCAN: must end with RESULT: PASS. If FAIL, stop and send me the report lines.
sh ~/p0-reconcile.sh scan ~/Fawads-AI ; echo "scan exit=$?"
```

```bash
# 6 — REVIEW: the exact list of files that would become public. Read it.
sh ~/p0-reconcile.sh review ~/Fawads-AI
sed -n '1,120p' ~/p0-sync/MANIFEST.txt      # full manifest
```

```bash
# 7 — INIT: fresh orphan repo on branch phone-sync; compares staged count with the manifest
sh ~/p0-reconcile.sh init ~/Fawads-AI
```

```bash
# 8 — PUSH: refuses unless the scan report says PASS and the staged diff has no secret pattern.
#     Uses a fine-grained token restricted to THIS repo (Contents: Read/Write) — never a broad token.
#     It is public-repo-safe: only the branch 'phone-sync' is created.
sh ~/p0-reconcile.sh push ~/Fawads-AI                     # commits, does NOT push yet
P0_DOPUSH=1 sh ~/p0-reconcile.sh push ~/Fawads-AI         # the actual push
```

```bash
# 9 — INTACT + GATE: proof your project was not modified, and the evidence block for me.
sh ~/p0-reconcile.sh intact ~/Fawads-AI        # must print: content differences : 0
sh ~/p0-reconcile.sh gate ~/Fawads-AI          # paste PASTE_START..PASTE_END back to me
```

**Stop conditions.** Do not continue if: `inspect` shows the key inside local git history *and* you
want to keep that history (it can't be pushed — a fresh orphan commit is the only safe path);
`scan` prints `FAIL`; `intact` prints any content difference; `push` aborts at a gate.

---

## Option B — no GitHub at all for the transfer (use if you prefer)

The same staging rules, but you hand me the scrubbed copy privately and **I** do the git work, so you
never need a token and nothing is pushed until you approve the diff:

```bash
tar -C ~/p0-staging -czf ~/fawads-phone-scrubbed.tar.gz .
sha256sum ~/fawads-phone-scrubbed.tar.gz
```
Then upload `~/fawads-phone-scrubbed.tar.gz` to your **Google Drive** (I have Drive access in this
session), and tell me the file name. I will download it, run the scanner over it myself, diff it
against the repo, and land it on `phone-sync`.

Be aware what this trades: the archive contains no credentials (already scrubbed) but it does contain
your source, and it sits in your Drive while I read it. Option A puts it in GitHub (public repo!) on
the `phone-sync` branch — since the repo is public, **assume anyone can read those files**, which is
exactly why the scan is a hard gate. If you want the code to be non-public, say so and we make the
repo private first (GitHub free accounts can) — that is a one-click change on your side.

---

## What I will show you after the sync (the approval gate, item 5)

1. **Branch + commit** — `git ls-remote origin phone-sync` (SHA from GitHub, not from you), plus the
   commit's tree hash and file count.
2. **Complete project structure** — `git ls-tree -r --name-only` of the pushed branch, and the module
   list (`app/`, `voice/`, `tts/`, `scripts/`, …) with per-directory file counts.
3. **Secret scan results** — my own run of `secret-scan.sh` over the fetched branch (independent of
   your phone's report), plus `git log --all -S 'AIzaSy'` proving the pushed history is clean.
4. **Differences phone vs GitHub** — a real diff summary: files only on the phone, files only in git,
   files changed on both sides, and my `7ed3ded` compile fixes re-checked against *your* versions of
   those 8 files (some may already be fixed locally in a different way).
5. **Confirmation the original is intact** — your `intact` output (`content differences : 0`) + the
   backup sha256, so you hold a byte-identical recovery point.

Only after you have seen all five do I ask to create the `fawads-ai` Supabase project, and only after
that approval do I begin Phase 0 implementation.

---

## Do not

- Do not run `git add -A` / `git commit -a` inside `~/Fawads-AI` (the live tree) — staging exists for that.
- Do not push the phone's existing `.git` if `inspect` reports the key in its history.
- Do not commit `local.properties`, `keystore.properties`, `*.keystore`/`*.jks`, APKs, `*.db`,
  `google-services.json`, any `.env`, or Supabase service keys.
- Do not paste the Gemini key into chat "so you can set it up" — Settings screen only.
- Do not delete the backup until the merged tree builds an installable APK on your phone.
- Do not create the Supabase project yet.
