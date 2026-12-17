# shireitou

shireitou is a cross-platform (Flutter/Dart) agents view. It starts, monitors, steers and reviews coding-agent sessions on [Agent Host Protocol](https://microsoft.github.io/agent-host-protocol/) hosts. Its UX is modeled on the GitHub Agents view and Cursor's Agents Window.

> Status: usable for chat and review, on the web and as macOS and Linux desktop apps. Push notifications for a closed app are not built; see [GAPS.md](GAPS.md).

## Features

The requirements are in [specs/agents-view.md](specs/agents-view.md).

### Sessions

- Connects to several hosts at once and remembers recent hosts. The hosts open at the last run reconnect on start.
- Lists sessions in one inbox with Pinned, Chats, and one section per working directory. Rows show the repository when the host reports it, and the host's name when several hosts are open.
- Opens a session's history and pages in older turns when the host windows it. A rail of turn markers jumps between turns.
- Switches between a session's chats, including subagents and side chats.
- Forks a chat from a finished turn when the host's agent supports it, as [pi-agent-host-protocol](https://github.com/toumorokoshi/pi-agent-host-protocol) does.
- Starts new sessions from a draft in the session pane. The draft sets the host, agent, model and its options (such as the thinking level), a folder browsed on the host, and the agent's settings (such as the mode).
- Shows background work, canvases, and session details. For a pi session, the details show its pi session ID in a one-line field with a copy button on the right (it names the session file that `pi --resume` takes). Working directory paths use the same field.
- The session header links to the branch's pull request. Its "…" menu holds the details and actions.

### Replies and tool calls

- Streams replies with highlighted code, typeset TeX math and Mermaid diagrams.
  A `mermaid` code fence renders locally when it closes. Use **Show source**
  to read the diagram's text or **Copy code** to copy it.
- Timestamps each turn. Copies a reply as markdown or as HTML.
- Copies a selection with its links and formatting as rich text, which pastes into mail, docs and chat. Copies a link from the right-click dialog.
- Folds each turn's tool calls into one "Completed N steps" line. Similar calls are grouped, and each call shows roughly how long it ran. The app times the calls itself because the protocol does not report durations.
- Shows live terminal output and inline diffs.
- Shows agents' todo lists as checklists. Plan reviews take a choice plus feedback.
- Opens file paths that a reply prints, relative to the session's folder, in a file viewer in the side pane. Desktop apps read the file over the system `ssh`, as the terminal does.

### Input and approvals

- Sends, queues, edits and reorders follow-ups, or sends a queued one now. Syncs drafts.
- Stops turns.
- Answers tool approvals with the host's options, risk assessments, edited input and result confirmation.
- Answers input requests, including those from other chats.
- Completes sign-in prompts with OAuth in the browser (PKCE) or a pasted token. Refreshes expired tokens.
- Completes `/` skills and commands in the composer and follow-up box from the host's `completions`.
- Runs one prompt as several runs to compare and pick from.
- Dictates into the composer with OpenAI's Whisper, run on the device. Words appear as you speak. Available in desktop and mobile apps. See [docs/dictation.md](docs/dictation.md).
- The composer has mode, model and effort chips, and a round send button that turns into a stop button while the agent works.

### Review and inbox

- Reviews changesets: files, diffs, "reviewed" marks and host operations.
- Filters, searches and sorts sessions in the inbox header. Search takes `agent:`, `status:`, `repo:` and `host:` qualifiers.
- A session's menu renames it, archives it, and marks it read or unread. Hovering a row shows pin and "mark as done" buttons and a hover card.
- Swipe left to archive a session, or select several sessions at once.
- Reorders folders by drag and drop. The folder order and collapsed folders are remembered.
- Shows the attention count in the window title.

### Desktop and web

- Notifies with a chime when a session needs input, finishes or fails. The desktop apps do this, and the web app does so where the browser allows.
- Keyboard shortcuts start sessions, search, step through sessions, stop turns and focus the composer. The macOS menu bar has them too. See [Trying it](#trying-it).
- Opens a session's folder, or a folder's header, in VS Code, VS Code Insiders or Cursor. For a remote host, this uses Remote - SSH. See [docs/open-in-editor.md](docs/open-in-editor.md).
- Runs a VS Code-style terminal panel under the session, which runs the system `ssh` to the host in the session's folder. Open it with Alt+T or Ctrl+\`. Desktop apps only. See [docs/terminal.md](docs/terminal.md).
- Sets the appearance to light, dark, or the system setting, with colour themes from VS Code, Neovim and Emacs favourites such as Dracula, Catppuccin, Tokyo Night, Gruvbox, Solarized and Nord. See [docs/themes.md](docs/themes.md).

## Screenshots

The sessions and data below are made up (`just docs-screenshots`
renders them; see [docs/testing.md](docs/testing.md)).

![A finished session: the inbox, the folded steps, a reply with a table and code, and the composer](docs/images/desktop-dark.png)

![A session waiting on a tool approval](docs/images/tool-approval.png)

| Desktop                                                     | Phone                                                      |
| ----------------------------------------------------------- | ---------------------------------------------------------- |
| ![The light theme](docs/images/desktop-light.png)           | ![The session list on a phone](docs/images/phone-list.png) |
| ![The Tokyo Night theme](docs/images/theme-tokyo-night.png) | ![A session on a phone](docs/images/phone-session.png)     |

## Layout

- [`packages/ahp_client/`](packages/ahp_client/): pure-Dart AHP client (no
  Flutter dependency). Wire types, pure reducers, and the WebSocket JSON-RPC
  connection.
- [`packages/ahp_fake_host/`](packages/ahp_fake_host/): a scripted AHP
  host for tests that asks for tool approvals, input and MCP sign-in
  (with an in-process OAuth authorization server),
  streams terminals, edits files into changesets, spawns subagent chats
  and serves a windowed long session (see
  [docs/fake-host.md](docs/fake-host.md)).
- [`packages/ahp_wire_gen/`](packages/ahp_wire_gen/): generates the client's
  wire types from the vendored AHP 1.0.0 JSON Schemas (see
  [docs/wire-types.md](docs/wire-types.md)).
- [`packages/flutter_pty/`](packages/flutter_pty/): flutter_pty 0.4.2
  vendored, built by a Dart build hook: processes in a pseudo-terminal
  for the terminal panel (see [docs/terminal.md](docs/terminal.md)).
- [`app/`](app/): the Flutter app (macOS, Windows, Linux, iOS, Android, web).
- [`examples/`](examples/): recorded AHP traffic used by tests.

The root `pubspec.yaml` is a [pub workspace](https://dart.dev/tools/pub/workspaces),
so one `flutter pub get` at the root resolves every package.

## Documentation

- [docs/architecture.md](docs/architecture.md): how the code is organized.
- [docs/wire-types.md](docs/wire-types.md): how the AHP wire types are
  generated from the JSON Schemas, and how to upgrade the protocol version.
- [docs/fake-host.md](docs/fake-host.md): the scripted fake host and the
  tests that use it.
- [docs/testing.md](docs/testing.md): the test layers, pi with its faux
  model, breaking connections, and the browser tests.
- [docs/desktop.md](docs/desktop.md): macOS, Linux and Windows builds,
  dependencies, window behavior and the desktop smoke test.
- [docs/mobile.md](docs/mobile.md): iOS and Android builds, permissions,
  secure storage, sign-in and the mobile smoke test.
- [docs/themes.md](docs/themes.md): the colour themes, where their
  colours come from, and how to add one.
- [docs/open-in-editor.md](docs/open-in-editor.md): opening a session's
  folder in VS Code (editor settings, the Remote - SSH URLs).
- [docs/terminal.md](docs/terminal.md): the terminal panel (the `ssh`
  command, `~/.ssh/config`, the vendored pty).
- [docs/dictation.md](docs/dictation.md): dictation with Whisper or
  Parakeet on the device (the models, how live text works, the model
  download, platforms).
- [docs/packaging.md](docs/packaging.md): packages, the app icon, the
  release workflow and the signing secrets it uses.
- [specs/agents-view.md](specs/agents-view.md): UI and feature requirements.
- [specs/agent-host-protocol-client.md](specs/agent-host-protocol-client.md):
  requirements for the Dart AHP client.
- [specs/push-relay.md](specs/push-relay.md): design of the push relay
  for notifications while the app is closed (not built).
- [docs/research/agents-view-research.md](docs/research/agents-view-research.md):
  research and sources.
- [GAPS.md](GAPS.md): open questions and work not yet done.
- [DESIGN-DECISION-LOG.md](DESIGN-DECISION-LOG.md): design decisions, by date.

## Development

Requires Flutter 3.47.7 (Dart 3.13), Node.js (for prettier), and
[just](https://github.com/casey/just).

```sh
flutter pub get          # resolves the whole workspace
just lint                # prettier, dart format, dart/flutter analyze
just fix                 # dart fix, then format
just test                # unit and widget tests, client flows on the fake host
just fake-host           # run the scripted fake host (prints its URL)
just test-fake-host-app linux   # drive the app against the fake host
just test-fake-host-app flutter-tester   # the same, headless
just test-integration    # ahp_client against pi (no API key: pi's faux model)
just pi-faux-host        # run pi with its scripted faux model (prints its URL)
just test-pi-app linux   # drive the app against pi with the faux model
just test-web            # the web build in Chromium with Playwright
just test-model          # a real model turn through pi (costs tokens)
just test-whisper        # dictation with each real speech model (downloads them)
just test-desktop linux  # desktop smoke test against pi (see docs/desktop.md)
just test-mobile <id>    # mobile smoke test on an emulator/simulator (docs/mobile.md)
just docs-screenshots    # re-render docs/images (macOS; see docs/testing.md)
just icons               # re-render the app icons (see docs/packaging.md)
just themes              # regenerate the colour themes (see docs/themes.md)
just android-keystore <file.jks>   # create the Android release key and its secrets
just codegen             # regenerate the wire types (and freezed code)
just fetch-schema        # re-download the vendored AHP 1.0.0 JSON Schemas
just run                 # flutter run -d chrome (skips pub get)
just run macos           # needs a full Xcode install
just run linux           # needs GTK 3, CMake, Ninja, clang, libsecret
just run windows         # needs Visual Studio 2022 with C++ desktop tools
just run chrome 'ws://127.0.0.1:63877?tkn=...'   # prefill the host URL
just run macos --pub-get=true   # resolve dependencies before launching
just serve-web           # build the web app, serve it on port 8080 (all interfaces)
just serve-web 8080 'ws://127.0.0.1:63877?tkn=...'   # same, host URL prefilled
```

## Trying it

1. Start a host. From a
   [pi-agent-host-protocol](https://github.com/toumorokoshi/pi-agent-host-protocol)
   checkout (needs a model provider configured for pi in `~/.pi/agent`):

   ```sh
   node src/bin/pi-agent-host-protocol.ts --pi-mode embedded
   ```

   It prints `pi-agent-host-protocol listening on ws://127.0.0.1:<port>?tkn=…`.
   To keep test sessions out of your real pi history, add
   `--session-dir /tmp/pi-sessions`.

2. Run the desktop app (`just run linux` or `just run macos`; see
   [docs/desktop.md](docs/desktop.md)), the app in Chrome (`just run`), or
   build and serve the web app for any browser (no Chrome needed):

   ```sh
   just serve-web   # open http://<this machine>:8080
   ```

   It listens on all interfaces, so other machines can open it too. The
   host's `ws://` URL must then be one the browser can reach, too.

3. Paste the whole `ws://…?tkn=…` URL into the connect screen, optionally
   with a name. Hosts you connect to are remembered (in secure storage)
   under **Recent hosts**, most recent first, where you can reconnect, edit
   or forget them.

4. Pick a session, or press **+** to start one: a draft opens in the
   session pane, laid out like a session; choose the agent and folder
   above its box and the model with the chips along its bottom, write
   the prompt and press Enter: the new session is listed atop the
   sidebar and shown at once ("Initializing…") while the host creates
   it, and the pane switches to it when it is ready. In a session, Enter sends a
   follow-up (or queues it while the agent works), Alt+Enter steers the
   running turn at the agent's next step, Cmd/Ctrl+Enter stops the
   running turn and sends it at once, Shift+Enter adds a newline, and the round stop button (the
   send button while the agent works and the box is empty) cancels the
   turn. A queued message's "Send now" sends it the same way, and its
   "Steer" menu item promotes it to the steering message. ↑ in the empty box edits the newest queued message (Enter
   re-queues it), or else recalls your earlier messages to edit and send
   again; ↓ steps back. The pencil beside your latest message (running or
   finished) edits it in place and restarts from it, dropping that turn
   and its reply (the host must accept `chat/truncated`, as
   pi-agent-host-protocol does).

   Shortcuts (Cmd on macOS, Ctrl elsewhere): Cmd/Ctrl+N new session,
   Cmd/Ctrl+K show and focus the search field (with `agent:`, `status:`, `repo:` and
   `host:` qualifiers), Alt+↓/↑ next and previous session, Cmd/Ctrl+.
   stop, Cmd/Ctrl+L focus the follow-up box, Cmd/Ctrl+Alt+B open or close
   the review pane (wide windows; it starts closed), Cmd/Ctrl+Alt+↑/↓
   previous and next turn in the open chat, and Cmd/Ctrl+= (or +),
   Cmd/Ctrl+-, Cmd/Ctrl+0 to increase, decrease and reset the font size. Right-click or
   long-press a session to rename it, archive it, mark it read or unread,
   or select several; swipe it left to archive it, or hover it and click
   the check to mark it done. The filter icon above the list picks the
   filter and sort; the "…" menu holds Select, Add host…, Reconnect, Disconnect,
   Appearance (light, dark or the system's setting, and a dark and a
   light colour theme from VS Code, Neovim and Emacs favourites such as
   Dracula, Catppuccin, Tokyo Night, Gruvbox, Solarized and Nord)
   and each host's status, Retry and Editor settings…. Click a session's
   title in its header to rename it.

`just test-integration` launches pi-agent-host-protocol from
`PI_AHP_HOST_DIR` (default: `../pi-agent-host-protocol`, a sibling of this
repo, with `npm ci` run in it) in an isolated temp directory, and is skipped
when no checkout exists. Its client flows, `just test-pi-app` and
`just test-web` use pi's scripted faux model, so they need no API key; see
[docs/testing.md](docs/testing.md).
`just test-model` does the same but with your `~/.pi/agent` providers, and
sends one tiny real turn; CI does not run it.
