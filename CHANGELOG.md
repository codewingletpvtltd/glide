# Changelog

Notable changes to Glide. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions are `major.minor.patch`, where the patch is the commit count, so each release on the [Releases page](../../releases) also lists every commit.

## [Unreleased]

Next version: 2.0.

### Fixed

- Glide gives back the memory of a downloaded speech model, almost 900 MB for Whisper Large Turbo, after five minutes without speech. It loads again while you speak.
- During a long step, such as a web search or a helper's work, the bar says at least every minute that Glide is still on it, or what Glide last wrote about it. After you use the Mac, the paused bar counts down before the task goes on, with **Resume** and **Stop**. The count waits while a question is open or you talk or type to Glide, and after you said No to a step the task waits for **Resume**. When you ask something during a task, Glide is told to answer it and carry on.
- Glide no longer freezes when the Mac's microphone does not stop: it is stopped in the background, given up on after two seconds, and a new one is opened.
- Finding a file by a single word no longer closes Glide.
- A plan goes on by itself after a usage limit and after you answer its question, instead of staying paused. Your answer keeps what the request before it allowed and has not used, and a "don't send" no longer carries over to an unrelated request.
- When your Claude plan's limit is far off or its end is not known, waiting requests are held instead of failing one by one. With another AI in use, they and **Continue** work at once. An unrelated request no longer drops the waiting task.
- **/compact** typed in the box compacts the chat also when a saved task has that word in its name.
- Pasted keys and passwords told in any wording, such as "use password: …", are left out of the activity, saved chats and what Glide has learned. The first start cleans what older versions saved. Before that it copies each file it changes, as it was, into a private folder in Glide's own folder, which the assistant and terminal agents can't open through Glide; the copy is deleted at the first start after 7 days or by **Delete activity**, and a file that can't be copied is not cleaned. The assistant can't put a password or key in a saved task.
- **Learn from my tasks** also works in a downloaded copy of Glide, where it did nothing before. It is off until you turn it on, also where an older version had left it on, needs Claude or your own server, and writes lessons only. **Settings > Learning** shows the last review and why one did not finish. A lesson about asking less, permissions or passwords is left out.
- A PDF of more than 100 pages or 20 MB, or several that are too large together, is sent as its text, page by page, instead of being refused. Glide says how many pages it could not read and where it stopped, and why a file can't be added: locked, damaged, empty, gone or not allowed by macOS. Your own server gets a PDF's text too.
- The task log on your Mac says why a command, a file or a helper failed, on one line and without keys, not only that it failed.
- The task log keeps ordinary words Glide typed, such as a page or folder name. It still hides what looks like a password, what went into a password field, and everything typed for a request about signing in.
- When Glide comes to the front by itself during a task, for example because the app in front closed, it steps back so the task's keys don't go to its own window. A click or key of yours keeps it in front.
- When a command is blocked, Glide is told to say which command, why, and that you can run it yourself.
- A button that moved or was drawn anew is pressed where it is now, when it is certain to be the same one, and passes the safety check again. Glide waits longer for things on web pages, and a link and button at the same spot no longer count as two choices. When a Glide window is in front and you are not typing in it, Glide brings your app back before it types. ⌘L is no longer reported as failed when the address bar already had the keyboard, and is pressed once more when a browser missed it. A field that can't be selected directly is selected with ⌘A when all of its text is meant.
- Between a personal and a company page Glide now uses the one that is open, and asks before it sends or changes something there. It asks you to paste again when part of a request arrived as "(60 lines hidden)". It also keeps to "don't write a file" and "short answers", marks a plan step done only on proof, checks config files it edits, rereads a website before quoting it, and names all the sign-ins it needs at once.
- "Send $50", "Transfer funds", "Place order and pay" and "Subscribe for $9.99" are treated as payments, no longer as messages or as nothing.
- "Don't send it" and "don't delete anything" also hold when a task goes on later, after a restart and for a follow-up such as "make it shorter". Unrestricted now keeps to "don't delete anything" too.
- "What did Raj send me?" or "summarise this blog post" no longer counts as permission to send, post or delete.
- Pasting into a terminal asks like typing there does. A command that deletes with options or in another folder, moves, copies to another computer or starts a downloaded file asks every time, and no choice lets a command change Glide's own settings.
- Opening a file with a downloaded app asks and names the app. A step Glide has learned asks like any other, and **Not now** ends it. A small drag on a Send or Delete button asks like a click.
- Glide asks once before it moves more than 10 files to the Trash, except in Unrestricted. Every file one request moved can be put back, up to 2,000; then it moves no more.
- Moving a whole main folder to a temporary folder, which macOS empties, is refused.
- **Stop** on a terminal agent is remembered after Glide restarts, so that agent has to ask again.
- After a dropped connection in Unrestricted, a task that sent, posted, paid for or deleted something, or ran a command which may have changed something, waits for you instead of doing it twice. A payment is asked about again.
- **Continue** goes on with the task that waited, not with another plan you stopped. A task from the queue no longer drops the waiting one, and nothing starts by itself while Glide's last question is open.
- A lost connection or an expired sign-in no longer uses up the queue: the requests wait until a task works again.
- Words said just before **Stop** start nothing after it, and words from an earlier dictation are not typed into the next one.
- After **Do it now** on one skipped step, the card comes back for the others. Two questions at the same time no longer let steps run while one is open.
- On macOS 26.4 and 26.5 Glide reads aloud with the Mac's own voice, because the downloaded voice can crash there.
- App notes and saved tasks that can't be read are kept as a copy instead of being overwritten, and one damaged saved task no longer hides the others.
- "Yes?" is a question and no longer approves anything.
- An app that is slow to answer is reported as not answering, instead of as a window that already changed or an empty screen. A file search that ran out of time says so, instead of "No files found".
- Stop also ends opening a page of System Settings, and slow-starting apps no longer freeze Glide while a link opens.
- Hands-free hears an answer that repeats your last words, asks for the microphone if it was never asked for, and says once, not every time, that it can't reach the AI.
- A model kept with **Save anyway** stays accepted at later checks, a server address may have capital letters, and an MCP server that is switched off in Codex no longer stops Glide from starting because of its name.
- "Sure", "go on" and "resume" carry on with a waiting plan.
- An unfinished plan no longer takes over a new request. "Later", "I will try tomorrow", "save this as a task" or another subject leaves it waiting, and **Discard plan** in Chat drops it.
- Requests held back after a failed task are shown as **On hold** in Chat with **Continue**, and a message that finds the waiting list full stays in the box.
- Text you paste or quote in a request no longer counts as your permission to send, post, pay or delete. "Confirm & pay" and payment buttons in more languages ask first, and so do dropping a file on the Trash and opening a script in Finder.
- **Stop** on a paused task lets no further step run. A step that fails says which steps before it ran, so nothing is sent twice.
- The Esc that ends voice typing no longer pauses or stops the running task, and a click is not made when the display changed while Glide was asking about it.
- `/compact` typed in the Ask box compacts the chat, and Glide can say which AI connection it uses.
- Transparent pictures are sent on white instead of black, and `.rtf` and `.doc` files can be attached.
- On macOS 27.3 and later, setup, the health check and error messages give the steps for **System & App Protection Override**, and Glide no longer says "Allowed" when it was allowed for some apps only. Reset is not offered there, as it could remove a permission that still works.
- In Unrestricted, words overheard by Hands-free during a typed task no longer bring all the questions back for the rest of it. Only what the overheard words ask for is checked strictly, and no command runs after them in that task.
- Words dictated into a password field no longer go to the AI clean-up, and clipboard managers are told not to keep them.
- Several lines are pasted instead of typed key by key, which in a spreadsheet went back up over cells that were already filled. Before typing, Glide checks that the field it clicked took the keyboard, so it can't replace another field's text or select every file in Finder.
- Stop also holds back a spoken key press that was about to happen, and a display that changes while a question is open stops the click.
- Speech models run one pass at a time, a deleted voice no longer comes back, and hands-free hears the same words said twice.
- A busy window's list always has its message box, and a **Send** that wakes up once there is text can be pressed at once.
- Several large text files in one message are refused before sending, a message that is too long says so, and a damaged chat says that messages may be missing.
- Going back with `--rollback` is no longer undone by the next automatic update, and an update that waited for days is checked again before it is put in place.
- A custom server on plain http outside your network says that the address needs https, instead of blaming the key.
- Switching to Careful during a task also stops a send you had asked for earlier in it.
- While Unrestricted is on or a command Glide started runs, only a real key press or click says yes on a question card, so a script can't press it. At other times screen sharing, button remappers and VoiceOver's own press still work. No always works.
- Also refused in Unrestricted: `git clean` and `chmod -R` on a whole main folder, and an AppleScript that keeps such a folder's path in a name. Running a script from an archive that was just downloaded, or code that Python or Node fetches, is asked about first. A script typed into a terminal line by line is no longer refused for a line such as `rm -rf "$1"`.
- Automatic updates now arrive on a Mac in constant use: Glide checks and downloads even while busy, and installs as soon as no task is running instead of waiting for you to leave the Mac. The changes to updating apply from the update after this one, since the copy you have now installs this one. Talk or a television heard by Hands-free no longer holds an update back for good.
- With "Only when I use its name" picked, Glide now says "Say "Glide", then what you want." when it hears you without its name.
- Keyboard and VoiceOver: Control + Command + Return reaches the buttons of a terminal agent's card and a "Your turn" card; Tab leaves the message box and multi-line boxes; VoiceOver gets the whole answer, with more time to hear it and to answer a question; an app note is no longer discarded unasked; buttons, symbols, headings and highlighted rows say what they are; the smallest buttons are easier to hit; Reduce Motion also covers Settings scrolling and the bar. Several messages now say what to do next.
- A command Glide started no longer goes on without limits after a crash or a force quit: the next launch ends it. What a saved task leaves in the background keeps its output limit, old command logs take 200 MB at most and go with **Delete activity**, a very long chat lets go of the files of the messages it drops, and Glide uses less memory after a day of voice use.
- `build.sh` and the installer no longer count a terminal agent's `Glide --mcp` as the running app.
- Glide's pointer goes away when a terminal agent's control ends, and a few seconds after its last step. Before, it could stay on the screen with an old label.
- A terminal agent is told what Glide is and when to use it, so it no longer searches your Mac for Glide first.
- An agent also picks Glide for work in an app, not only when you say "use Glide", and learns everything Glide can do from the tools alone, whichever agent it is. Settings > Connectors has **Copy setup** for agents without a Connect button. An agent that sends "false" as text to unmute no longer mutes.
- A terminal agent is told whether Glide is closed, switched off or not responding, instead of one message for all three.
- The menu and Settings show each step of an update, with how much is downloaded, and Glide says when it has updated.
- **Install** restarts Glide with the new version right away, and the button shows that it is installing. **Check for updates** does the same once the download is in, after any task you started meanwhile. Before, a clicked update did not install while the Glide window was in front.
- A check that can't reach GitHub, for example just after login, is tried again within an hour instead of six.
- An open dialog no longer leaves the old version running after an update.
- A message box whose name contains "search", such as a #research channel, no longer sends without asking.
- "You must not send it" and similar wording no longer counts as permission to send or delete.
- The Passwords menu bar panel and other password manager helpers are protected too.
- A shortcut that changed nothing no longer blocks typing until the next click, and a small drag that worked, such as a slider's, is not repeated.
- More kinds of keys and passwords are removed from logs and reports.
- A click or drag is refused when the display changed since Glide looked, and a drag can't answer a macOS security question.
- A switched-off display stays off when the last one Glide may use is unplugged.
- A spoken yes approves only the question that was on screen when you began to say it, and VoiceOver reads the whole question.
- Nothing is read aloud or heard on a locked Mac, and "Pause for an hour" ends on time after sleep.
- A task that already sent, paid or deleted something is not run a second time by another model.
- A key typed for one server is not sent to another, and a server that only answers with a web page is no longer reported as working.
- Claude Code can't read or edit Glide's own private folder.
- A busy server is no longer reported as your usage limit, and a slow network is no longer blamed on a proxy.
- With the ChatGPT plan Glide can operate apps again: Codex's code-mode host stays on, so calls to Glide's tools no longer fail with "code-mode host is disabled".
- `--uninstall --purge` removes every key Glide saved in the Keychain, also the Claude API and Bedrock ones, and Glide's permissions in macOS. It says what it could not remove.
- A failed update says why: no connection, no free space, a failed safety check, or a copy that could not be replaced.
- Health check: a Mac without a microphone is no longer reported as a broken one, a proxy the AI can't use is named, and technical details are only in the copied report.
- Only the 10 newest problem reports are kept.
- Shortcuts follow your keyboard layout, also for keys such as comma, minus and plus. When the layout has no single key for one, Glide uses the menu or a click instead of pressing the wrong key.
- When an app doesn't confirm a click or a menu command, Glide checks the screen before it calls it done or tries again. It waits longer for slow pages.
- Buttons that send, pay, post or delete are recognised in more languages, also a plain "Yes" in a box that asks about one.
- Apps are found by the name your Mac shows, such as Rechner for Calculator.
- A slow scroll that ends by itself, a speech model that is too slow and an update of a saved task that couldn't be saved now say so.
- Voice messages say what went wrong and what to do, without technical text. Voice typing with a Bluetooth headset no longer lowers its sound for a short tap of the key.
- Glide reaches the AI through the web proxy set in System Settings, and says when a proxy is of a kind it can't use. When it can't find your AI, **Copy details** in Settings > AI shows where it looked.
- If macOS doesn't hand over a saved key, Glide says that instead of calling the key wrong.
- Hands-free works with the ChatGPT plan: it no longer starts Codex with Claude's command line. A CLI that fails now shows its `error:` line, not its closing hint.

- The shortcut that pauses a task says so when the step can't be paused, such as a saved task's command.
- Typing is no longer refused after a shortcut that only moves the cursor or formats text, such as ⌘End or ⌘B.
- Reading the screen for the AI stops after 20 seconds with a clear message when an app does not respond.
- "Open new tab", "go to new tab" and "open VS Code" are done at once, without asking the AI.
- The voice log has the date on every line and is no longer filled with routine lines about clicks. It also shows how long each part of voice typing took. A task you stop is no longer logged as a failed step.
- When an update didn't start properly and Glide went back, Settings names the version it skips instead of saying that you have the newest one.
- Less to do by hand:
  - A task in Unrestricted is no longer ended for the time it takes, only when nothing happens in it for 15 minutes. A question nobody answers skips its item, not the job. A task paused by a lock or sleep goes on when you are back, unless you paused it yourself.
  - A request made before an AI is connected runs once one is. The guide picks a ready AI also when there are several, and Settings > AI looks for them when you open it.
  - Hands-free and Glide's own start try again by themselves; if Glide still can't start, there is a **Reopen Glide** button.
  - A saved task runs as soon as you allow it, and goes on after you answer its question. **Save a task…** opens the editor.
  - **Try again** on the card after a failure, and a retried recording, put the words in the Ask box. A request with files is sent again as it was. A key that is taken is refused while you can still press another. A major update has **Install** in the menu.
  - An unfinished plan is offered once, macOS asks about notifications while you are there, and the AI knows when it may not use files.

### Changed

- Faster steps: a short wait at the end of a step is skipped, since Glide waits for the screen to settle anyway. The AI is told to type text in one go instead of key by key.
- The clean-up of a short dictation waits about 3 seconds for the AI instead of 8, then types the text as you said it. Longer dictations still get up to 8 seconds.
- The numbers Glide keeps on your Mac about each task now include its version, the AI and the model.
- The setup guide starts with a request you can try at once, then connects your AI, then asks for permissions. The microphone is optional. It picks an AI that is ready by itself.
- Hands-free no longer needs the name "Glide" unless you ask for that. This update turns the rule off for everyone, so what Hands-free hears goes as text to your AI again. To bring it back, pick **Only when I use its name** under **When should Glide respond?** in Settings > Voice. The pill and the menu then say "Say "Glide"".
- For new installs only: speech starts in your Mac's own language, and voice typing uses Right Command on keyboards that need Option to type @ or brackets. Everyone else keeps what they had.
- On displays wider than 2048 points the AI gets a larger picture, which uses more of your plan.
- The question before a send names the app: "Send this in Mail?"
- The setup guide says that pictures of your screen go to the AI you picked, and to which company.
- Releases run on Macs with an Apple chip only.
- `build.sh` signs with a Developer ID, and has Apple notarise a packaged build, when `GLIDE_SIGN_IDENTITY` and `GLIDE_NOTARY_PROFILE` are set. Nothing changes without them.
- Releases are built and published to this public repository with a SHA-256 checksum and a signature. Downloading and updating need no GitHub account.
- The app carries the licences of the open source code it uses.
- The README is rewritten, with screenshots and a diagram.
- Complex mode is gone: every task gets its progress updates and can be guided as it works. File access is its own setting, kept on for anyone who used Complex mode.
- One conversation for everything: push-to-talk, hands-free and typed requests all show in the same chat. Opening Chat only shows it, docked at the side.
- The chat has a model picker; changing the model starts fresh with a short summary of the chat.
- Long tasks are no longer cut off: time and step limits count from Glide's last progress update, not from the start, and a task that stops part way keeps its steps for "continue".
- A follow-up like "go ahead" stays with the model that knows the task, and a dropped connection is retried once.
- Faster: the answer shows at once instead of after a short finishing animation, the listening waveform stops redrawing while quiet, helper commands return sooner, keys that cannot type or send skip a focus check, and hands-free waits 0.8 s instead of 1.1 s after ordinary speech (requests that send something still wait longer).
- Hands-free no longer loses speech: a stuck recognition retry can no longer block later requests, audio is kept until the request is handled (ignored, waiting and failed speech too), your words are kept when you talk over Glide, and push-to-talk and hands-free no longer delete each other's recordings.
- Talking over Glide stops it within a fraction of a second and it listens again, using the Mac's echo cancellation on speakers. "Glide hears itself" mode clears after two minutes. Not yet tested on every Mac.

### Added

- Marking an area now freezes the screen first, shows crosshair lines, and keeps your box so you can move or resize it before you press Return or **Add to chat**.
- Double-tap the Right Command (⌘) key to mark an area on screen, without holding three keys. Double-tap again or press Esc to cancel. ⌃⌥M still works. **Settings > Shortcuts** has a switch for it; it is off while Right Command is your voice typing key.
- Ask Glide to copy or change a saved task, such as "make a new version of Morning check" or "change step 2 of it". It reads the task without opening its own files, hides passwords and keys from the AI, changes the task you name instead of making another version, and shows what changes before it replaces or deletes anything. The last change or deletion can be undone, by asking or in Settings. **Settings > Saved tasks** has a **Duplicate** button for each task.
- Share saved tasks as a file: **Export all…**, or the arrow beside a task, in **Settings > Saved tasks**. Passwords and keys Glide recognises are left out, and your home folder's name is not in it. **Import…**, a drop on the page or a double-click shows every step of such a file, says what is dangerous or missing on your Mac, and adds what you pick. An imported task runs only after you allowed all its steps.
- **Unrestricted** now works while you are away. For what you typed or said with the key held, Glide no longer stops for a web address, a send, a payment you asked for, a delete or a command. It asks only before a few things, such as a payment you didn't ask for, a downloaded program or shutting down, and after 2 minutes without an answer it skips that one thing, carries on, and lists it at the end. Terminal agents you allowed get this too, except that their payments always ask and terminals, code apps and password fields stay closed to them. Hands-free speech follows the choice you had before.
- "While you were away": when tasks end with nobody at the Mac, a card stays on screen with what finished, what didn't, and what Glide skipped because nobody answered. **Do it now**, on the card and in Chat, starts a skipped step; Glide may ask you again before it.
- When Glide asks you to pick between a few things, such as two calendars, the answers are buttons on the card and in Chat. A question that could send, pay for, share or delete something never gets them, and neither does a yes or no.
- When Glide can't save a file because **Read and save files** is off, its reply in Chat has **Allow files and go on**, which turns it on and carries on with your request.
- Notifications say what happened: "Glide is done", "Glide has a question" or "Glide couldn't finish". Keys and passwords Glide recognises are left out of them.
- Every card that asks before a step says why Glide asks, such as "Why: Your request didn't cover this send."
- When your Claude plan's usage limit stops a task, Glide continues it by itself once the limit has reset, if that is within 12 hours and your Mac is awake, unlocked and not in use. Chat shows the time, with **Continue** and **Cancel**. When something may already have been sent, paid for or deleted, or a terminal command ran that may have done more than read, it waits for you to check. It survives a restart of Glide.
- Glide deletes files by moving them to the Trash, and lists what it trashed or moved in **Settings > Activity**, with **Put back**. It never writes over a file. Files that terminal commands delete or change can't be put back there; such a command is noted in the list.
- In Unrestricted Glide runs terminal commands itself, for servers, installs, Docker and the like, without typing in a terminal window. A server it leaves running is listed in the menu with a **Stop** button and ends when Glide quits.
- Commands that erase a disk, delete a whole main folder, switch off macOS protection, read saved passwords or change Glide's own files are refused, also in Unrestricted, in saved tasks, and when typed or pasted into a terminal. This catches common mistakes and is not a guarantee.
- A terminal agent opens Glide when it needs it. If Glide or Terminal agent control is off, a card asks you to turn it on. You allow each agent once, also across restarts of Glide; Stop makes that agent ask again, and turning Terminal agent control off forgets every agent.
- **Terminal agent control**, off by default: a terminal agent such as Claude Code can look at the screen and act through Glide, after you allow it on a card. Glide can also watch spots on the screen and click targets as they appear.
- Settings > Connectors sets up Claude Code, Codex and Antigravity to use Glide with one click, shows whether each is connected, and repairs or removes the connection. Terminal agent control moved there from Safety. Connect also adds a short guide, so the agent knows what "use Glide" means.
- **Check my terminal setup** in Settings > Connectors tests whether each connected agent can reach Glide, and shows what to fix with a button where Glide can do it. It doesn't control your Mac or use your AI plan.
- Long chats are compacted: the AI writes a short summary and goes on from it, by itself when a chat or a long task gets long, or when you click **Compact chat** or type `/compact` in Chat. Every message stays on screen, above a line that says "Earlier messages summarised". The summary is kept with the chat, and nothing in it counts as your permission to send, pay or delete.
- AnyDesk and Herdr count as code apps for everyone.
- "When Glide asks first" is in the menu too, with the same three choices as Settings > Safety.
- Settings > Voice > Write Hindi in: Roman letters or Hindi script.
- Say yes, no or stop in the language you picked in Settings > Voice, for ten more languages.
- A message that names a Settings page has a button that opens it.
- Settings > AI connects a Claude API key, Amazon Bedrock, OpenRouter, Ollama or LM Studio as well as the plans Glide already used. It looks for programs in the setup guide and when you ask it to, and never sends a key over plain http to the internet.
- Past chats: a new chat (⌘N) keeps the old one. Replies and your own messages have copy and edit buttons, "/" lists your saved tasks, and Word files can be attached.
- Add the window in front to Chat, type the last dictation again, and change selected text by voice, each with a shortcut you can set in Settings > Shortcuts. The menu can try the last recording again or copy it.
- "Your turn": Glide asks you to type a password, a code or a captcha yourself and waits. Done says you are ready; it allows nothing else.
- A question about a control draws a ring around it, and the card stays clear of it. The card for a send shows the text it sends.
- Password managers are on the Never touch list from the start.
- Glide never presses the keys that lock the Mac, log you out or force apps to quit, and leaves macOS password and permission boxes to you. An OK button in a box about deleting or paying asks first.
- A stop button on the "Listening" pill turns hands-free off in one click.
- The repository is public, so installing needs no GitHub account: `curl -fsSL https://raw.githubusercontent.com/codewingletpvtltd/glide/work/scripts/install.sh | sh` installs, updates when a newer release exists, and leaves a current install alone. It also has `--check`, `--list`, `--rollback`, `--json`, `--uninstall`, a version pin or auto-update-off policy file, an install log, and cleanup of leftovers from an interrupted run.
- Glide updates itself without a GitHub login: signed checksums, one previous copy kept with automatic rollback if the new version does not start, a policy file that can pin a version or turn updates off, a log, and a confirmation before a new major version.
- MIT licence.
- `scripts/install.sh`, a one-line installer, and correct steps for opening a downloaded copy.
- Contributing, security, support and conduct guides, issue and pull request templates, and tests on pull requests.
- `scripts/fetch-latest.sh`, which keeps the newest release zip on your Mac.
- Saved tasks: name a request in Settings > Saved tasks, then run it from the menu bar or by saying "run" and its name. The model does it fresh each time, and it is checked exactly like typing its words, so the name never permits a send, post or delete, and hands-free still permits none.
- Words to know (Settings > Voice): names and Hinglish words passed to Apple's recogniser, Whisper and Parakeet.
- The Mac and its display stay awake while a task runs, except while it waits for your answer or is paused.
- Don't interrupt: while a task runs, using the Mac no longer pauses it and hands-free hears only stop words. Esc and every safety question work as before. Switch it from the menu, by voice or with ⌃⌥D (changeable in Settings); it turns off when the task ends.
- Apps Glide must never touch (Settings > Safety): no step, no reading and no picture of them. Their windows are left out of screen capture, the marked area and the pointer ring; Glide refuses when it cannot check.
- Opening a web address you did not say now asks first and shows the full address. Typing into a password field is refused. Dangerous shell text (`rm -rf`, `sudo`, `curl | sh` and the like, also when disguised) is refused, except in Unrestricted, which has a list of its own. Typing into a terminal, editor or AI app asks once per request for each app. Every confirmation card shows hidden and direction-changing characters as visible markers.
- More commands that need no model: scroll by amount with "again" and "more", key presses and phrases such as "copy" and "next tab", Notification Center, and "click" plus a label when exactly one control matches. They pass the same safety checks as the model's steps.
- Slow reading scroll by voice ("scroll slowly", "faster", "slower", "stop"). It also ends on any click or key, at the end of the page, when the front window changes and after 10 minutes. Windows by place ("go to the window on the left", "the app above Claude") only bring a window to the front.
- When Glide asks first (Settings > Safety): Careful, Balanced (the default) or Relaxed, which was called Ultra free mode. Relaxed sends and posts without asking, and still asks before paying and before a delete you didn't ask for. Unrestricted is under Advanced. What you chose before stays.
- ChatGPT plan through the Codex CLI (beta, off by default). Any Codex version starts once it reports its shell and other tools as switched off, and every step goes through Glide's safety checks.
- Each request writes timings, turns and token counts, with no words from you, to `~/.glide/metrics.jsonl`, and `scripts/benchmark/` with `docs/BENCHMARK.md` measures speed and tokens. Nothing is sent anywhere.
- A paste-into-Claude-Code setup prompt in the README.

## [1.56] - 2026-12-18

### Added

- Glide, a voice and computer-use assistant for macOS.
- Support for Antigravity and custom Anthropic-compatible endpoints as providers.
- Work across any number of displays.
- Hands-free listening, push-to-talk and voice typing on a hold-to-dictate key, with downloadable speech models (Whisper Small, Whisper Large Turbo, Parakeet v3) and a Voice engine picker in Settings.
- Spoken answers to voice requests, with the Mac voice or a downloadable Kokoro voice, short spoken replies with Skip and Stop, and interrupting Glide while it talks.
- Complex mode for long jobs: a stronger model, file access, progress updates and a chat docked beside the work.
- Menu bar panel built from tiles, a session chat window with voice mode, and redesigned Settings with a colour theme picker.
- On/off switches for the assistant and voice typing, Control+Option+G to toggle Glide, and a choice of key for each menu action.
- Everyday commands without a model call, including opening any installed app, new tab and reload, plus replay of navigation requests that have gone the same way twice.
- Simple requests routed to a cheaper model, on by default.
- Token use shown in millions with estimated dollars, and the model recorded per call.
- Labelled Pause and Stop on the bar, pause with one Esc, resume by button or voice, and a draggable bar that remembers its place, at the top or bottom of the screen.
- Keyboard and spoken Yes and No for confirmation cards.
- Health check, plain-language errors for Claude Code problems, missing permissions shown in the menu, and a log of what the microphone and speech-to-text did.
- Report a problem in the menu, and a report saved when Glide freezes or crashes.
- Universal build that runs on Apple silicon and Intel Macs.

### Changed

- Click by element instead of by pixels, send only what changed on screen, and start acting while the user is still speaking.
- Use the sign-in from Claude Code's settings file, so an API key set there works in Glide.
- Pause while the user is using the Mac instead of stopping the task, and wait for a still mouse before borrowing the cursor.
- Start each new stretch of work in a fresh session with a short recap.
- Sort speech during a task into correction, next request or status question, and wait for half sentences.
- Stop a task that has run too long and ask how to go on.
- Treat a wait as a ceiling and continue as soon as the screen is ready, and cut duplicate waits after actions.
- Send screenshots at 1024 px instead of 1280, and skip a frame only when it is byte for byte identical.
- Answer greetings and conversational questions instead of ignoring them.
- Restyle the menu, Settings and Chat with glass panels that follow the theme.

### Fixed

- Microphone left silent by Apple echo cancellation, and a microphone that delivers no sound is restarted.
- Hands-free recovering through device changes and sleep, and layout-aware shortcuts.
- Settings and Chat windows opening blank.
- Chat input cutting off wrapped text, and the answer card's scrollbar and markdown.
- Crash starting hands-free with Antigravity.
- Task tracking for mid-task messages, stale confirmations, requests during a stop, and clipboard loss when typing.
- Dictation, push-to-talk and hands-free overlapping, and a lost key release leaving Glide listening.
- Retrying a speech recogniser that cannot run.

[Unreleased]: https://github.com/codewingletpvtltd/glide/compare/v1.56...HEAD
[1.56]: https://github.com/codewingletpvtltd/glide/releases/tag/v1.56
