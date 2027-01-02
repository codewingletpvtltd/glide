# Second screen: plan and status

Glide works on a hidden second screen while the user keeps their own pointer, keyboard and app in front. Status of
2 January 2027, on the branch `feat/second-screen`. What was measured is in the
[design document](../specs/2026-12-31-second-screen-design.md); the approved plan follows below.

**The mode is off and not offered in Settings.** Today a task there can open apps, files and web pages and look at them.
It cannot click or type yet.

| Phase | Status |
|---|---|
| 0. Proof | **Done** |
| 1. See: screen, windows, pictures, memory | **Done** |
| 2. Safety and mascot | **Built, not finished**: last fixes not checked in the installed app |
| 3. Apple apps: clicking and typing | Not started |
| 4. Chrome | Not started |
| 5. VS Code | Not started |
| 6. Word, Excel, PowerPoint | Not started, needs a Mac with Office |
| 7. Release: switch, shortcut, texts | Not started |

## Done

**Phase 1**
- The hidden screen, held by a helper process that ends with Glide. It goes when no real display is left.
- Opening in a window of Glide's own, or asking for the user's. Unclear which window is new: none is taken.
- Windows return with their place and size after a task, a stop, quitting and a crash.
- Single screenshots instead of a stream, and rules for low memory.
- The speech model is let go after five idle minutes, which gives back almost 900 MB. This works in normal mode too.

**Phase 2**
- Sending, posting, paying and deleting always ask in this mode, whatever the request or the safety settings say.
  Unrestricted does not count there, so terminal commands are not offered either.
- A card is answered only by a real press on it. Return, Esc, "yes" and presses by software do nothing. It waits five minutes.
- The mascot, **Pilot**: its states, words, a pad with the steps, a live picture, Pause, Stop and a box to write in. It can
  be dragged, remembers its place on each display, follows the user and can hide until it is needed.
- Questions with ready-made answers in the pad. The hidden screen waits 30 minutes for an answer.
- Sign-in, codes and captchas: the window comes to the user's screen and goes back when they are done.
- An app that brings itself forward is sent back, twice at most. A pointer that gets onto the hidden screen comes back.

## To do before Phase 2 is finished

- [ ] Run the installed app again with the last fixes: `--eval-second-screen` with `task`, `mascot` and `handoff`. The
      hand-off check has never been run.
- [ ] A whole task with the AI in this mode, with a card, a question answered from the pad, and a stop.
- [ ] The mascot by hand: dragging, two displays, over a full-screen app, VoiceOver, Reduce Motion.
- [ ] A review of the last fixes: the gate looking at the right screen after a task, and five smaller ones.
- [ ] Write the results of Phase 2 into the design document.

## To do in the later phases

- [ ] **3.** Input routes with the safety gate and Never touch in front of them, checking what a step did, and the "use my
      mouse" card. Text that stopped half way must not simply be sent again.
- [ ] **4.** Chrome: changing the address of Glide's own window, and the user and Glide in Chrome at the same time. A link
      clicked in another app can open in Glide's hidden window.
- [ ] **5.** VS Code: a window of its own, and keeping it readable.
- [ ] **6.** Office.
- [ ] **7.** Switch in the menu and Settings, voice phrase, shortcut, setup text, README and the full test matrix.
- [ ] Any phase: open steps of saved tasks on the hidden screen, remembering "use your window" per app, menus in other
      languages than English.

## Known limits

- Finder and Chrome come to the front for 25 to 43 ms when they open a window. The user's app is brought back at once, and
  no key was lost in the tests.
- Not tested: one display only, unplugging, lid closed, lock, macOS versions other than 15.7.4, a pause at critical memory.

## Changed from the approved plan

- Screenshots instead of a shared capture stream, so the capture code for the user's screen stays as it was.
- The longest pause for memory is nine minutes, not ten: the AI gives up on a tool call after ten.
- In Phase 1 a task starts and then waits when memory is critical, where the plan had it not start.

## How to check it

- Tests: the command in [CLAUDE.md](../../../CLAUDE.md).
- On real apps, after `./build.sh`: `open -n -g -W --stdout out.txt /Applications/Glide.app --args --eval-second-screen task`.
  Parts: `task`, `task-crash` then `task-repair`, `mascot`, `handoff`, `speech`. Leave the Mac alone while one runs.
- To try the mode: `defaults write dev.glide.app secondScreen -bool true`, and `false` to turn it off.

---

# The approved plan

Approved on 31 December 2026. "You" is the owner of Glide. Kept as it was approved.

### Context

While Glide does a task, you can't use your Mac. It borrows the real cursor, types into the app in front, pastes through your clipboard and looks at your whole display. You want a mode where Glide works on a hidden second screen and your cursor and keyboard stay yours.

**Result:** a switch called **Second screen** (name can change). When it is on, any task that needs the AI runs on a hidden screen. When it is off, Glide works exactly as today.

**What we promise:** every step ends as *done and checked*, *waiting for you*, *refused with a reason*, or *unsure, please check*. Glide never takes your mouse or keyboard without asking.

**Not proven yet:** nothing here has run on a real Mac. macOS gives a login only one cursor and one active app, so background typing depends on each app. Phase 0 tests this before we build the feature, and each possible failure has a planned next step.

### Decisions

| Topic | Decision |
|---|---|
| Browser (your choice) | Glide opens its **own window in your everyday Chrome profile** (the last one used, or one you name). It never touches your windows or tabs. |
| Apps (your choice) | Apple apps, Chrome, VS Code, then Office. Released when all four pass. Slack is not in the plan (your decision, 31 December). |
| How you see and answer it (your choice) | A small **mascot** on your active screen shows what Glide is doing, asks you, and takes your answer (section 8). |
| How many tasks | One Glide task at a time. New requests join it or wait in the queue, as today. |
| Quick commands ("scroll down", "open Notes") | Run on **your** screen, as today, when no task is running. |
| Voice typing | Works in your app while Glide works. |
| Send, post, pay, delete | **Always ask in this mode**, also in Relaxed and Unrestricted, because you can't see the screen. |
| Private macOS features | Accepted. Apple has [no public way](https://developer.apple.com/forums/thread/842949) to add a virtual screen. Checked at each start; if missing, the switch is off and says why. |
| Terminal agents (Claude Code, Codex) | Stay on your screen in the first release. The start card says so. |

### Design

#### 1. One place decides where a task runs
- New `TaskPlace` (`yourScreen` or `secondScreen`) is set when a new task starts in `App.startAgent` and stays fixed until it ends. Changing the switch mid-task applies to the next one.
- New `TaskDesktop` implements the existing `Desktop` protocol and forwards to `MacDesktop` or the new `SecondScreenDesktop`. Only `Agent` and `Tools` get it. Quick commands keep using `MacDesktop`.
- The safety gate, `Hold`, `Planner`, `Patience`, Chat and queue are reused. `SafetyGate` already takes its rules as closures, so the stricter rules are passed in by place.
- The mode adds its own prompt text to `Agent.settings`. A change there already restarts the AI session with a recap.

#### 2. The hidden screen
- New Objective-C target `VirtualDisplay`, next to `ObjCExceptionCatcher`: finds the classes at run time, checks their shape and catches exceptions.
- 1440 × 900 at 1x, created when the task starts. After the task it stays 2 minutes for follow-ups, or longer while a question is open (section 8), then goes.
- Placed so that it touches your display only at a corner. If your cursor still gets there, it is put back.
- Hidden from the rest of Glide: `Displays.connected()` and every `NSScreen.screens` use leave it out.
- Glide's windows there are really visible to macOS, so element reading, hit tests and Never touch keep working by position.

#### 3. Getting a window onto it
`open` in this mode opens without activating, finds the new window, and moves it to the hidden screen.

| Case | What happens |
|---|---|
| App can open another window | Glide gets a new one |
| App has only your window (often Calendar) | Card: "Use your Calendar window? It comes back when I'm done." Can be remembered per app |
| Window appears that Glide did not cause | Moved back to your screen |
| Glide can't tell which window is new | Refused; it never guesses |

- A window is known by process, launch time and window number, never by title.
- At the end, borrowed windows return to their old place and new ones go behind your windows. Apps Glide started that have no window left are asked to quit, never forced.
- Original positions are saved in `~/.glide/second-screen.json`, so a crash is repaired at the next launch.

#### 4. Input: first route that applies

| Step | 1st | 2nd | 3rd |
|---|---|---|---|
| Click | Accessibility press | Click sent to that app only | Ask for your screen |
| Type | Insert or set text through Accessibility | Keys sent to that app only | Ask |
| Return, shortcuts | Default button or matching menu command | Keys sent to that app only | Ask |
| Scroll | Scroll sent to that app only | Scroll bar value | Ask |
| Drag, hover, right-click | Sent to that app, only where tests passed | Ask | |

- Never used here: the clipboard, the global event tap, `SilentPress.press` (it brings the app forward) and cursor warping.
- A later route runs only if the earlier one **certainly did nothing**. If unsure, Glide says so and does not repeat it.
- Text is read back with the existing `readBack`. If the field changed since Glide last read it, nothing is typed.
- Sending to one app uses Apple's public call first, then the private one [Cua describes](https://cua.ai/blog/inside-macos-window-internals) if Phase 0 shows it is needed.

#### 5. You and Glide in the same app (mostly Chrome)
Keys sent to an app go to *its* active window, which may be yours. So:
- **You are in that app:** Glide only uses routes tied to its own window: Accessibility press and set text, and Chrome's scripting to open a window or change its address by window id.
- **Real keystrokes needed:** Glide waits until you switch to another app and shows "Waiting for you to leave Chrome". After 60 seconds it offers a card: use my screen, keep waiting, or skip.
- **You touch Glide's own window:** the task pauses.
- **You click Chrome in the Dock and macOS picks Glide's hidden window:** Glide raises your own window, so your typing never lands in the hidden one. If you have none, it offers to show you Glide's.

#### 6. When a step needs the real mouse
Card: "Glide needs your mouse for one step: dragging the file." **Use it now / Skip**. On yes, `MacDesktop` does that one step, then your app and cursor are put back. A yes covers one step only.

For sign-in, codes or captchas, the existing `handoff` moves the window to your screen. You finish, click Done, and it goes back. Glide never answers macOS permission or password prompts.

#### 7. Approvals and controls
- In this mode a card is answered only by **clicking it, or ⌃⌘Return to reach it and then answering**. Plain Return, Esc and "yes" do nothing, because you may be typing elsewhere. `ScreenUI.confirm` already supports this (`requireHardwareEvent`, `disableShortcuts`), as terminal agents use it.
- A card waits 5 minutes, then the step is skipped and listed at the end. After a yes, the gate checks the target again, as today.
- Your clicks, keys and Esc no longer pause the task. Stop: the mascot, menu, "stop" by voice, or the existing ⌃⌥. shortcut.
- `FocusGuard`: if an app brings itself forward and you did not cause it, your app is restored. After the second time in a task, that app needs your screen.

#### 8. The mascot
A small floating character on **your** screen, based on Glide's paper plane. In this mode it replaces the bar, so there is one place to look. With the mode off, today's bar stays as it is.

**What you see**

| State | Mascot | Words beside it |
|---|---|---|
| Ready | Resting | None |
| Working | Flying gently | "Chrome: filling the form" |
| Needs you | Waves once, one sound, badge | The question |
| Waiting for an app | Hovering | "Waiting for you to leave Chrome" |
| Paused, or low memory | Landed | "Paused" and why |
| Done, or a problem | Lands, with a tick or a warning sign | The result, or what went wrong |

**Where it sits**
- It moves to the display you are using, and shows on every desktop and over full-screen apps.
- Drag it anywhere; it remembers its place on each display. It never moves while a question is open or your pointer is on it.
- Right-click: Hide until needed, Reset position, Stop, Settings. It comes back by itself when Glide needs you.

**Click it to open the pad:** a small panel with the current step, a scrollable list of steps, a live picture of the hidden screen, Pause, Stop, and a box to type or speak to Glide.

**How it asks you**

| Glide needs | What you get | What happens next |
|---|---|---|
| **Permission** (send, pay, delete, use your window or mouse) | The existing card, opened beside the mascot: what, where, and the allow and refuse buttons | That one step runs or is skipped |
| **Information** ("Which address?") | The question, ready-made answers when there are some, and a reply box | Your answer goes to Glide and the same task continues |
| **Sign-in, password or code** | "Sign in here", with **Show window**. Never a text box, because what you type there goes to the AI | You finish in the real window and click Done |

**Rules**
- It never takes your keyboard. You type in it only after you click it.
- Typing "yes" in the reply box does not approve a permission; only its button does. The buttons ignore clicks for the first 0.4 seconds, so a click already on its way can't approve.
- One question at a time. After about a minute without an answer, the existing notification appears.
- A permission waits 5 minutes, then the step is skipped. An information question keeps the hidden screen open for up to 30 minutes. After that the windows are put back, and your answer still continues the task.
- Glide never sees or clicks the mascot, as with its other windows today.
- The window is only as big as the mascot. OpenAI's pet has reported bugs from [covering the whole display](https://github.com/openai/codex/issues/64513) and [becoming impossible to drag](https://github.com/openai/codex/issues/41513), so both are tested here.
- It works with VoiceOver and the keyboard (⌃⌘Return reaches it), stands still with Reduce Motion, and never shows a state by colour alone.
- Drawn in code, with no video. Still when resting. Limits: 15 MB, and under 1% of one processor core while resting.

**The look is yours to choose:** I show you three drafts as pictures before any of it is built.

#### 9. Memory
Nothing is reserved in advance, and each part exists only while needed.

| Part | Rule |
|---|---|
| Screen pictures | About 16 MB (3 frames at 1x) instead of about 85 MB today on your built-in display (both calculated). Stopped while waiting |
| Hidden screen | Exists only for the task, an open question, and 2 minutes after |
| Live picture in the pad | Only while the pad is open, 2 pictures a second |
| Whisper speech model | Unloaded after 5 idle minutes, as the Kokoro voice already is; loaded again on the next key press |
| Glide's 1.2 GB peak | Measured and explained in Phase 1 |

New `MemoryGuard` listens to macOS memory pressure:
- **Normal:** work as usual.
- **Warning:** smaller and fewer pictures, caches dropped, models unloaded, no new apps opened.
- **Critical:** finish the current step, pause and tell you. Continue after 30 seconds of normal, stop cleanly after 10 minutes. A new task does not start.

**Limit:** Glide controls its own memory and what it opens. It can't stop other apps from filling the Mac.

#### 10. Failure cases

| Case | Behaviour |
|---|---|
| Screen can't be created | Task does not start. Offer "Use my screen this time" |
| Display plugged in, unplugged or resized | Pause, read positions again, continue |
| Lid closed with no other display | Pause and remove the hidden screen, so it can't keep the Mac awake |
| Lock, sleep, user switch | Pause as today; look again before the next step |
| App hangs, quits or crashes | Every call has a timeout; report it; never repeat a send |
| Glide crashes | macOS removes the screen; windows are restored at next launch |
| Full screen requested | Refused; a full-screen window gets its own desktop |
| Saved tasks | Open steps use the hidden screen, commands run as today, Ask steps follow the mode |
| Learned step replays (`Routines`) | Off in this mode, because they replay positions |
| "What's on my screen?" | The first message includes one labelled, look-only picture of your screen |
| `system` tool | Lock, sleep and anything aimed at the app in front are refused |
| Permission removed | Pause with a plain message |

### Phases

Each phase is its own pull request, hidden behind `Prefs.secondScreen` (off) until Phase 7. Each ends with every step in `CLAUDE.md`.

| Phase | Build | Done when |
|---|---|---|
| **0. Proof** | `--eval-second-screen` in `main.swift`, like the existing `--eval-windows`. Blank content only, no AI | Results table filled for every installed app; you decide go or change |
| **1. See** | `VirtualDisplay`, `TaskPlace`, `TaskDesktop`, capture, window placing and return, `MemoryGuard`. Mascot drafts for you to choose from | Right window every time; cursor and app in front never change; windows return after a forced crash |
| **2. Safety and mascot** | Place-aware gate and probe, Stop, takeover rules, `FocusGuard`, the mascot with its pad, cards and replies | Return, Esc and "yes" typed elsewhere never approve; every kind of question can be answered from the mascot and the task continues; it never takes the keyboard; all existing gate tests unchanged |
| **3. Apple apps** | Input routes, checking results, "use my mouse" card | Passes the release bar below |
| **4. Chrome** | Own window in your profile, address by window id, same-app rule | Passes, including while you type in Chrome |
| **5. VS Code** | Keeping hidden Electron apps readable | Passes |
| **6. Office** | Word, Excel, PowerPoint | Passes. **Not installed on this Mac**, so it needs a Mac with Office |
| **7. Release** | Switch in menu and Settings, voice phrase, shortcut, setup text, README, CHANGELOG | Full test matrix passes in the installed app |

**Phase 0 questions, and what we do if the answer is no**

| Question | If no |
|---|---|
| Can the screen be created and removed cleanly, with one and two displays? | Stop. Return to the 27 December draft (working behind your windows) and ask you |
| Do apps keep drawing and stay readable there? | Same |
| Does Accessibility press and set text work without the app coming forward? | That app always asks for your screen; if most fail, stop and ask you |
| Do clicks and keys sent to one app arrive, and is no key of yours lost? | Accessibility and menus only, for that app |
| Can Chrome open a window in your profile without coming forward? | Accept a short flash with your app restored, or ask you about a separate Glide profile |
| Is the added memory within the limit below? | Lower size and frame rate, then measure again |

**Release bar per app group** (proposed numbers), judged by reading the app itself, not Glide's own report:
- 200 steps while someone types elsewhere: at least 90% done, at most 2% unsure
- 0 actions in the wrong window, 0 lost or misplaced keys, 0 clipboard changes, 0 false "done"
- 0 double sends when the app is slow, hangs or is killed mid-step
- Stop works within 1 second
- Glide adds at most 150 MB, and does not grow over 50 tasks in a row

### Files

**New,** in `Sources/Glide/SecondScreen/`: `TaskPlace`, `TaskDesktop`, `SecondScreenDesktop`, `SecondScreen` (create, place, remove), `WindowKeeper` (own, borrow, return), `AppInput` (routes), `ChromeWindow`, `FocusGuard`, `MemoryGuard`, `Mascot` (its states, as plain testable logic), `MascotView`, `MascotPad`. Plus `Sources/VirtualDisplay/`.

**Changed**

| File | Change |
|---|---|
| `Desktop.swift` | Move screen capture into a shared `DisplayCapture`, with no change in behaviour, as its own commit |
| `SafetyGate.swift` | `AXProbe.target` takes the target app from the task's place, not always the app in front or a `MacDesktop` |
| `ElementReader.swift` | Read a chosen window, not only the app's focused one |
| `Tools.swift`, `Agent.swift` | Mode's prompt and tool rules; `handoff` moves the window; `point` is off |
| `App.swift` | Set the place, takeover, Esc, dictation, clean-up |
| `Displays.swift`, `ScreenUI.swift`, `MenuPanel.swift`, `Settings.swift`, `Shortcuts.swift`, `SpeechModels.swift` | Hide the screen from lists; open cards and replies beside the mascot; switch, shortcut; unload Whisper |
| `Package.swift`, `build.sh` | New target; the Automation permission text must also mention Chrome |

**Reused:** `ScreenUI.confirm` and `handOver` (the cards), `AnswerChoices`, `SafetyGate.isAnswer` (an answer continues the task), `notifyOfQuestion`, `AXAccess`, `CarefulDesktop`, `MenuPath.find`, `NeverTouch`, `KeepAwake`, `ConfirmWait`, and `OutsideControl` as the pattern for stricter rules.

**Docs:** new spec `docs/superpowers/specs/2026-12-31-second-screen-design.md`. The 27 December draft gets a note that this replaces it, except as the Phase 0 fallback. If code is taken from Cua (MIT), add its notice.

### Verification

1. **Unit tests** with a fake desktop, like those in `Tests/GlideTests`: route choice, same-app rule, place fixed during a task, card rules, mascot states and replies, window return, memory states, failed screen creation. Each fix gets a test that fails without it.
2. **Full test run** with the command in `CLAUDE.md`, and a separate agent's review for hangs, crashes and edge cases.
3. **Installed app** (`./build.sh`): `--eval-second-screen`, then real tasks per app group while you type in another app, and in the same app.
4. **Situations:** one and two displays, unplugging one, lid closed, lock and sleep, hung app, forced crash, VoiceOver, Reduce Motion, mascot over a full-screen app and during a window screenshot, low memory (`memory_pressure -S -l warn`), macOS 14, 15 and the current version.
5. **After each run:** no new file in `~/.glide/reports`, memory compared with `footprint`, and a plain list of what was not run on a real Mac.

### Limits you should know
- It is **not a sandbox**: same files, accounts and logins.
- Google Docs and Sheets, games and drawing apps often need real keys or the mouse, so Glide will wait or ask more there.
- Sound from the hidden screen still plays on your Mac.
- Adding or removing the screen may make your displays flicker for a moment.
- A macOS update can break it. The start check then turns the mode off, and Glide still works the normal way.
