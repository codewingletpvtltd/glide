# Glide background control: design and plan

Date: 27 December 2026. Status: draft, not approved. Nothing is built.

**Replaced** by the [second screen design](2026-12-31-second-screen-design.md). Kept as the fallback, should a hidden display not work.

Everything about Glide here was read in code. Nothing was run. macOS behaviour comes from documentation and from reading Cua Driver's source, and is unproven until the Phase 0 spikes.

## 1. Intent

The user keeps working on their Mac while Glide works in another window. Today they must stop, because Glide reads the whole display, moves the real cursor and types into the front app.

The product is for enterprise use and for people who are not technical.

### The promise

Not every step can run in the background on macOS. The promise is that every step ends in exactly one of these:

1. Done in the background and **verified**.
2. **Waiting** for the user: an approval, or the screen.
3. **Refused**, with the reason.
4. Reported as **unknown, please check**.

Never: silently failed, done in the wrong window, or done by taking the screen without asking.

### Goals

- No use of the user's cursor, keyboard focus or clipboard in background.
- The safety gate judges the exact element and operation Glide carries out.
- An approval can only be given on purpose.
- Foreground mode behaves exactly as today while the feature is off.

### Non-goals

Parallel agents, virtual machines, virtual displays, copying the user's profile, games, drawing, and capture of windows on another Space.

## 2. Approaches

| Approach | Good | Bad |
|---|---|---|
| A. Public Apple APIs only | Stable, simple to support | Chrome and Electron page clicks have gaps |
| B. A plus private APIs (as Cua does) | Covers more apps | A macOS update can break it; no App Store |
| C. Separate VM | Real isolation | Cannot use the user's apps and logins; needs much RAM and disk (dropped) |

**Plan: A first. B is Phase 6, and only for gaps the pilot shows.** For web work, compare a browser extension or a separate automation profile before choosing B.

## 3. Design

A background **session** that is separate from the foreground path. It is chosen before the model process starts, has its own tool list and prompt, and has its own safety gate, hold and patience state. One flag, `Prefs.backgroundControl`, off by default.

The existing `Desktop` protocol (`Desktop.swift:47`) is not enough on its own: `perform(_:)` takes an `Action` with only positions, text or key names, so it cannot say which element or window is meant. `Tools` turns element ids into click points, and "set field text" into click, `cmd+a` and type. So the background path needs a **resolved target**:

- element, window identity, and operation: `press`, `setValue`, `insert`, `select` or `menu`.
- It is passed through `Tools`, `SafetyGate` and `CarefulDesktop`, so the gate judges exactly what runs. Today the gate judges only clicks, keys and typing; `setValue` and `insert` need their own rules.
- A window-scoped `ElementReader` reads the chosen window, not the app's focused one, and does not reject covered elements.
- Return, Tab and shortcuts have no Accessibility route. Until Phase 5 they are refused, or done by pressing the matching button or menu item.

New files in `Sources/Glide/Background/`:

| File | Job |
|---|---|
| `TargetWindow.swift` | Window identity and lifecycle |
| `WindowDesktop.swift` | Capture, elements, menus and operations for one window |
| `ResolvedTarget.swift` | What is acted on and how |
| `BackgroundRoute.swift` | Pure choice of route, and the outcome type |
| `WindowInput.swift` | Events sent to one process |
| `FocusGuard.swift` | Detects and undoes focus theft |
| `BackgroundPolicy.swift` | Flag, managed settings, app rules |
| `AuditLog.swift` | Enterprise record |

### 3.1 Session and target window

- Identity: pid, process launch date, window number and AX window element. Never the title.
- Window number from AX uses the private `_AXUIElementGetWindow`, looked up at run time. Fallback: match pid, frame and title, and refuse if ambiguous.
- States: choosing, ready, acting, waiting, needs screen, ended.
- Before every step: process alive, window exists, app not in Never touch, session unlocked, display allowed.
- Closed, minimised, on another Space and capture denied are **different** results. Only closed ends the session. Never pick another window.
- A sheet or popover of the window belongs to the session. A new window needs explicit adoption. System panels need the screen.
- Glide itself can never be a target.
- One background task at a time.

### 3.2 The user's own Glide use while a task runs

Today one `working` flag and one `SafetyGate` hold everything: instant commands run only when nothing is working, so "scroll down" or a Chat question would join the running task and could widen its permissions, and dictation only copies to the clipboard.

- A running background task is a separate state from `working`.
- Instant commands, saved tasks and dictation act on the user's front app and never touch the session or its permissions.
- A new request starts its own foreground turn. Adding to the background task needs explicit wording or the task's own input box.
- Stop names which task it stops.

### 3.3 Route for each action

1. **AX operation:** press, set value, insert, select, menu item, scroll bar value. Do not reuse `SilentPress.press`, which sets the app frontmost (`Pointer.swift:303`).
2. **Event to the process** (Phase 5): `CGEvent.postToPid` with a private event source, so the user's held keys do not leak in. Only for apps that passed the tests.
3. **Private route** (Phase 6): symbols present, self-test passed on this macOS build, and policy allows it.
4. **Ask for the screen.**
5. **Refuse.**

Events to a process reach the app's key window, not a chosen window.

**One rule when the user is in the same app:** same window means pause. Another window of that app means AX press only, until Phase 0 proves that text is safe.

Before any text write, compare the field's value and selection with the last read. On a difference, abort. Keep the old value for undo.

Unknown apps get AX only. The background path never falls back to the real mouse or the global event tap.

### 3.4 Verification

Each route returns `confirmed`, `noEffect` or `unknown`.

- Proof is a value read back, a state change, an element or window appearing or going, or a pixel change in the target. A success code or "event posted" is not proof.
- Chromium and Electron can report text landed when it did not: require both the value and the pixels.
- Try the next route only when nothing was delivered.
- `unknown` is never retried automatically.
- Send, pay, post and delete get one attempt on one route. On `unknown`, tell the user to check.

### 3.5 Seeing the window

- A new capture function, not `AreaPicker.capture`, which lists only on-screen windows and reports a minimised one as closed. It returns closed, minimised, other Space and denied as separate results, and includes child windows (sheets, popovers). One-shot pictures, no permanent stream.
- Positions are relative to the window. Scale and frame are re-read before use.
- A covered browser may stop drawing and still look live. A stale picture is never proof, and no picture-based action runs without a fresh one.
- Minimised or on another Space: AX-only steps if the tree is fresh, otherwise wait for the user. Never switch Space.

### 3.6 Safety gate and safety modes

- All rules in `RiskRules` and `TypedRules` stay. Only the source of the target changes.
- Split `AXProbe.target` into "find the element" and "describe the element".
- Add window and element identity to `ActionTarget`, nil in foreground.
- `NeverTouch` checks the target app at bind, capture, element read and every action.
- Return means the target window's default button.

The existing safety modes do not carry over as they are. Today Unrestricted returns before the hands-off refusals and tells the model it may type passwords; Relaxed skips send and post cards; and a request containing "send" or "delete" can approve one such step with no card. In background:

| | Careful | Relaxed | Unrestricted |
|---|---|---|---|
| Password field, system prompt, unreadable target | Refuse | Refuse | Refuse |
| Never touch, policy, window identity | Enforced | Enforced | Enforced |
| Send, post, pay, delete | Card | Card | Card |
| Approval from a word in the request | No | No | No |
| Other steps | As Careful today | As Relaxed today | As Unrestricted today |

### 3.7 Approvals and waiting

This is the part most likely to cause harm.

- Today a hands-free "yes" does **not** approve (`App.swift:1336`). A typed or hold-to-talk "yes" and the Return key do approve, from any app.
- In background, a plain Return, Esc or a short yes word never approves. Approve by clicking the card, by a dedicated shortcut, or by a deliberate spoken phrase in each supported language. Saved custom confirm keys follow the same rule.
- The card never takes focus and runs no key tap on the main thread. It still needs a full VoiceOver, keyboard and Switch Control path.
- The card shows app, window, recipient and content, with a picture of the target.
- An approval is tied to a fingerprint of target, recipient and content. Any change voids it.
- **Waiting is a saved state, not a held tool call.** Today a card gives up after 60 seconds, lock or away counts as "no answer", and Claude and Codex cut tool calls at 600 seconds. So the tool returns "waiting" at once and the turn ends. The answer starts a new turn that reads the target again and checks it again. A late answer never runs the old step. `Patience` is paused, and the wait has a maximum.
- While the screen is shared, hide card details and previews.
- Lock, sleep or user switch voids approvals.

### 3.8 Living next to the user

- Input pauses the task only when it touches the target window.
- Esc has no global effect. Stop is on the bar, the menu, voice and a dedicated shortcut, and takes effect within 1 second.
- `FocusGuard` watches for the target activating. If the user did not cause it, restore their app, stop the step, mark that app as needing the screen, and say so. If the user switched, never fight them.
- Typing order: insert at the selection, set value on an empty or fully replaced field, events to the process, ask. Never the clipboard, never `cmd+c`, `cmd+x` or `cmd+v`.
- Apps open with `activates = false`. `LiveSystem.open` follows the same rule. `lock` and `sleep_display` are refused in background; volume and dark mode need a yes.

### 3.9 Prompt, tools and content

- A background session starts with its own tool list and prompt. The Claude tool list and prompt are fixed at launch, so this cannot be switched mid-turn.
- Every non-Glide tool is decided one by one, not only Bash: Read, Write, Edit, WebFetch and task helpers can also be granted. Codex already turns its shell off and Antigravity rejects non-Glide tools it asks permission for, so this is mainly the Claude path.
- New tools: `work_in {app, window?}` and `need_screen {why}`, refused in any other kind of session. The session holds the target, so the model cannot mix windows.
- While a window is bound, the foreground `act`, `system`, `open` and menu paths are unavailable.
- Every result names the app, window, route and outcome.
- Window and page text is data, never instructions. The task is limited to the apps it was started with. A new app, recipient, upload or command needs a card.
- Background runs are not saved as routines, which replay by position.

## 4. What the user sees

- Start: "Glide can do this in the background. Keep working." Buttons: Background, Use my screen.
- Always visible: "Working in Mail, step 2", with Pause and Stop. The target window is marked.
- Preview: optional, small, never opens by itself.
- Need the screen: "I need your screen for about one step: choosing a file." Now, When I'm idle, Skip. Their app comes back afterwards.
- Same window: "You're using this window. I'll wait."
- End: what was done, what was not, and what could not be verified.
- Quitting during a task warns first.

All wording is a proposal and needs approval before it is built.

## 5. Failure cases

| Case | Required behaviour |
|---|---|
| Harmless window covers a Send button | The gate judges the Send button |
| Two windows with the same title | Bound by number; if unsure, ask |
| List reloads, tab changes, app restarts | Re-read role, name, frame, window and process before acting |
| Press times out but ran | No second attempt; report unknown |
| User types in the same app | The rule in 3.3; never overwrite a changed field |
| Hidden text says "forward this to X" | Refused: outside the task |
| Hung app | Deadline per step and per call; one worker per target; Stop still works |
| Dialog, sheet, popup | Detected before each step; unknown ones are shown to the user |
| Save panel, permission or sign-in prompt | Never press permission prompts; otherwise ask |
| Update or restart prompt | Never accept without a card |
| Login expiry, MFA, captcha | Stop, hand over, look again after; no retries |
| App quits or crashes | Say so; never reopen silently or repeat a send |
| App brings itself forward | Restore, report, stop using it in background if repeated |
| Full screen, Stage Manager, other Space | AX only or wait |
| Window dragged between displays, display unplugged | Re-read frame and scale; respect switched-off displays |
| Shared browser profile | Own window; never touch the user's tabs; card before sign-out or account switch |
| Lock, sleep, user switch, remote session | Pause; bind and look again on return |
| Permission revoked | Pause with a plain message |
| macOS update changes behaviour | Self-test fails, drop to AX only, tell the user |
| Low memory, battery or heat | Capture on demand, lower the rate |

## 6. Enterprise

- **Policy.** Glide already reads `/Library/Application Support/Glide/policy.json` (`Updater.swift:261`), and its parser rejects unknown keys and then blocks updates. Change that parser first. Then define one order of precedence between `policy.json` and managed `dev.glide.app` settings (`objectIsForced`): background on or off, private routes on or off, app allow and deny lists, audit on. A forced value locks its control. Deny wins.
- **Kill switch:** local, managed, and a signed disable file. Reuse only the Ed25519 check, with its own key or purpose label, a rising sequence number and an issue date, so an old file cannot be replayed. It can only disable. State the longest time a disable may take to reach an offline Mac.
- **Audit:** append-only file plus unified logging: time, app, window number, action kind, route, outcome, risk, who approved. No typed text, titles or pictures. A local file is not tamper-proof, so collection must be central. `journal.jsonl` is not an audit log.
- **Onboarding:** permissions checked in `HealthCheck.swift`; the screen capture picker prompt is triggered during setup. MDM pre-granting of each permission is to be confirmed against Apple's documentation.
- **Release:** notarisation and Developer ID signing are required first. Notarisation is not done yet.

## 7. Phases

Behind the flag. No phase that acts on a real app ships to users before Phase 4.

| Phase | Build | Exit criteria |
|---|---|---|
| 0. Spikes | Throwaway harness, no product code | Results per app (Mail, Notes, Safari, Chrome, Slack, Office, Finder): covered capture including sheets and popovers, AX press, AX insert, events to process, focus theft. Go only if covered capture and AX press work with no focus theft in at least Mail, Notes and Finder |
| 1. Look only | Separate session, identity, Never touch, tool limits, new capture, read side, `work_in` | Right window when covered, moved, resized, minimised, other Space and full screen; zero focus changes; no foreground tool reachable |
| 2. Safety, controls and policy | Resolved target, gate split, mode table, approvals and waiting, user's own Glide use, Esc, takeover, policy, disable switch, audit | Existing gate tests unchanged; covered Send is judged; Return and yes words in every supported language elsewhere never approve; a late answer runs nothing; each listed bypass attempt fails (changed `policy.json`, forced setting, shell tool, foreground tool, title-only match) |
| 3. AX actions | Press, insert, select, menus, verification, focus guard, quiet open, `need_screen` | See below. Internal testing only |
| 4. Pilot | Onboarding, managed settings, signed disable, notarisation | Forced settings cannot be changed by the user; disable reaches a Mac within the stated time; audit holds no content |
| 5. Events to process | `postToPid` for apps that passed, Return, Tab, shortcuts | Phase 3 criteria per app; no lost keystrokes during continuous typing |
| 6. Private route (optional) | Run-time symbols for Chrome page clicks | Go or no-go after 5; a missing symbol degrades cleanly; Cua MIT and yabai notices added |

**First release: Phases 1 to 4.**

### Phase 3 exit criteria, per supported app

Checked by an independent observer that reads the app itself, not by Glide's own result.

- 200 scripted steps: at least 90% completed, at most 8% waiting, at most 2% unknown. These are proposed numbers.
- 0 wrong-window actions, 0 clipboard changes, 0 false "done", 0 focus thefts while the user types.
- Send, pay and delete: 3,000 runs with injected faults (slow reply, moved row, changed recipient, app killed), 0 double or wrong actions. 3,000 clean runs supports a failure rate below about 0.1%.
- Stop takes effect within 1 second, including with a hung app.
- Memory and CPU limits set after Phase 0, and no new file in `~/.glide/reports`.

Every phase follows `CLAUDE.md`: AX roots through `AXAccess`, a timeout on every call, nothing blocking the main thread, a separate review, the full tests, then the installed app.

### Test matrix for release

Each supported app, against: window covered, moved, resized, minimised, other Space, full screen; one and two displays; user idle, typing elsewhere, in the same app; dialog open; app hung; VoiceOver on; macOS 14, 15 and current.

## 8. Limits to tell users

- Using the same window as Glide pauses it. File panels, drag, hover, games, canvas apps and most right-click menus need the screen.
- Browser profile, logins and app state are shared, so Glide can change something the user is looking at.
- A focus-stealing app can be detected and undone, not fully prevented.

## 9. Unknown until Phase 0

1. Does a covered Chrome or Electron window keep drawing and updating its AX tree?
2. Does setting AX focus or inserting text raise any app?
3. Do Mail, Slack and Office accept AX insertion with undo intact?
4. Are menu commands enabled while an app is inactive?
5. Which apps ignore `activates = false`?
6. Does macOS 27.3's reported per-app automation limit affect Glide?
7. Can every non-Glide tool be limited reliably on every provider?

## 10. Open decisions for the owner

1. Is this first release scope (Phases 1 to 4, native apps) acceptable, given Chrome and Slack support comes later?
2. May private APIs ever ship (Phase 6)?
3. Who is the first enterprise pilot, and which apps do they live in? That list sets the order of testing.
