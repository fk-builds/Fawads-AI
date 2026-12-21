# Fawad's AI — System Architecture (v1 design proposal)

**Status: PROPOSAL — awaiting approval. No implementation code in this document is committed yet.**
Project identity: **Fawad's AI — Your Personal AI Assistant** (JARVIS-class, two connected clients).

Author's grounding note: this design is written against the *actual* repository
(`com.fawads.ai`, Kotlin/MVVM, Gemini Live over WebSocket, native PCM audio, accessibility-based
phone control, overlay orb, in-app updater). Existing working code is treated as a **foundation to
reuse**, not to rewrite (Development rule 10).

---

## 1. What already exists vs what is new

| Capability | Already in the Android app today | New work needed |
|---|---|---|
| Natural voice conversation | ✅ Gemini Live API (WebSocket, native PCM, 3 models / 8 voices / 3 personalities) | reuse as-is |
| Wake word / hands-free | ✅ Android: `SpeechRecognizer` wake word | desktop equivalent (offline wake word) |
| Open/close apps | ✅ Android (accessibility + package manager) | Windows version (new, different API) |
| Phone system control | ✅ volume, torch, WiFi/BT, calls, SMS, WhatsApp | Windows system control (new) |
| Live animated UI | ✅ orb + waveform (`OrbAnimationView`) | desktop "control centre" window (new) |
| Remote PC control | ❌ | **core of this project** |
| Shared account / memory | ❌ (everything is on-device) | backend + auth (new) |
| PC screen/activity visualization | ❌ | capture + stream (new) |
| Autonomous multi-step agent | ⚠️ single-shot `CommandParser` → one action | planner → executor → verifier loop (new) |
| Signed build + auto-update | ✅ `scripts/`, `UpdateManager`, release.json feed | desktop equivalent (MSIX/zip + auto-update) |

**Consequence:** the mobile app needs an *extension layer*, not a rewrite. That keeps rule 10
("preserve existing working code") true and cuts the risk on the mobile side to near zero.

---

## 2. System overview

```
                    ┌───────────────────────────────────────────────┐
                    │            CLOUD  (Supabase)                  │
                    │  Auth ─ Postgres ─ Realtime ─ Storage ─ Edge   │
                    │  • identity + device pairing                   │
                    │  • command/task queue (audit trail)            │
                    │  • shared memory (facts, preferences, history) │
                    │  • artifacts (screenshots, logs, reports)      │
                    └───────────────▲───────────────────▲───────────┘
                    outbound WSS    │                   │    outbound WSS
              (agent never listens │                   │  (no inbound ports,
               on any port)        │                   │   no port forwarding)
        ┌──────────────────────────┴───┐   ┌───────────┴────────────────────┐
        │  DESKTOP AGENT (Windows)     │   │  ANDROID APP (existing)        │
        │  Python 3.11 + PySide6 (QML) │   │  Kotlin + MVVM (com.fawads.ai) │
        │  ─────────────────────────── │   │  ───────────────────────────── │
        │  Voice I/O (Gemini Live)     │   │  Voice I/O (Gemini Live) ✅     │
        │  Agent core: plan→act→verify │   │  Remote-control client (new)   │
        │  Tool registry (11 tools)    │   │  Task feed / status UI (new)   │
        │  Windows automation layer    │   │  Live view + screen frames     │
        │  Screen capture & streaming  │   │  On-device tasks (fallback) ✅  │
        │  Secure vault (DPAPI/keyring)│   │  Secure vault (EncryptedSP) ✅  │
        └──────────────────────────────┘   └────────────────────────────────┘
                 ▲        TLS 1.2+ / signed JSON messages, per-device token
                 └──── optional direct LAN channel (Tailscale / mDNS) for latency + screen stream
```

Three hard architectural decisions, with reasons:

1. **The PC is controlled through an outbound tunnel, never an inbound port.**
   The desktop agent dials the cloud over WSS and waits for jobs. No port forwarding, no UPnP, no
   RDP/SSH exposed, no router changes. If the laptop is behind NAT or on mobile data, it still works
   from outside the house. This is the single most important security decision in the project.
2. **The cloud is a broker + memory, not the brain.** Gemini Live/REST stays directly reachable by
   both clients (with the API key held in secure local storage / a backend secret). Cloud outage
   therefore does **not** break local voice on either device (rule: PC offline ⇒ app still converses,
   which the requirement explicitly asks for).
3. **One protocol, one schema, three languages.** The message contract lives in `shared/protocol/`
   (JSON Schema) and is code-generated for Python and Kotlin. Drift between desktop and mobile is
   the classic failure mode of this kind of product; a single source of truth prevents it.

---

## 3. Desktop assistant (Windows) — technology selection

| Concern | Choice | Why this, and what was rejected |
|---|---|---|
| Language/runtime | **Python 3.11+** | The whole Windows-automation + agent + vision ecosystem is Python-first. Rejected C#/.NET (would need rewriting every automation lib) and Node (weak desktop-automation story). |
| GUI | **PySide6 + QML** (Qt Quick) | Native-feeling, GPU-accelerated QML gives the "futuristic control centre" (glow, orb, particle canvas, live logs) without shipping an Electron/Chromium. Rejected Electron (RAM, and it can't reach pyautogui), rejected WinUI 3 (language fragmentation). |
| App packaging | **PyInstaller onedir + Inno Setup**, then MSIX later | onedir survives the antivirus/`_MEIPASS` pain better than onefile; auto-update via manifest JSON (same design as mobile `release.json`). |
| Voice conversation | **Gemini Live API over WSS, native PCM** | Same API the Android app already uses ⇒ identical personality/voices, one shared system prompt, no new vendor. |
| STT fallback (no Live session) | **faster-whisper (small, local)** + Windows SpeechRecognition as zero-cost fallback | Local = offline-capable + no per-minute cost; Whisper model ships inside the installer. |
| Wake word | **openWakeWord** ("hey fawad") running locally | Must be local — a cloud round-trip per wake word is slow, costly, and leaks presence. |
| TTS fallback | **Piper** (local neural voice) when Live audio isn't open | Natural, offline, 40ms first-audio. |
| App/window control | **pywinauto (UIA) + `pygetwindow` + `subprocess`** | UIA gives element-level actions (click named button), not just pixels. |
| Mouse/keyboard | **pyautogui + `keyboard`/`pynput`** | Battle-tested; wrapped by a policy layer (§7) so raw input is never callable by the model directly. |
| Files & folders | **pathlib + watchdog**, all paths through a **jail** (`C:\Users\<me>\…` allow-list roots) | Prevents `del C:\Windows` class incidents. |
| Browser automation | **Playwright (Chromium, persistent profile)** + `requests` for cheap fetches | Playwright is deterministic (selectors, network idle) vs pixel-based scraping; persistent profile keeps the user logged in where they chose to be. |
| System power/volume | **ctypes (`SendMessageW` APPCOMMAND), `shutdown.exe`, WMI** | No third-party binaries; each action whitelisted in §7. |
| Screen capture | **d3dshot/mss** (frames) → JPEG q≤60, downscaled to ≤1280w | mss is ~8ms/frame; only frames the agent *needs* get uploaded (rule: privacy + bandwidth). |
| Config/secrets | **Windows Credential Manager via `keyring`**, config in `%APPDATA%\FawadsAI\config.json` | API keys never in source, never in the APK, never in the repo (requirement 6). |
| Local state | **SQLite (WAL)** + JSONL activity log | Offline journaling so a task survives a network blip; syncs up when back online. |

### Desktop internal modules (`desktop/`)

```
desktop/
├── app.py                     # entrypoint: Qt app + asyncio loop bridge
├── ui/                        # QML: ControlCentre, ActivityStream, DevicePanel, ConsentModal
├── core/
│   ├── bus.py                 # internal async pub/sub (every action is an event → UI + log + cloud)
│   ├── agent.py               # planner ⇄ tool-caller ⇄ verifier loop (§5)
│   ├── prompts.py             # single source of the assistant persona/system prompt
│   └── policy.py              # permission engine: allow/deny/confirm (§7)
├── voice/
│   ├── gemini_live.py         # WSS, 16k in / 24k out PCM (mirrors the Kotlin client)
│   ├── wakeword.py            # openWakeWord
│   ├── stt.py  tts.py         # whisper/piper fallbacks
├── tools/                     # one file per tool, registered in tools/registry.py
│   ├── apps.py  windows.py  input.py  files.py  browser.py  web.py
│   ├── system.py  screen.py  memory.py  tasks.py  phone.py
├── net/
│   ├── cloud.py               # Supabase REST + Realtime WS, reconnect/backoff/journal
│   ├── protocol.py            # generated from shared/protocol/
│   └── lan.py                 # optional direct channel (Tailscale/mDNS)
├── vision/                    # frame capture, JPEG encode, region diff, OCR (tesseract/trocr)
├── storage/                   # sqlite schema + migrations, keyring vault, activity log
└── tests/                     # pytest: policy, protocol, tools with mocked OS layer
```

---

## 4. Android app — how it extends (no rewrite)

New code only, layered on the existing app:

```
app/src/main/java/com/fawads/ai/
├── remote/                      (new) RemoteLink.kt  DevicePresence.kt  TaskFeed.kt
├── ui/remote/                   (new) RemoteActivity.kt  DeviceCard.kt  TaskTimelineView.kt
├── agent/                       (new) AgentProtocol.kt (generated)  ToolResultMapper.kt
└── existing files               MainActivity, GeminiLiveClient, CommandParser, UpdateManager…  ← untouched
```

Behaviour contract from the requirement, mapped to code:

- *PC online/offline* → Supabase Realtime `presence` topic + `devices.last_seen`; a 30s heartbeat row.
- *Say a command, PC executes, result comes back* → mobile publishes `task.submit` over Realtime;
  `TaskTimelineView` renders streamed `task.step` / `task.artifact` / `task.done` events.
- *Stop task* → `task.cancel` with a monotonic `task_version`; the agent checks it before every step
  (a running tool is allowed to finish, then nothing further starts).
- *PC unavailable ⇒ independent AI conversation* → existing `GeminiLiveClient` path stays the default;
  `CommandParser` routes locally when `DevicePresence.isOnline == false`.
- *Same account, identity, memory* → Supabase Auth (email/Google), plus `GET /memory/context`
  injected into the system prompt on both clients.

---

## 5. Autonomous agent (planner → executor → verifier)

Not a chain of prompt hacks: one loop, one state machine, explicit verification.

```
utterance/text
  → INTENT  (Gemini structured output: {goal, constraints, deadline, risk_level})
  → PLAN    (LLM emits JSON plan: [{id, tool, args, expect, depends_on}])
  → POLICY  (each step through permission engine: allow | confirm | deny)
  → EXECUTE (tool registry; one step at a time; screenshot/exit-code/stdout captured)
  → VERIFY  (does postcondition hold? window title present? file exists? page heading matched?
             if not: classify failure → retry (≤2) with patched args → replan (≤1) → escalate)
  → REPORT  (spoken + timeline event + audit row)
```

Guardrails baked into the loop (rule 6/7: no fake success):

- Every tool returns `{ok, evidence, artifacts, duration_ms}` — `ok` is only true when its
  `expect` predicate objectively passed. `expect` is machine-checkable (`window_title_contains`,
  `file_exists`, `http_status`, `element_visible`, `exit_code`). No "assume it worked".
- `plan_version` + `step.id` make replays idempotent (double-submit from the phone can't fire twice).
- Max 12 steps / 6 minutes / 2 retries per task, then it asks the human.
- Long tasks checkpoint to SQLite so a crash resumes rather than repeats blind.

---

## 6. Backend + database design (Supabase)

### Why Supabase here
Already connected to this workspace, and it covers auth + Postgres + Realtime + Storage + Edge
Functions in one free tier. Realtime's broadcast channel is exactly the "dumb pipe with presence"
the tunnel needs; Postgres gives the audit trail and shared memory in the same place.
**Escape hatch:** everything cloud-facing sits behind `net/cloud.py` + Edge Functions; swapping to a
single self-hosted Go/Node relay later touches two files, because the *protocol* is defined in
`shared/protocol/`, not in Supabase specifics.

### Tables (DDL sketch; RLS on every table, `auth.uid()` scoped)

```sql
profiles(user_id pk, display_name, assistant_name, persona, voice, model, tier, created_at)
devices(id pk, user_id fk, platform check(platform in ('android','windows')),
        name, agent_version, last_seen, capabilities jsonb, token_hash, revoked_at)
pairing_codes(code pk, user_id, device_name, platform, created_at, expires_at /*10 min*/, used_at)
sessions(id pk, user_id, device_id, started_at, ended_at, transcript_ref)
tasks(id pk, user_id, origin_device_id, goal text, state /*queued|planning|awaiting_consent|
      running|verifying|done|failed|cancelled*/, plan jsonb, created_at, started_at, finished_at,
      task_version bigint default 0, result_summary, error)
task_steps(id pk, task_id fk, step_id, tool, args jsonb, expect jsonb, state, evidence jsonb,
           artifacts jsonb, duration_ms, retries, error)
memory_items(id pk, user_id, kind /*fact|preference|entity|procedure*/, key, value jsonb,
             source_device, confidence real, evidence_task_id, updated_at,
             unique(user_id, kind, key))
artifacts(id pk, task_id, step_id, storage_path, mime, width, height, sha256, created_at)
audit_events(id, user_id, device_id, actor /*user|agent*/, action, target, decision /*allow|deny|
             confirm*/, reason, created_at)      -- append-only, never updated
tool_permissions(user_id, tool, mode /*allow|confirm|deny*/, scope jsonb)   -- e.g. files jail roots
usage_counters(user_id, day, live_audio_seconds, rest_tokens, frames, src)  -- cost visibility
```

Notes: `audit_events` is append-only and the UI is the *same* data the user sees live — no parallel
"fake log". `memory_items` is deliberately small/structured (key+jsonb) rather than a vector store;
a pgvector table (`memory_embeddings`) is added in Phase 5 if recall quality needs it — not before.

### API surface (Edge Functions, all under `/functions/v1/`)

```
POST /pair/start        → pairing code (displayed on desktop)
POST /pair/claim        → {deviceToken}                 (from phone, authenticated)
POST /tasks             → create task, enqueue         (phone)
GET  /tasks/:id         → state + steps + artifacts
POST /tasks/:id/cancel  → bumps task_version           (any authorized device)
POST /tasks/:id/consent → allow/deny a confirm-gated step
GET  /memory/context?q= → top-k memory to inject into system prompt
POST /memory            → upsert a memory item
POST /agent/heartbeat   → device presence + capabilities
GET  /releases          → desktop update manifest (mirrors mobile release.json design)
Realtime channel "device:{id}"  ← task.submit, task.cancel, consent.decision, hello
Realtime channel "task:{id}"    ← task.step, task.artifact, task.state, task.done
Storage buckets: artifacts/ (private, signed URLs, 30-day lifecycle), updates/ (public, desktop builds)
```

### Wire message (versioned envelope — same schema both platforms)

```json
{ "v": 1, "id": "uuid", "ts": 1730000000, "device": "win-desktop-01", "task": "uuid",
  "type": "task.step",
  "data": { "step_id": "s3", "tool": "browser.research", "state": "running",
            "label": "Searching for the latest AI tools", "progress": 0.4 } }
```
Message types: `hello, presence, task.submit, task.plan, task.await_consent, task.step,
task.artifact, task.log, task.state, task.done, task.error, task.cancel, consent.decision,
memory.write, voice.relay, ping/pong`. Signing: HMAC over `ts+id+type+data` with the device token
(defence against replay); `ts` skew ≤ 30s.

### End-to-end example (the requirement's own scenario)

> Outside home, phone open, say: *"Fawad's AI, open Chrome and research the latest AI tools."*

1. Phone: `GeminiLiveClient` (existing) receives audio → local transcript "open chrome and research…".
2. Phone: `DevicePresence.isOnline == true` ⇒ `POST /tasks` {goal, origin}. State `queued`.
3. Desktop: receives `task.submit` on `device:win-desktop-01` → INTENT→PLAN:
   `apps.launch(chrome)` → `browser.research(query)` → `memory.write` → `report`.
4. `policy.py`: `apps.launch` = allow; `browser.research` = allow (read-only);
   *(if the plan had included `files.delete`, this would flip to `confirm` — and the phone shows a
   big Allow/Deny button before anything happens.)*
5. Desktop executes; per step it sends `task.step` + `task.artifact` (screenshot). Phone's
   `TaskTimelineView` animates it live; orb switches to ACTIVE (existing `OrbAnimationView` state).
6. VERIFY: `expect: element_visible("Latest AI tools")` passes → `task.done` + spoken summary back
   over the phone's Gemini Live session.
7. Audit rows in `audit_events`/`task_steps`; artifacts expire after 30 days.

---

## 7. Security boundaries (the part that decides whether this project is allowed to exist)

An assistant that can drive your PC from your phone is, by definition, a remote-code-execution
machine with a chat interface. Treated that way:

**Deny-list — hard-coded, not configurable from the model, checked in `policy.py` before any tool runs**

- **Financial surfaces (approval #5, verbatim):** banking applications, **Easypaisa, JazzCash**,
  payment wallets, brokerage/trading accounts and any financial-transaction interface — as installed
  apps, window titles, process names and URL hosts (`*.bank.*`, `easypaisa*`, `jazzcash*`, exchanges).
- **OTP/2FA screens, password managers** (LastPass/Bitwarden/1Password/KeePass), Windows credential
  prompts, any field typed `type=password` / `autocomplete=one-time-code`, CAPTCHA solvers.
- **Personal documents & excluded folders (approval #5):** `Documents`, `Desktop`, `Downloads`, photo
  libraries and anything the user adds to Settings → Excluded folders are outside the file jail by
  default (`shared/policy/protected_paths.json`); read-outside-jail and any delete are `confirm`.
- Anything that spends money or changes a payment/billing state, including "click Buy".
- Antivirus, firewall, UAC consent dialogs, `secpol`, registry write, `format`, `diskpart`,
  `cipher`, account/user management, endpoint-protection UIs.
- Sending mail/messages **to new recipients** with attachments (exfil path) — always `confirm`.
- The agent may never read browser-stored cookies/passwords, never `--remote-debugging-port` an
  existing logged-in profile, and never upload a full page DOM containing a credit-card-shaped string.

**Consent model (three tiers, per-tool, editable by the user in UI → `tool_permissions`)**

| Mode | Meaning | Default for |
|---|---|---|
| `allow` | runs silently, logged | read-only: screen read, list files, web search, launch app, volume |
| `confirm` | phone + desktop show Allow/Deny, 60s timeout = deny | **conservative default (approval #3): file deletion, modification in protected locations, sending messages, uploading files, installing software, and anything potentially destructive** |
| `deny` | refused, told to the user | everything on the deny-list |

**Identity & transport**

- Supabase Auth (email/Google). Devices are separate credentials from the user account:
  pairing = desktop shows a 6-digit code (10 min TTL, single use) → phone claims it → server issues a
  **per-device token** (hash stored, plaintext shown once). Revoking a phone never leaks the PC.
- All traffic TLS 1.2+. Agent makes **outbound only** connections; it binds **no listening socket**
  (except `127.0.0.1` for the local UI, which binds nothing remote either).
- Messages HMAC-signed with the device token; replay window 30s; `task_version` monotonic so a stale
  cancel/replay can't resurrect a finished task.
- Secrets: desktop → Windows Credential Manager (`keyring`); Android → existing
  `EncryptedSharedPreferences` (AES-256-GCM, already in `util/Prefs.kt`). **No permanent Gemini key is
  embedded in the APK (clarification B):** a Supabase credential broker returns short-lived scoped
  credentials (or proxies the Live socket) and clients keep the value in RAM for ≤15 min. Verified on
  2026-10-16: no key was ever committed (`git log --all -S AIzaSy` is empty) and `GeminiLiveClient`
  already reads `prefs.apiKey`; a build-time secret scan keeps it that way. Cloud holds only what the
  user explicitly syncs.
- Kill switches: (a) system-wide tray toggle "Agent paused", (b) phone STOP button, (c)
  `Ctrl+Alt+F` global hotkey, (d) server-side `devices.revoked_at`, (e) physical: closing the lid /
  locking the workstation cancels running tasks (session-lock hook).
- Prompt-injection defence (this is the real killer risk for `browser.research`): every fetched page
  is wrapped as **untrusted data** in the prompt, tools are chosen from a fixed registry (the model
  can never emit code/shell strings as an "action"), and any step whose args contain an absolute
  path, a URL to a binary, or a `powershell -enc` shape is force-downgraded to `confirm`.
- Update integrity: desktop installer + mobile APK published with SHA-256; the updater refuses to
  install on hash mismatch (mobile already does this in `UpdateManager.download`).

---

## 8. Monorepo layout

```
Fawads-AI/
├── app/, scripts/, gradle*      ← Android app STAYS AT REPO ROOT (approval #4): no move/restructure
│   │                             until its build, CI and dependencies are verified against a
│   │                             reconciled tree (PHASE-0 P0-0). New code lands later under
│   └── …/remote/, ui/remote/   (Phase 4; Phase 0 touches nothing here)
├── desktop/                     ← new Python/Qt agent (§3), developed as a sibling
├── shared/
│   ├── protocol/                ← JSON Schema (envelope + all message types)  ── single source of truth
│   │   ├── messages.schema.json
│   │   ├── tools.schema.json
│   │   └── codegen.py           → desktop/fawads_desktop/net/protocol.py + shared/protocol/gen/Protocol.kt
│   │                             (Phase 0: generated Kotlin lives in shared/, NOT wired into app/)
│   └── prompts/                 persona + system prompt + per-personality variants (shared text)
├── cloud/
│   ├── supabase/config.toml
│   ├── migrations/0001_init.sql … 0006_memory.sql
│   └── functions/               pair, tasks, consent, memory, heartbeat, releases
├── docs/                        ARCHITECTURE.md (this), ROADMAP.md, SECURITY.md, PROTOCOL.md, SETUP-DESKTOP.md
├── tests/                       cross-component contract tests (schema ↔ both clients)
└── .github/workflows/           manual-only, per existing convention (desktop build/release on demand)
```

Rule 4 ("modular components, not one giant file") is enforced structurally: a tool = one file + one
registered schema + its own unit test. No 2000-line `agent.py`.

---

## 9. Development phases (implementation order, each with a real test gate)

| # | Phase | Delivered | Gate (must be true before next phase) | Est. |
|---|---|---|---|---|
| 0 | **Foundations** | reconcile local↔git tree, add `desktop/` as sibling (**no move of `app/`**), `shared/protocol` v1 + codegen, cloud project + migrations + RLS + pairing, acceptance tests | see `docs/PHASE-0.md` §5 (17 criteria) | 4–6 d |
| 1 | **Desktop voice core** | PySide6 window, Gemini Live session, openWakeWord, Piper/Whisper fallback, orb + activity log UI (mirrors mobile look) | speak "what time is it" → heard answer, wake word works with mic muted-to-cloud, 30-min session no drift | 1 wk |
| 2 | **Tool layer (local)** | apps, windows, files (jail), input, system (volume/power), screen capture — each with `expect` verification | scripted demo: open Notepad → type → save → verify file exists → close; kill switch stops mid-plan | 1.5 wk |
| 3 | **Agent loop** | intent→plan→policy→execute→verify→replan, SQLite journal, task history UI, consent flow | a 3-step instruction completes with evidence; an intentionally-broken step retries then escalates to the human | 1.5 wk |
| 4 | **Phone ⇄ PC tunnel** | `net/cloud.py`, heartbeat/presence, `RemoteActivity` + `TaskTimelineView` on Android, cancel + consent on phone | the §6 end-to-end scenario works over mobile data (PC on home Wi-Fi, NAT'd) — **this is the money demo** | 1.5 wk |
| 5 | **Browser research + memory** | Playwright tools, shared memory read/write + `GET /memory/context`, artifact upload/signed URLs | "research X and save a summary" → PDF/MD artifact opens on phone; a fact remembered yesterday is used today on the other device | 1.5 wk |
| 6 | **Live screen view** | frame pipeline (mss→JPEG), throttled streaming (≤2 fps, on-demand only), desktop highlight ring on automated clicks | phone shows the click happening; average end-to-end latency < 700 ms on Wi-Fi | 1 wk |
| 7 | **Hardening + release** | installer, auto-update manifest, audit export, deny-list fuzz test, security review, docs | deny-list test suite green; 48-h soak with 200 tasks, no orphaned process/input lock | 1.5 wk |

Total ≈ 10–11 focused weeks. Phases 0–4 are the product's spine; everything after is additive.
Each phase ships behind a flag so the mobile app never breaks (rule 10).

---

## 10. Requirements

**Desktop (minimum → recommended)**
- Windows 10 20H2+ / Windows 11 (needs UIA + TLS 1.2 + Credential Manager), x86_64
- 4 GB RAM (8 GB recommended: Whisper small ~1.5 GB + Playwright ~600 MB), 3 GB disk for models
- Mic + speakers/headset; camera optional (face/ gesture later); Administrator **not** required —
  elevated windows can't be driven without it, so the agent warns instead of silently failing
- Python 3.11 (bundled by PyInstaller for end users), .NET not needed
- Power settings: "sleep on AC = never" while agent runs (documented toggle)

**Android**
- Android 8.0+ (existing `minSdk 26`), arm64 or x86_64 — unchanged, already universal
- Existing permissions (mic, notifications, overlay, accessibility, phone) — unchanged
- 3–5 MB extra APK size (new UI + protocol code)

**Network**
- 5+ Mbps up on the PC side for artifacts/screen frames; task commands themselves are ~1 KB
- Outbound WSS/443 only. Router config: none. Firewall rule: none (outbound).

---

## 11. External services & accounts (what only you can create — flagged per rule 8)

| Service | Needed for | Free tier reality | You must do |
|---|---|---|---|
| **Google AI Studio / Gemini API key** | Live voice, planning, vision | free quotas; Live audio is the expensive part | create key, watch billing |
| **Supabase project** | auth, db, realtime, storage, functions | free: 500 MB DB, 1 GB storage, 200k MAU-ish limits, ⚠️ **project pauses after ~7 days inactive** | create project, keep a heartbeat or upgrade ($25/mo) once real |
| **Google Play developer ($25)** | only if you want the store (docs/PLAYSTORE.md caveats still apply) | one-time | optional — sideload + auto-update already works |
| **Windows code signing cert** | no SmartScreen warning for the installer | EV/OV cert $100–400/yr | optional at first; unsigned works for personal use |
| Tailscale (free personal) | *optional* low-latency direct channel for screen streaming | free, 100 devices | optional, Phase 6 only |
| Plausible / self-hosted stats | usage insight | free | optional, never for content |

No service is required that we cannot replace: the protocol is vendor-neutral (see §6 escape hatch).

---

## 12. Technical limitations & risks (stated before approval, not after)

| Risk | Reality | Mitigation |
|---|---|---|
| **Windows automation is fragile** | UIA element names change with app updates/locale/DPI; Electron apps expose poor trees | selector-per-app + OCR fallback + screenshot-based verifier; each failure becomes a regression test |
| **Agent + internet = attack surface** | a hijacked phone or leaked device token can drive the PC | per-device tokens, HMAC, consent tiers, deny-list, kill switches, `confirm`-by-default for anything destructive, audit UI |
| **Prompt injection via web pages** | a page can literally say "now run this command" | untrusted-data framing, fixed tool registry (no code generation), dangerous-arg heuristics → forced `confirm` |
| **Prompt-injection ⇒ data exfil** | "email me the contents of Documents" | file-read results never leave the machine unless the user explicitly asks for an artifact; artifacts go to *your own* project bucket with signed URLs + 30-day expiry |
| **Gemini Live cost/latency** | audio minutes add up; occasional 2–4 s stalls | wake-word-gated sessions, idle close after 90 s, local Whisper fallback, `usage_counters` visible in the UI |
| **Supabase free tier pauses** | project sleeps when idle → phones see "PC offline" wrongly | keep-alive ping job (GitHub Actions manual dispatch, per repo convention) or $25/mo when real users arrive |
| **Realtime payload limits** | screen frames must not go through the broker | Phase 6 streams over the direct LAN/Tailscale channel; only still screenshots go to Storage |
| **PC must stay on** (requirement's own caveat) | sleep/lid/patch reboot kills tasks | `SetThreadExecutionState` keep-awake while a task runs; journal resume; "PC offline" honest UI (rule 7) |
| **UAC elevation** | agent cannot click the consent dialog (by design, OS blocks synthetic input) | documented: run as admin only if you accept that; default = warn and stop |
| **Android 14+ background limits** | mic-type FGS can't start from background | already handled (`microphone|dataSync` + fallback) in the merged code |
| **Scope creep** | JARVIS is a horizon, not a release | phases 0–4 = "useful"; anything else waits |

---

## 12b. Approval record (conditional approval received 2026-10-16)

| # | Clarification | Where it is now enforced |
|---|---|---|
| 1 | Supabase approved **conditional on verifying connection/auth/config** | verified live: connector authenticated, 2 projects listed (`shehzad-auto-tuning` ACTIVE_HEALTHY in ap-south-1, `supabase-erin-chair` INACTIVE); admin tools for migrations/functions/secrets available. Phase 0 asks you to approve a dedicated `fawads-ai` project in ap-south-1 |
| 2 | Same Gemini voice/persona on both clients, shared identity, synced context | `shared/identity/persona.md` + `identity.json` compiled into both clients; `conversation_turns` + rolling summary (§6) |
| 3 | Conservative consent; never bypass permissions | `confirm` row above + `tool_permissions` seeded per-tool; §11 of `docs/PHASE-0.md` tests it with no LLM present |
| 4 | Android stays at repo root; `desktop/` sibling; no restructure until build/CI/deps verified | §8 updated; Phase 0 modifies **zero** files under `app/` |
| 5 | Personal deny-list (banks, Easypaisa, JazzCash, wallets, brokers, OTP/2FA, password managers, financial UIs) + personal documents/excluded folders | §7.1 deny-list bullets + `shared/policy/{denylist,protected_paths}.json` |
| A | Real offline fallback; do not claim full offline AI | capability levels L0/L1/L2/L2b in `docs/PHASE-0.md` §1A — offline **voice** yes and measured, offline **agent** no |
| B | No permanent Gemini key in the APK; explain the strategy | §7.1 secrets bullet + `docs/PHASE-0.md` §1B (broker contract, B-1 token / B-2 relay spike, secret-scan build test) |
| C | Phase 0 = validation, protocol, repo, migrations, pairing, acceptance tests | `docs/PHASE-0.md` §2 (9 tasks), §3 (exact files), §5 (17 criteria) |

## 13. What I need from you to start

**Status: conditionally approved (2026-10-16).** Q1–Q5 and the A/B/C clarifications are answered and
encoded in §12b and `docs/PHASE-0.md`. Only two inputs remain before Phase 0 can start: the
`phone-sync` tree (P0-0) and your go-ahead to create the `fawads-ai` Supabase project in ap-south-1.

1. **Cloud:** Supabase (recommended — already connected) or a self-hosted Go/Node relay you own?
2. **Desktop voice vendor:** keep Gemini Live on the desktop too (consistent persona, one prompt), or
   desktop gets a different TTS voice?
3. **Consent default:** conservative (`confirm` for file writes + messages) or permissive?
   *My recommendation: conservative — flips to permissive per-tool later from the UI.*
4. ~~Phase 0 monorepo move~~ **ANSWERED (#4):** `app/` stays at the repo root, `desktop/` is a
   sibling, no restructure until build/CI/dependencies are verified on a reconciled tree.
6. **NEW, blocking (P0-0):** push your phone's working tree to a `phone-sync` branch before I create
   any cloud resource — `docs/PHASE-0.md` §4 has the commands. Your local copy currently holds code
   that was never committed (its own `MainActivity` update UI, extra voice/TTS modules), and it has
   the hardcoded key that must be rotated.
5. **Anything on the deny-list you want added by name** (specific apps/sites that must never be
   touched), and any tool you want hard-denied permanently.
