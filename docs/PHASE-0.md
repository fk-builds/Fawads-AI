# Phase 0 — Architecture validation, protocol, repo, migrations, pairing, tests

Status: **DRAFT v2 — incorporates the 5 conditional-approval clarifications + 3 mandatory technical
clarifications. Awaiting final go.** Project: *Fawad's AI — Your Personal AI Assistant*.

Everything here is additive. **Zero Android source files are modified in Phase 0** (approval #4, and
the user's "do not overwrite existing working Android code").

---

## 0. What verification already did (this turn, real tool calls)

| Check | Method | Result |
|---|---|---|
| Supabase connector authenticated | `list_projects` | ✅ works. Org `vercel_icfg_JBd7sSzZxdKNe3UsCWXpMI5G`, 2 projects: `supabase-erin-chair` (`efvuyqxkuccabzrlwqnd`, us-east-1, **INACTIVE/paused**), `shehzad-auto-tuning` (`ofbqnflccqqaskryytct`, **ap-south-1**, ACTIVE_HEALTHY, PG 17.12) |
| Admin capability needed by Phase 0 | tool list | ✅ `create_project`, `create_migration`, `execute_query`, `create_edge_function`, `create_secrets`, `get_auth_config`, `update_auth_config`, `list_api_keys`, `get_project_health` are all available |
| Permanent Gemini key in the repository | `git log --all -S "AIzaSy"` + tree grep | ✅ **never committed, not present in any tracked file.** `GeminiLiveClient.kt:73` reads `prefs.apiKey` (user-entered, EncryptedSharedPreferences) |
| Key in *your local* project copy | earlier read of your phone tree | ⚠️ your unpushed `MainActivity.kt` hardcodes `AIzaSyA9M…` → **rotate that key** (Google AI Studio). It also exists in strings of any APK built from that copy |
| `settings.gradle` ↔ modules consistency | read | ✅ repo declares only `include ':app'` — no dangling `:voice`/`:tts` modules in the committed tree (those exist only in your local copy) |
| Local vs remote divergence | `git show --stat` vs your phone file list | ⚠️ **your phone copy has files never pushed** (`voice/`, `tts/` modules, `MediaPipeAssistant.kt`, `ModelSwitcher.kt`, `AudioRecorder.kt`, the update/download UI in `MainActivity`). Phase 0 P0-0 resolves which tree is canonical |

---

## 1. Answers to the three mandatory technical clarifications

### A. Offline functionality — honest capability levels

**Claim we will make:** *offline voice interaction*, not *offline AI*. A status chip in both apps
shows the active level; the voice itself states it ("main offline mode par hoon, sirf limited
commands").

| Level | Condition | Voice IN | Voice OUT | Reasoning / agent | Remote control | Label in UI |
|---|---|---|---|---|---|---|
| **L0 FULL** | internet + credential OK | Gemini Live (device mic → VAD) | Gemini Live audio | full agent, tools, memory, research | ✅ | "Online — full assistant" |
| **L1 DEGRADED** | internet, Live unavailable (quota / key missing / socket blocked) | cloud REST STT, else on-device ASR | device TTS / Piper | cloud LLM via REST, agent still works | ✅ | "Online — text mode" |
| **L2 OFFLINE** | no internet | **Android:** `SpeechRecognizer` + `EXTRA_PREFER_OFFLINE` (needs the language pack on the device — we detect and instruct, never assume) · **Windows:** faster-whisper `base-int8` local | **Android:** `TextToSpeech` with downloaded on-device voice (we check `isLanguageAvailable`) · **Windows:** Piper local voice | **NO agent.** Deterministic intent grammar only: existing `CommandParser` (device commands) + `local_intents.py` (open/close app, type, click, screenshot, list files) · optional local LLM (`ollama`) behind a capability flag **and only advertised after we publish measured latency/accuracy numbers** | ❌ cloud broker unreachable | "Offline — limited commands" |
| **L2b LAN** | no *internet*, both devices on same Wi-Fi | as L2 | as L2 | phone can still drive the PC **directly** (mDNS discovery + pinned self-signed TLS, no cloud) | ✅ local only | "LAN only" |

Phase 0 must **measure**, not assume: ASR accuracy on 20 recorded phrases (device + PC), TTS
offline availability on your phone model, whisper `base-int8` RTF on the target CPU, and whether
Android's offline recognizer is present at all on the user's device. Results go in
`docs/CAPABILITY-MATRIX.md` — and any cell that fails stays marked ✗ in the product, no marketing.

### B. API key strategy — no permanent key in the APK

Current repo state is already ✅ (key from `Prefs.apiKey`, nothing baked in). Phase 0 formalises it:

1. **Never-in-build guard (automated test, in Phase 0):** a script scans tracked files,
   `version.properties`, `assets/`, and the **built APK** (`unzip` + `strings` on `classes*.dex`) for
   `AIza[0-9A-Za-z_-]{20,}` / PEM / JWT patterns; build fails on hit. Plus `.gitignore` for
   `local.properties` and a `secrets/` dir.
2. **Credential broker contract** (implemented as a stub Edge Function in Phase 0, real provider in
   Phase 1): `POST /credential/broker` (requires Supabase JWT) →
   `{ mode: "live_token" | "live_proxy" | "user_key" | "offline", value, expires_in, scope, refreshed_at }`.
   Clients never persist the returned value: RAM only, ≤15 min TTL, wiped on background/screen-off.
3. **Two real upstreams, decided by the Phase 0 spike** (documented result, no guessing):
   - **B-1 short-lived OAuth token (preferred):** service-account key lives **only** as a Supabase
     secret; the Edge Function mints a 1-hour GCP access token; the client dials Vertex AI
     (`aiplatform.googleapis.com`) with that token. Requires a GCP project + billing/Express mode.
     *Spike must confirm the Live API accepts an OAuth bearer token on its websocket handshake.*
   - **B-2 server-side relay:** the Edge Function holds the Google key and proxies the audio socket,
     so the device never sees any Google credential. *Spike must confirm Supabase Edge Functions
     support websocket upgrade; if not, the relay moves to a small always-on host (Fly.io/our own
     Go relay) or falls back to B-3.*
   - **B-3 interim (documented, honest):** user's own key in EncryptedSharedPreferences — nothing in
     the binary or git, but the secret *is* on the device. UI states this plainly, Settings gets a
     "rotate / remove key" button, and `usage_counters` reports spend per user.
4. **Rotation runbook** in `docs/CREDENTIALS.md`: how to revoke a Google key, revoke a device,
   rotate the HMAC secret, and what breaks when each is done.

### C. Phase 0 scope — what is NOT in Phase 0

No `pywinauto`/`pyautogui` automation, no browser control, no screen streaming, no Android
`RemoteActivity`, no voice pipeline, no installer. Phase 0 ships **contracts + a running pairing
spike + tests** only.

---

## 2. Phase 0 checklist (9 tasks, in order)

- [ ] **P0-0 Reconcile trees** *(blocking, safety-gated — see `docs/PHONE-SYNC.md`)*: the phone's
      working project is the source of truth; the GitHub tree must not overwrite it. Run the
      scripted procedure `inspect -> backup -> stage -> scrub -> scan -> review -> init -> push ->
      intact -> gate`. Nothing may be pushed until the scanner passes and the key is rotated. After
      the push I publish the five gate artifacts (branch+commit, structure, scan results, phone-vs-git
      diff, original-intact proof) and only then ask to create the Supabase project. Record canonical
      `compileSdk`, deps and local-only modules in `docs/BASELINE.md`.
- [ ] **P0-1 Repo setup (non-destructive):** create `desktop/` (Python 3.11 venv, `pyproject.toml`,
      `pytest`, `ruff`, `mypy`, package skeleton, `config.example.toml`), `shared/protocol/`,
      `shared/identity/`, `cloud/supabase/`, `tests/acceptance/`. Add `.gitignore` entries for
      `desktop/.venv`, `__pycache__`, `*.db`, `secrets/`, `local.properties`. **No `git mv` of
      `app/`; no Android file edited.**
- [ ] **P0-2 Shared protocol:** `messages.schema.json` (envelope + 16 message types, all fields typed
      with constraints), `codegen.py` → `desktop/fawads_desktop/net/protocol.py` +
      `shared/protocol/gen/com/fawads/ai/remote/Protocol.kt` (generated, **not** wired into the app
      yet), plus `python -m jsonschema` validation fixtures for every type (good + 3 bad each).
- [ ] **P0-3 Shared identity:** `shared/identity/persona.md` = one system prompt (Roman Urdu/Hindi
      behaviour, name, tone, safety rails) + `identity.json` (assistant name, voice id, refusal
      phrasing). Codegen emits `Persona.kt` / `persona.py` so Android and Windows can never drift.
      Context sync contract defined: `conversation_turns` rows + rolling `summary` + last-N injection
      window (N=20, ≤4k tokens).
- [ ] **P0-4 Database:** migrations `0001_init … 0006_policy` (profiles, devices, pairing_codes,
      tasks, task_steps, **conversation_turns**, memory_items, artifacts, audit_events,
      tool_permissions, usage_counters, **user_credentials**) with RLS on every table, append-only
      trigger on `audit_events`, `updated_at` triggers, indexes, and a **`realtime.publication`**
      limited to the columns we actually stream (≤256 KB payload rule, `screen_frame` explicitly
      excluded → goes to Storage).
- [ ] **P0-5 Policy as data + code:** `shared/policy/denylist.json` (approval #5 verbatim: banking
      apps/sites, **Easypaisa, JazzCash**, payment wallets, brokerage/trading accounts, OTP/2FA
      screens, password managers, any financial-transaction UI) + `protected_paths.json`
      (`Documents/Personal`, `.ssh`, `.aws`, `Desktop/Fawad`, any folder the user adds in Settings) +
      conservative consent tiers (approval #3): `delete_file`, `write_in_protected_path`,
      `send_message`, `upload_file`, `install_software`, `power_change`, `uninstall`, `registry`,
      `disabled_extensions`, `browser_payment_interaction` → **confirm**; anything on the deny-list →
      **deny**. Consent default = `confirm` for every mutating tool; no auto-allow.
- [ ] **P0-6 Pairing spike (real, end-to-end):** `pair-start` / `pair-claim` / `heartbeat` /
      `credential-broker-stub` Edge Functions deployed; Python desktop stub + a **throwaway** Kotlin
      test harness (kept in `tests/`, never in `app/`) that pair → token → HMAC-signed `task/submit`
      → `progress` → `result` over Realtime. Proves RLS, auth, Realtime latency and the signature
      scheme before any product code is written.
- [ ] **P0-7 Acceptance test suite:** `tests/acceptance/` runnable with one command
      (`python -m tests.acceptance.run --project <ref>`), covering §5. Also `tests/policy/`
      (20 intent fixtures → expected allow/confirm/deny) and the secret-scan test.
- [ ] **P0-8 Capability spike (clarification A):** measurable numbers for offline ASR/TTS on Windows
      and, as far as possible, on Android (a `TestV2`-style activity stays in `tests/android-probe/`,
      not in `app/`); written into `docs/CAPABILITY-MATRIX.md` with ✗ where reality says ✗.
- [ ] **P0-9 Docs:** update `docs/ARCHITECTURE.md` §7/§8 to match approvals #4/#5 + A/B; add
      `docs/SETUP-SUPABASE.md`, `docs/CREDENTIALS.md`, `docs/BASELINE.md`.

---

## 3. Expected file changes (exact)

**Added (all new paths — nothing existing is overwritten):**

```
.gitignore                                  (modified: +5 ignore lines only)
desktop/pyproject.toml                      desktop/README.md
desktop/fawads_desktop/__init__.py          desktop/fawads_desktop/config.py
desktop/fawads_desktop/net/{__init__,protocol,transport,signing}.py
desktop/fawads_desktop/core/{__init__,policy,identity}.py        # policy is pure, testable now
desktop/fawads_desktop/cli.py               # `python -m fawads_desktop.cli pair|heartbeat|selftest`
desktop/tests/{conftest.py,test_policy.py,test_signing.py,test_protocol.py}
shared/protocol/messages.schema.json        shared/protocol/codegen.py
shared/protocol/fixtures/*.json             shared/protocol/gen/{Protocol.kt,Persona.kt}   # generated
shared/identity/persona.md                  shared/identity/identity.json
shared/policy/denylist.json                 shared/policy/protected_paths.json
cloud/supabase/migrations/0001_init.sql … 0006_policy.sql
cloud/supabase/functions/{pair-start,pair-claim,heartbeat,credential-broker,index-shared.ts}
cloud/supabase/config.seed.toml             tests/acceptance/{run.py,case_*.py}
tests/android-probe/README.md               (probe kept OUTSIDE app/src)
docs/{PHASE-0,BASELINE,CAPABILITY-MATRIX,SETUP-SUPABASE,CREDENTIALS}.md
```

**Modified (existing files):** `.gitignore` (+5 lines), `docs/ARCHITECTURE.md` (§7.1 deny-list now
matches approval #5, §8 layout now matches approval #4), `README.md` if it exists (one pointer line).

**Explicitly NOT touched in Phase 0:** `app/**`, `settings.gradle`, `build.gradle` (root or app),
`gradle*`, `version.properties`, `scripts/**`, `app/src/main/AndroidManifest.xml`, and git history
(no rebase, no filter-branch, no force-push).

---

## 4. Required external setup (who does what)

**Only you can do these:**

1. **Sync your phone tree safely** (the earlier `git add -A` suggestion is withdrawn — it would have
   published the key, the keystore, `local.properties` and the APKs). Follow
   **`docs/PHONE-SYNC.md`**, or upload the scrubbed archive to Drive (Option B) and let me do the git
   work. Either way the phone's tree is never modified and never overwritten.
2. **Rotate the leaked Google API key** (`AIzaSyA9M…`) in Google AI Studio, and give me the **new**
   key **only by pasting it into your phone's Settings screen** — not into chat, not into git.
3. **Supabase project:** approve creating `fawads-ai` in **ap-south-1** (Mumbai — lowest latency from
   Mansehra, free plan) under your existing org. Alternative you may prefer: reuse
   `shehzad-auto-tuning` (not recommended — a different product's schema).
4. Later, for B-1 only: a **GCP project** with the Vertex AI API enabled (billing account, or
   Express mode) — I will flag it again when Phase 1 needs it. Not needed for Phase 0.
5. **Test hardware:** the Windows PC (RAM/CPU/GPU + Windows version) — fill in `docs/BASELINE.md`;
   Phase 0 only needs it for the pairing spike + offline-voice measurement.

**I can do these (with your go, no further secrets from you):** create the Supabase project, apply
migrations via connector, deploy the 4 Edge Functions, set project secrets, run the acceptance suite,
and commit everything to `arena/65b52796-fawads-ai`.

---

## 5. Phase 0 acceptance criteria (all must be green to enter Phase 1)

**Repo & build safety**
1. `bash scripts/phone-build.sh` on your phone still produces an installable APK from the merged
   tree (proof that Phase 0 broke nothing). Output line + version recorded in `docs/BASELINE.md`.
2. No Android source file modified (verified by `git diff --name-only` showing no `app/` paths).
3. Secret scan test passes: no `AIza…`/PEM/JWT pattern in tracked files **or** inside the built APK.

**Protocol**
4. `python -m protocol.codegen` is idempotent (two runs → identical output) and produces valid
   Python + Kotlin; 16/16 message types have a passing fixture and ≥3 failing fixtures each.
5. A deliberately malformed envelope (unknown type, missing `v`, oversized `text`, bad UUID,
   future timestamp >30 s) is rejected by **both** validators with the same error code.

**Database**
6. All migrations apply cleanly to `fawads-ai`; second run is a no-op.
7. **RLS isolation proven:** two seeded test users; as user A, 0 rows returned from every table for
   user B's data (devices, pairing_codes, tasks, conversation_turns, memory_items, artifacts,
   audit_events, user_credentials). Anon role can read nothing except `pairing_codes.public_code`.
8. `audit_events` is append-only: `UPDATE`/`DELETE` attempts raise.
9. Realtime: subscription receives a `task/progress` event with **p50 < 1.5 s, p95 < 4 s** over 50
   events measured from the sandbox; payload ≤ 256 KB enforced by a test.

**Pairing & crypto**
10. Full happy path: desktop `pair-start` → 6-digit code → phone `pair-claim` → device token issued;
    code is **single-use** (2nd claim fails), **expires in 10 min** (a stale code fails), and
    `pair_start` rate limit (5/user/10 min) is enforced.
11. HMAC signing: wrong secret → `401 invalid_signature`; same `nonce` replayed → `409 replay`;
    `task_version` regression → `409 stale`. Server stores **only** the token hash and the HMAC key
    is never returned after creation.
12. Revocation: delete/revoke the device row → its next `task/submit` and Realtime subscription are
    both rejected within 60 s.

**Policy & consent (approvals #3 + #5)**
13. 20 intent fixtures run through `core/policy.py`: every banking / Easypaisa / JazzCash / wallet /
    brokerage / OTP-2FA / password-manager / payment-field case → **deny** (hard, no override flag);
    every delete / protected-path write / message-send / upload / install / power case → **confirm**.
    Zero of these are decided by the model — asserted by a test that passes with **no** LLM present.
14. A model-generated plan that tries to add a tool not in the registry, or to write outside the
    jail, is rejected by `validate_plan()` — proven by fixture.

**Offline honesty (clarification A)**
15. `docs/CAPABILITY-MATRIX.md` exists with **measured** numbers: Windows offline ASR (WER over 20
    phrases, RTF), Piper TTS MOS-style subjective note, Android on-device recognizer availability on
    your device, and the exact strings the UI speaks at L0/L1/L2/L2b.
16. The word "offline" in any UI/docs is accompanied by the level label — grep test asserts no
    standalone "works offline" claim exists.

**Credential strategy (clarification B)**
17. `credential-broker` stub returns `mode=user_key` today with a 15-min TTL and never writes to the
    APK; B-1/B-2 spike outcome is **written down with evidence** (what worked, what didn't) and the
    Phase 1 plan reflects the truth, including "we could not verify X".

---

## 6. Estimated effort & the one open risk

Phase 0 ≈ **4–6 focused days** (P0-0 sync 0.5 d, repo 0.5 d, protocol+identity 1 d, migrations 1 d,
policy 0.5 d, pairing spike 1 d, tests+capability spike 1–1.5 d, docs 0.5 d).

Biggest Phase 0 risk is not code — it is **P0-0**: your working app currently exists in one place
(your phone). If that copy is lost or diverges silently, "preserve existing working code" becomes
impossible to guarantee. That is why it is task #1 and why I want it done before I create any cloud
resource.
