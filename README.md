<div align="center">

<img src="docs/images/icon.png" width="112" height="112" alt="Glide app icon">

# Glide

**Ask your Mac to do something, and watch it happen.**

A menu bar assistant for macOS that hears your request, looks at your screen, then clicks and types for you.

[![Latest release](https://img.shields.io/github/v/release/codewingletpvtltd/glide)](https://github.com/codewingletpvtltd/glide/releases/latest)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-required-555555)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue)](LICENSE)

[Install](#install) · [Use](#use) · [Terminal agents](#use-it-from-your-terminal-agent) · [Safety](#safety) · [Privacy](#what-leaves-your-mac) · [Help](#troubleshooting)

https://github.com/user-attachments/assets/19267b71-c91b-41af-8296-e1a7d3a49146

<sub>The Glide launch video (88 seconds)</sub>

</div>

## See how fast it is

Glide on [Human Benchmark](https://humanbenchmark.com), recorded live on a Mac and driven by Claude Code:

https://github.com/user-attachments/assets/0f5516a8-121d-4fa2-81c1-45304ee450fc

<p align="center"><sub>27 seconds: reaction time 184 ms, Aim Trainer 30 of 30, typing 1246 words a minute, sequence memory level 7</sub></p>

## Install

Open **Terminal**, paste this line and press Return:

```sh
curl -fsSL https://github.com/codewingletpvtltd/glide/releases/latest/download/install.sh | sh
```

No GitHub account is needed. The installer checks the download, installs Glide, opens it and tells you what is left to do. Run the same line again to update.

**You need**

- macOS 14 or later on a Mac with an Apple chip (M1 or later)
- An AI you already use: a Claude plan through [Claude Code](https://claude.com/claude-code), a ChatGPT plan through Codex, Antigravity, an API key, or a server of your own
- An administrator's password for this Mac, to switch on the first two permissions below

**Then** follow the setup guide that opens. It starts with something you can try right away, helps you connect your AI, and asks for these permissions:

| Permission | Used for | Needed |
|---|---|---|
| Accessibility (**Device Control and Data Access** on macOS 27, **System & App Protection Override** on macOS 27.3 and later) | Clicking and typing | Yes |
| Screen Recording (**Screen & System Audio Recording** on macOS 15 and later) | Seeing your screen | Yes |
| Microphone | Hearing you | Only to talk to Glide |
| Speech Recognition | Turning speech into text | Only to talk to Glide with Apple's speech recognition |

On macOS 27.3 and later the first one is not a switch: click **+**, choose Glide, then **Override System Protections**, not Choose Apps. With Choose Apps, Glide can't click or type.

A Mac managed by a school or company may not let you open Glide or switch these on. Ask the person who manages it.

<details>
<summary><b>Installer options</b></summary>

Add options after `sh -s --`, for example `... | sh -s -- --check`.

| Option | What it does |
|---|---|
| `--check` | Shows the installed and latest versions; changes nothing |
| `--list` | Lists the latest 10 releases |
| `--version X.Y.Z` | Installs that release (a downgrade also needs `--force`) |
| `--force` | Reinstalls, and ignores a policy file |
| `--rollback` | Returns to the version from before the last update |
| `--uninstall` | Removes the app; add `--purge` to also remove your data, settings, saved keys and permissions |
| `--cleanup` | Removes a second copy of Glide |
| `--dir FOLDER` | Installs into FOLDER |
| `--json`, `--quiet`, `--no-launch`, `--help` | For scripts and help |

Exit codes: 0 done, 1 failed, 2 wrong usage, 3 network, 4 checksum or signature, 5 unsupported Mac, 6 disk or access, 7 another install running, 8 the app there is not Glide, 10 update available, 11 not installed. Log: `~/Library/Logs/Glide/install.log`.

</details>

<details>
<summary><b>Install without Terminal</b></summary>

1. Download the zip from the [latest release](https://github.com/codewingletpvtltd/glide/releases/latest), unzip it and move **Glide** to **Applications**.
2. Open Glide. When macOS says it could not verify it, click **Done**, not Move to Bin.
3. Open **System Settings > Privacy & Security** and click **Open Anyway**.

</details>

> [!NOTE]
> Glide is not notarised by Apple, so the one-line install skips Apple's malware check. Install it only if you trust this project. You can [read the script](scripts/install.sh) first.

## Use

| You do | Glide does |
|---|---|
| Hold **⌥Space** and speak, or tap it and type | Carries out your request on screen |
| Hold **right ⌥** and speak | Types exactly what you say |
| Turn on **Hands-free** | Acts when you speak to it. Talk over it to stop its voice |
| Press **Esc** | Pauses. Press again to stop |
| Say "scroll slowly" | Scrolls at reading pace |
| Say "the app above Claude" | Brings that window to the front |
| Turn on **Don't interrupt** (⌃⌥D) | Keeps working while you use the Mac |
| Save a task in **Settings > Saved tasks** | Runs it again by name, or from the "/" list in Chat |
| Say "make a new version of" and a saved task's name | Drafts the copy with your changes and saves it when you say yes |
| **Export** and **Import** in **Settings > Saved tasks** | Shares tasks with someone as a file. You read an imported task before it can run |
| Press **⌘N** in Chat | Starts a new chat and keeps the old one in Past chats |
| Type **/compact** in Chat | Goes on from a short summary, so a long chat stays quick. Glide also does this by itself |
| Add a picture, PDF, Word or text file, or the window you were using, in Chat | Reads it with your message |

To turn hands-free off, press the stop button on the Listening bar, or say "that's all Glide".

<p align="center">
  <img src="docs/images/pill-listening.png" width="184" alt="The Listening bar with its stop button">
</p>

<table align="center">
<tr>
<td width="50%" align="center" valign="top"><img src="docs/images/menu.png" width="320" alt="Glide's menu: Assistant, Voice typing, Hands-free, Chat and settings"><br><sub>Everything is in the menu bar</sub></td>
<td width="50%" align="center" valign="top"><img src="docs/images/chat.png" width="320" alt="Chat showing a finished weather search and an email reply in progress"><br><sub>Follow along, and add to a task while it runs</sub></td>
</tr>
</table>

**Try:** "Search the web for the weather in Springfield" or "Reply to the last email saying I'll join at four".

## Use it from your terminal agent

Claude Code, Codex and other agents that speak MCP can use your Mac through Glide.

1. Click **Connect** beside Claude Code, Codex or Antigravity in **Settings > Connectors**. This adds Glide and a short guide on using it to the agent, turns on **Terminal agent control** and lets that agent start without asking. For any other agent, click **Copy setup** beside **Other agents** and paste it into that agent's MCP settings:

   ```json
   {
     "mcpServers": {
       "glide": {
         "command": "/Applications/Glide.app/Contents/MacOS/Glide",
         "args": ["--mcp"]
       }
     }
   }
   ```

2. Start a new terminal session.
3. Ask your agent to do something on screen. An agent you didn't connect there needs a click on **Allow** the first time.

If it doesn't work, click **Check my terminal setup** in **Settings > Connectors**. It tests each connected agent and says what to fix, without controlling your Mac or using your AI plan.

You allow each agent once. **Stop** ends its control, and that agent has to ask again. Turning **Terminal agent control** off forgets every agent you allowed. If Glide is closed, your agent opens it; if Glide is off or paused, a card asks you first. It still asks before it sends, pays or deletes. With **Unrestricted** on, it asks only before it pays, wipes a disk, runs a program from outside Applications or shuts down your Mac, and skips that after 2 minutes without an answer. It can't click or type in terminals or code editors.

## Safety

<p align="center">
  <img src="docs/images/confirm.png" width="420" alt="Glide asking before it sends, with Not now and Do it buttons">
</p>

You choose when Glide asks first, in **Settings > Safety**:

| Choice | What it does |
|---|---|
| **Careful** | Asks before every send or post, even when you told it to. Also asks before paying |
| **Balanced** (from the start) | Does what you told it to. Asks before paying, and before a send, post or delete you didn't ask for |
| **Relaxed** | Sends and posts without asking, also for speech it overhears hands-free. Still asks before paying, and before a delete you didn't ask for |
| **Unrestricted** (under **Advanced**, off) | For long jobs while you are away. Sends, posts, pays, deletes and runs terminal commands for what you asked, without asking. See below |

- **How it knows.** Glide recognises a pay, send, post or delete button by its label or the text around it. For a button without a label it relies on the AI to ask.
- **Every question says why.** A line on the card gives the reason, such as "Why: Glide always asks before paying."
- **Hands-free is stricter.** With Careful or Balanced, overheard speech never permits a send, post, payment or delete by itself: Glide asks.
- **Refused in Careful, Balanced and Relaxed:** typing into password fields, and the dangerous commands Glide recognises. The keys that lock the Mac, log you out or force apps to quit, and macOS password and permission boxes, are left to you.
- **What Unrestricted lifts:** the questions before a send, post, delete, web address or a payment you asked for, and the refusals above for passwords you give it, macOS boxes and most commands. It does this only for what you type or say with the key held, never for speech it overhears.
- **What Unrestricted still asks:** a payment you didn't ask for or on another site, a send or delete you told it not to make, wiping a disk or turning off FileVault, running something just downloaded, starting a file saved earlier in the task that Glide can no longer check, deleting files by age or size in a main folder such as Downloads, and shutting down, restarting or logging out. After 2 minutes without an answer it skips that one thing, carries on and tells you at the end.
- **What no choice lifts:** commands Glide recognises that erase a disk, delete a whole main folder (your home, Documents, Desktop, Downloads, another disk), switch off macOS protection, read or delete saved passwords, or change Glide's own files and settings, and every one of the **Apps Glide must never touch**.
- **These blocks are not a guarantee.** They catch common mistakes. No list of dangerous commands is complete, and a web page or document could trick the AI into a harmful one. Keep a Time Machine backup before you turn Unrestricted on.
- **Put files back.** What Glide puts in the Trash or moves itself is listed in **Settings > Activity**, with a **Put back** button: the 20 newest requests that did so, for up to 30 days. One request can move up to 2,000 files. Outside Unrestricted, Glide asks before it puts more than 10 in the Trash at once. Files that a terminal command deletes, moves or changes can't be put back there.
- **While you were away.** When you come back, a card lists what finished and what Glide skipped because nobody answered. **Do it now** starts a skipped step, and Glide may ask you again before it. The skipped steps are in Chat too. For your privacy, a skipped terminal command is shown there without its text once Glide has been restarted.
- **Usage limits.** When your Claude plan's limit stops a task and resets within 12 hours, Glide continues the task then. Your Mac has to be awake and unlocked within an hour of that time; later than that, press **Continue** in Chat. If the task may already have sent, paid for or deleted something, or ran a terminal command that Glide doesn't know to be read-only, Glide waits for you to press **Continue** in Chat. This also applies in Unrestricted. After a dropped connection such a task stops, and you decide how it goes on.
- **Terminal commands** you allow in **Settings > AI** are checked by Claude Code, not by this choice. In Unrestricted Glide runs and checks them itself.
- **Apps Glide must never touch.** Glide will not click, read or photograph the apps you list. Password managers are on the list from the start.
- **Off until you turn them on:** **Run terminal commands and edit files** (**Unrestricted** turns commands on too), **Read and save files**, **Learn from my tasks** and **Let Glide repair itself**. **Search the web** and **Split long jobs into parts** start on.

These are in **Settings > Safety** and **Settings > AI**.

## How it works

```mermaid
flowchart TD
    A(["You ask by voice or text"]) --> S{"Simple command?<br/>open, scroll, press a key"}
    S -->|yes| F["Glide does it at once<br/>no AI, no screenshot"]
    S -->|no| B["Glide sends your request<br/>and the current screen to the AI"]
    B --> C["The AI picks the next step"]
    C --> R{"Needs your yes?<br/>send, post, pay, delete"}
    R -->|no| D["Glide clicks and types"]
    R -->|yes| Q["Glide asks you"]
    Q -->|you agree| D
    Q -->|you say no| C
    D --> G["The AI checks what changed"]
    G -->|more to do| C
    G -->|finished| E(["Glide replies"])
    F --> E
```

With hands-free on, the AI first decides whether your words were meant for Glide. A few harmless commands, such as scrolling, skip that check. Tasks Glide has done the same way before can also run without the AI.

Pick the AI in **Settings > AI**: your Claude plan through Claude Code, a Claude API key, Amazon Bedrock, Antigravity, your ChatGPT plan through Codex (beta), or a server that speaks Claude's protocol, such as OpenRouter, Ollama or LM Studio. Glide looks for these programs when the setup guide reaches its AI step, when you open **Settings > AI** and its last check is over a day old or found something not ready, and when you ask it to.

<p align="center">
  <img src="docs/images/settings-ai.png" width="520" alt="Settings, AI page: the list of connections and the Check this Mac button">
</p>

## What leaves your Mac

| Data | Where it goes |
|---|---|
| Your request, screen pictures, and the text and controls of the app in front | The AI you picked, while a task runs |
| Pictures you attach or areas you mark | The same AI |
| Screen pictures and controls, while a terminal agent you allowed is working | That agent's AI provider |
| Hands-free phrases, including ones not meant for Glide | The same AI, as text |
| Push-to-talk audio | Stays on your Mac if macOS can recognise your language there; otherwise Apple |
| The log of your recent tasks (requests, steps, errors) and the lessons so far, without the keys and passwords Glide recognises | Claude or your own server, once a day, when **Learn from my tasks** is on |
| Web searches and page fetches | The web, when **Search the web** is on |
| Update checks and downloads | GitHub; speech models come from their publishers |
| The one-line install | GitHub for the version and checksum; the app itself comes from the project's copy on Cloudflare first, then GitHub |

Password field contents are never listed. History is kept on your Mac in `~/.glide`. When Glide cleans keys and passwords out of older history, it keeps a copy of the files as they were there, and deletes it at the first start after 7 days or with **Delete activity**. Recordings are in `~/Library/Application Support/Glide/audio-backup`: understood audio is deleted right away (or as set in Settings), and audio that was not understood is kept for 24 hours.

## Troubleshooting

| Problem | What to do |
|---|---|
| Hands-free hears nothing | Check **System Settings > Sound > Input** |
| Glide can't reach the AI | Check your internet, then open your AI in **Settings > AI** and check it again |
| macOS could not verify Glide | **System Settings > Privacy & Security > Open Anyway** |
| The install stops while downloading | Check your connection and run the line again |

Glide updates itself and only installs releases signed by this project. Still stuck? See [Support](SUPPORT.md), or use **Help > Report a problem** in the menu.

## Uninstall

Turn off **Open Glide when I log in**, then run:

```sh
curl -fsSL https://github.com/codewingletpvtltd/glide/releases/latest/download/install.sh | sh -s -- --uninstall --purge
```

This asks once, then also removes your history, settings, the keys Glide saved in your Keychain and its permissions. Leave out `--purge` to keep them.

## Build from source

Needs Swift 6.

```sh
./build.sh
```

This builds Glide, replaces `/Applications/Glide.app` and opens it. With a Developer ID certificate, set `GLIDE_SIGN_IDENTITY` to its name to sign with it, and `GLIDE_NOTARY_PROFILE` to a saved `notarytool` profile to have a packaged build (`GLIDE_PACKAGE=dist`) notarised by Apple. Without them the app is signed locally. See [Contributing](CONTRIBUTING.md) and [Releasing](docs/RELEASING.md).

## More

[Changelog](CHANGELOG.md) · [Security](SECURITY.md) · [Support](SUPPORT.md) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [MIT licence](LICENSE)
