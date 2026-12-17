# ClaudeTouchBar

Shows what Claude Code is doing on the MacBook Pro Touch Bar, and lets you answer its permission questions there.

![Live activity, usage figures and slash commands on the Touch Bar](docs/activity.png)

This is an unofficial project. It is not made or endorsed by Anthropic.

## What it does

The left of the bar says what Claude is doing right now: "Running: Run the test suite", "Editing main.swift", "Thinking", and at the end of a turn "Done: 2m 14s, 23 tools". A timer counts the current turn. Claude Code's pixel mascot sits in front of it, in Claude's orange, while the Claude app is running, and walks while Claude works.

It follows the chat you have open in the Claude app. If other chats are busy at the same time, the status row says "+1 MORE" (or however many) instead of switching to them. The one exception is a permission question: from any chat, it takes over the bar, with the chat's title in front of it.

The middle shows four figures: how full the context window is, your 5-hour and weekly plan limits, and the tokens used today. Tap it for the long form, which adds when each limit resets.

![The usage detail view](docs/usage.png)

The right is a strip of every slash command you have: built-ins, your own commands, skills and plugin commands. Swipe to scroll it, tap one to type it into Claude. Commands you tap move to the front of the strip.

When Claude asks for permission, the whole bar becomes the question. It shows the exact command or file path and two buttons.

![A permission question with Yes and No](docs/permission.png)

Claude's own dialog stays up at the same time. Answer in either place and the other one goes away. A question with a few fixed choices gets one button per choice.

![A question with one button per choice](docs/choice.png)

## Requirements

- A MacBook Pro with a Touch Bar. The package targets macOS 11 or later.
- Claude Code 2.1.3xx, in the desktop app or a terminal.
- Xcode or the Xcode command line tools (Swift 5.9 or later) to build it.

It has been tested on one machine: a 16-inch 2019 MacBook Pro on macOS 26.6, with Claude Code running in the desktop app. Other Touch Bar models and older macOS versions have not been tried.

## Install

```bash
git clone https://github.com/Fazal-Khan05/claude-code-touchbar.git
cd claude-code-touchbar
scripts/install.sh
```

The script builds the app, copies it to `~/Applications/ClaudeTouchBar.app`, starts it, and makes two changes to your Claude Code setup:

- It adds hooks to `~/.claude/settings.json`. Every entry it adds ends in `# claude-touchbar`, and the previous file is kept beside it as `settings.json.bak-touchbar-<date>`. The file is rewritten with its keys in alphabetical order; a symlinked settings file stays a symlink. If you have no status line, it adds one too (see [Usage figures](#usage-figures)); an existing status line is left alone.
- It adds a `/touchbar-sync` command at `~/.claude/commands/touchbar-sync.md`.

One step is yours. For a tap to type a slash command, macOS requires ClaudeTouchBar to be switched on under System Settings > Privacy & Security > Accessibility. The menu bar item (a sparkle) has a shortcut to that pane. Live activity, usage and questions work without it. The app is signed ad hoc, so macOS asks for this again after every rebuild.

To remove everything, including the hooks:

```bash
scripts/uninstall.sh
```

## Using it

### When the bar appears

The app takes the Touch Bar's app region and leaves the system Control Strip (brightness, volume, Siri) where it is. By default the bar is shown:

- while any session is working or waiting on you, and for 20 seconds after a turn ends;
- whenever the Claude desktop app, a terminal or a code editor is the front app;
- always, when there is a question.

The round x at the left edge closes it. It comes back on your next prompt, the next time you switch to Claude, or from "Show Touch Bar Now" in the menu bar item. The menu bar item can also change the rule to "Always" or "Only for Questions".

### Which chat it shows

The Claude app keeps a small file for each chat in `~/Library/Application Support/Claude/claude-code-sessions`, including its title and when it was last brought to the front. The bar reads those files (it never writes them) and shows the chat focused most recently, under its title. These files are the app's own and undocumented. If they are missing or change shape, or the Claude app is not running, the bar falls back to showing whichever session is busiest, with its folder name.

The app starts by itself when a Claude Code session starts. Quitting it from the menu bar keeps it quit until you open it again.

### Questions

A permission prompt shows the tool and what it will actually do: the real command for Bash, the full path for a file edit, the URL for a fetch. It never shows Claude's own one-line description of the command, because a Yes should be based on what will run. A command too long for the bar is shortened in the middle so its real start and end both stay visible; read the whole thing in Claude's dialog before answering. A command over 2,000 characters gets no Yes button at all. It is shown so you know Claude is waiting, and answered in Claude.

Yes allows that one call. No denies it. Neither creates an "always allow" rule. The buttons ignore taps for the first 0.7 seconds after a question appears, so a finger aimed at something else cannot answer it.

One question with two to four single-choice options is answered with option buttons, as long as every label is short enough to show in full. Anything else (several questions at once, multi-select, long labels, approving a plan) is shown with an "Open Claude" button and answered there. Closing the bar on a question hands it back to Claude's dialog without deciding.

### Slash commands

A tap types the command and presses Return, with two exceptions:

- A command that needs something after it, such as `/add-dir`, is typed with a trailing space and left for you to finish.
- `/clear`, `/exit`, `/logout`, `/rewind`, `/restart` and `/stop` are typed but not run. You press Return yourself.

Keystrokes go to the front app. If that is not Claude, a terminal or an editor, the Claude desktop app is brought forward first.

The strip is built from Claude Code's documented built-in commands, `~/.claude/commands`, `~/.claude/skills`, the commands and skills of enabled plugins, and the `.claude` folder of the project the current session runs in. It is rescanned every five minutes. Your own entries are tinted.

A tap types the name as keystrokes, and a project's `.claude` folder comes from whoever wrote the repository. So only plain names are listed: letters, digits, `-`, `_`, `.` and `:`. Anything else is ignored.

### Usage figures

Context is the token count of the session's latest main-conversation message divided by the context window size Claude Code reports. On the test machine it read 473.0K when Claude's own usage tool said 474.3K.

Today is the sum, across today's transcripts in `~/.claude/projects`, of input, output and cache-write tokens, with each message counted once. Cache reads are listed separately in the detail view. They were about 25 times larger than everything else on the test machine and would hide the figure.

Plan limits are the awkward one. Claude Code hands them to the status line and to nothing else, and the desktop app never runs a status line. So there are two routes:

- In a terminal session, the status line the installer adds forwards the limits on every update.
- In the desktop app, run `/touchbar-sync` (or tap Sync in the detail view). It asks Claude to read your limits with its usage tool and pass them to the app. Each run is one short Claude turn.

Limits older than six hours are greyed out, and a limit whose reset time has passed shows 0%.

## How it works

```
Claude Code ──hook──▶ ctb ──Unix socket──▶ ClaudeTouchBar ──▶ Touch Bar
                       ▲                         │
                       └──── allow / deny ◀──────┘   permission requests only
```

`ctb` is a small helper inside the app bundle. Claude Code runs it for each hook event and it passes the event to the app over a Unix socket in `~/Library/Application Support/ClaudeTouchBar`. Hooks that only feed the display run in the background, so they cannot slow Claude down. The permission hook is the only one that waits for a reply.

The public Touch Bar API only serves the frontmost app. To stay visible while you work in Claude, the app uses the private AppKit calls that MTMR and Pock use (`presentSystemModalTouchBar` and related). They are looked up at run time; if a macOS update removes them, the app keeps running without a bar. It also means this cannot be distributed through the Mac App Store.

## Safety

The permission path is built to fail towards Claude's normal dialog:

- `ctb` decides nothing. It prints a decision only when the app replies with one, and only for a permission request. If the app is not running, does not answer, hangs up or sends anything malformed, `ctb` prints nothing and Claude Code asks you in its own dialog.
- The app produces an answer only from a tap on the question currently on the bar. Release builds contain no other way to answer one. The control used by the automated tests is compiled into debug builds only and refuses to run against the real socket.
- The socket's folder is readable by your user only, and the socket itself is mode 0600.
- The app makes no network connections. It reads transcripts for token counts only, and its log (`log.txt` in the support folder) records tool names, not commands or file contents.

## Limitations

- Plan limits in desktop sessions only update when `/touchbar-sync` runs.
- Typed commands are keystrokes. If Claude's input box does not have the cursor, they go wherever the cursor is.
- "Today" counts Claude Code on this Mac. It does not see claude.ai chats or other machines, which draw on the same plan.
- Some built-in commands only work in the terminal; the strip lists them anyway.
- The Touch Bar itself switches off after about a minute without keyboard or trackpad input. The bar is there again when you touch a key.
- The private API could change in any macOS release.
- Following the open chat depends on the Claude app's own chat files, which can change in any Claude release.

## Development

```bash
swift test                 # unit tests, including runs of the real ctb binary
swift build && python3 scripts/e2e.py
```

`scripts/e2e.py` starts a debug build against a private socket and a throwaway Claude config folder, sends it hook events through the real helper, presses the Touch Bar controls through the debug-only test control, and checks what comes back. It takes over the physical Touch Bar for about 25 seconds and touches nothing in `~/.claude`.

`ctb status` prints what the running app is showing, as JSON.

The logic lives in `Sources/TouchBarCore` and has no AppKit dependency. `Sources/ClaudeTouchBar` is the app and `Sources/ctb` the helper.

## License

MIT. See [LICENSE](LICENSE).

Claude, Claude Code and the Claude Code mascot belong to Anthropic. This project is not affiliated with Anthropic.
