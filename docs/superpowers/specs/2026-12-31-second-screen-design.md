# Glide second screen: design and Phase 0 results

Date: 31 December 2026. Status: Phase 0 (proof) done, Phase 1 started. Nothing here is in the product yet: only
`--eval-second-screen` uses it.

Replaces the [27 December background control draft](2026-12-27-background-control-design.md), which stays as the fallback.

## What it is

A mode in which Glide works on a hidden display while the user keeps their pointer, keyboard and front app. The user
sees it and answers it through a small mascot on their own screen.

## Phase 0: how it was tested

`Glide --eval-second-screen <part>`, started with `open -n -g -W /Applications/Glide.app --args ...` so that it has
Glide's own permissions. A window of the test's own is in front and gets real key presses, as if the user typed. All
else happens in windows the test opened, with blank content. Results are read from the app itself, not from Glide.

Mac: M4, 16 GB, macOS 15.7.4, two displays. Two to six runs per app, so this shows what is possible and not how reliable
it is. The release bar in the plan (200 steps per app group) still has to be met.

## Results

| Question | TextEdit | Finder | Chrome | VS Code (blank copy) |
|---|---|---|---|---|
| Opens without coming forward | Yes | Yes | No, in front for 24 to 40 ms | No, 22 to 23 ms |
| Keeps drawing | Yes | Yes | Yes | Yes |
| Press by Accessibility | Not tried | Not tried | Yes, but no effect in 1 of 6 runs | Not tried |
| Text by Accessibility | Yes | Not tried | Yes, by setting the whole field | No |
| Click sent to the app | Yes, once told it is active | Yes, once told it is active | Yes | Sent, not measured by itself |
| Keys sent to the app | Yes | Not tried | Yes, also rich text and Return | Yes |
| Scroll sent to the app | Yes | Not tried | Yes | Not tried |
| Menu command | Yes, once told it is active | Not tried | New Window: yes | Not tried |

Notes, Calendar and Mail were only opened, placed, looked at and closed: all three drew and could be read there.

- The hidden display came up in 0.2 to 0.6 seconds, at a corner of the user's displays, and went in under 0.4 seconds.
- In every run that ended by itself, no key of the user's was lost, the clipboard was not touched and Glide did not move
  the pointer. Whether a key pressed in the 20 to 40 ms in which Chrome or VS Code is in front gets lost was not measured.
- Killed in the middle, the display and its process were gone at once, and the window was back at its old place and size
  on one of the user's displays.
- Apple's public call was enough for every click, key and scroll that worked. The private function that is needed is the
  one that tells an app it is active (`SLPSPostEventRecordTo`).
- The test process grew by about 20 to 50 MB with the display and pictures. This is not yet the memory of a real task.

### The user and Glide in Chrome at the same time

| Glide does in its own window | Result |
|---|---|
| Press a button, set a field, scroll | Works. The user keeps the keyboard and every key |
| Insert at the caret by Accessibility | Does nothing, and took the keyboard once in two runs. Not to be used |
| Click | Works, but takes the user's keyboard |
| Keys | Land in the **user's** window |

The last two were measured before the refusals below were added. The test now checks that both are refused.

So `AppInput` refuses clicks, keys and "you are active" for the app the user is in, and asks before every key which window
will get it.

## Found on the way, and what it means for the design

| Found | So |
|---|---|
| macOS keeps a virtual display that was moved until the process that made it ends | A small process of its own holds the display. It ends when Glide quits or crashes |
| `CGDisplayIsActive` answers -1 for a display that has gone | Ask the list of active displays. `Desktop.perform` compares with 0 and so does not notice an unplugged display there; its next check, of the display's bounds, does |
| An app behind others ignores clicks and switches off its menu commands | Tell the app it is active first, and that it is not afterwards |
| Chrome comes forward for a moment when it opens a window | Give the front back at once. Open windows seldom, and never while the user is in Chrome without saying so |
| Chrome moves a window in steps while `AXEnhancedUserInterface` is on | Switch it off for the move, and use a window's place only once it has stopped changing |
| A new window can be mistaken for one the user opened | The product takes one only if exactly one is new, nobody clicked and the user is not in that app; else it asks |
| Mail did not quit while a dialog of its own was open | Report an app that stays open; never force it |
| An app can ask for a password as it starts | Notice it, stop and hand over to the user |

## Scope

Apple apps, Chrome, VS Code and Office. Slack is not part of it, by decision of the owner on 31 December 2026.

## Phase 1: opening and looking

Behind the hidden setting `secondScreen` (off). A task opens apps, files and web pages on the hidden screen and looks at
them. Clicks, keys, scrolling and menus there are refused until they have their own safety checks (Phases 2 and 3).

Decided while building:

- Pictures are single screenshots, not a stream: nothing is recorded or kept between steps, and the capture code for the
  user's screen is unchanged. The plan had a shared stream.
- An app that is running must open exactly one new window, or none is taken. If it cannot open one, the user is asked
  to lend theirs. A click or a modifier key of the user's in that app at that moment also means that none is taken.
- Learned steps, early steps while speaking, `point`, `handoff` and most of `system` are off in this mode.
- At a memory warning no further app is started. At a critical level the task pauses, for nine minutes at most, because
  the AI gives up on a tool call after ten.
- The process that holds the screen ends when no real display is left, and moves the screen when displays are rearranged.

Seen in the installed app on 31 December 2026 (macOS 15.7.4, two displays):

| What | Result |
|---|---|
| Right window for a file, a Finder window and a Chrome window | Yes, each time |
| Keys the test typed meanwhile, clipboard, pointer | None lost, not touched, not moved |
| App in front | **Changes for 25 to 43 ms** when Finder or Chrome opens a window, also through Chrome's menu. TextEdit never did |
| Windows return with their place and size | Yes, 1 to 2 s for three windows |
| After a forced crash | Screen gone and window at its old place. macOS had put it back by itself, so moving it was not needed |
| Stop while the screen is being made | None stays behind |
| Memory of the process | 25 MB with the screen in use |

Glide's memory: the speech model Whisper Large Turbo held 878 MB for as long as Glide ran, outside the figure that
Activity Monitor shows for Glide. This is the likely cause of the 1.2 GB peak; the peak itself was not reproduced. The
model is now let go after five idle minutes, and the next recording loads it again: 1.7 s for the first words, with the
loading done while the user speaks.

The mascot is **B, Pilot**, chosen by the owner on 31 December 2026 from [three drafts](2026-12-31-mascot-drafts.png).

Still open:

- `AppInput.type` does not say how much it sent before it stopped, so a caller must not simply send the text again.
- `AppInput` has no safety gate or Never touch check of its own. Its first caller must put both in front of it.
- Menus are found by their English names. In another language Glide asks for the user's window instead.
- Open steps of saved tasks still run on the user's screen.
- "Use your window" cannot be remembered per app yet.

## Not tested

- A whole task with the AI in this mode, the card that asks for a window, and a pause at critical memory: only their parts.
- Word, Excel and PowerPoint: not installed on this Mac.
- One display only, unplugging, lid closed, locking, other versions of macOS, typing in Notes, Mail and Calendar.
