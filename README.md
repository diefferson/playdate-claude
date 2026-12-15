# Claude Remote for Playdate

Follow Claude Code's messages, answer permission requests and questions, and open and continue past conversations from a Playdate, over Wi-Fi. The app is available in English and Portuguese.

Unofficial project, not affiliated with Anthropic or Panic. Tested on macOS only.

<p align="center">
  <img src="docs/screenshots/live.png" width="32%" alt="Claude's answer on the live messages screen">
  <img src="docs/screenshots/permission.png" width="32%" alt="A permission request: A allows, B denies">
  <img src="docs/screenshots/question.png" width="32%" alt="A question from Claude with its options">
  <img src="docs/screenshots/conversations.png" width="32%" alt="The list of past conversations">
  <img src="docs/screenshots/conversation.png" width="32%" alt="A past conversation, open">
  <img src="docs/screenshots/reply.png" width="32%" alt="The reply menu with quick replies">
</p>

The screens are real captures from the device, showing sample conversations, placed on a drawing of the Playdate.

```
Claude Code --plugin (hooks)--> bridge on your computer <--Wi-Fi-- app on the Playdate
```

- `plugin/`: the Claude Code plugin. It carries the hooks (`hooks/hooks.json`), the scripts that start the bridge and forward events (`scripts/`), and the bridge itself (`bridge/`). It only needs Node 18+.
  - `bridge/server.mjs`: the bridge. It receives Claude Code's hooks and serves the Playdate.
  - `bridge/sessions.mjs`: reads Claude Code's saved conversations from `~/.claude/projects`.
  - `bridge/voice.mjs`: receives the audio recorded on the Playdate and transcribes it with whisper.cpp.
  - `bridge/texts.mjs`: the texts the bridge sends to the Playdate, in Portuguese and English.
- `.claude-plugin/marketplace.json`: makes this folder a plugin marketplace, so the plugin can be installed from it or from a GitHub repository.
- `playdate/Source/`: the app (Lua); `strings.lua` holds the English texts.
- `tools/simulador.mjs`: plays the Playdate's part in a terminal, to test without the device.
- `tools/install-hooks.mjs`: the manual route, without the plugin: turns the hooks on and off directly in `settings.json` (`hooks.example.json` shows what it writes).

The bridge keeps your data in `~/.playdate-claude`: `config.json` (port and token), the voice model in `models/`, and its log in `bridge.log`. To use another folder, set `PLAYDATE_CLAUDE_HOME`.

The bridge's own log and command-line output, the `/playdate-remote:ponte` command name and the code comments are in Portuguese.

## 1. Install the plugin

```bash
claude plugin marketplace add diefferson/playdate-claude
```

```bash
claude plugin install playdate-remote@playdate-claude
```

With a local copy of the repository, give the first command the folder's path, which must start with `./` (for example `./playdate-claude`; a bare `.` is refused). The plugin applies to sessions opened afterwards, in the terminal and in the desktop app.

The plugin does two things:

- when a session starts, it starts the bridge in the background if it is not already running (the bridge keeps running after the session closes);
- it forwards your messages, the end of each turn, notifications and permission requests to the bridge. With the bridge off this fails silently and Claude carries on as usual.

Inside Claude Code, `/playdate-remote:ponte` shows the bridge's state; with `start`, `stop` or `log` it starts it, stops it or shows its log, and with `pair` it opens pairing (see [Pair the Playdate](#5-pair-the-playdate-with-your-computer)). Outside Claude Code, `sh plugin/scripts/bridge.sh status` does the same. To stop the plugin from starting the bridge by itself, create the file `~/.playdate-claude/no-autostart`. If macOS asks whether Node may accept incoming connections, allow it.

If you had already turned the hooks on by the manual route, turn them off, or every event arrives twice:

```bash
node tools/install-hooks.mjs --remove
```

To try the plugin in a single session without installing it: `claude --plugin-dir plugin`.

## 2. Run the bridge by hand (optional)

```bash
node plugin/bridge/server.mjs
```

Useful to watch the log live or to change options: `--port 8765`, `--host <ip>` (if it picks the wrong network interface), `--wait 300` (seconds a request waits for the Playdate), `--read-only` (the Playdate reads past conversations but cannot send messages), `--sessions 40` (how many conversations to list), `--claude <command>` (which `claude` to use for replies), `--data <folder>` (another data folder). The port can also be changed in `config.json`.

Without the plugin, the hooks can be turned on with `node tools/install-hooks.mjs`, which adds the four hooks in `hooks.example.json` to your `~/.claude/settings.json`, leaves the existing ones alone, and keeps a copy in `settings.json.antes-do-playdate`.

The hooks are `command` hooks that call the bridge with `curl`. `http` hooks do not work here: with Claude Code's sandbox on, they go through the sandbox proxy, which refuses `127.0.0.1` with a 403 error.

## 3. Test without a Playdate

With the bridge running, in another terminal:

```bash
node tools/simulador.mjs
```

Claude's messages show up there, and permission requests can be answered with `a` or `b`. The simulator's prompts are in Portuguese.

## 4. Install on the Playdate

The built app is on the [releases page](https://github.com/diefferson/playdate-claude/releases/latest): upload `ClaudeRemote.pdx.zip` at <https://play.date/account/sideload/> and download the app on the device (Settings > Games).

To build it yourself, with the [Playdate SDK](https://play.date/dev/) installed, the device connected over USB and unlocked, and the Playdate Simulator closed:

```bash
./build.sh && ./install-usb.sh
```

The app is copied to the device and opened. Without a cable, sideload `build/ClaudeRemote.pdx.zip` the same way as the released one.

The app carries nothing from your computer, so the same build works for anyone.

## 5. Pair the Playdate with your computer

The first time, the app opens on its **Pair** screen. On the computer, with the Playdate and the computer on the same Wi-Fi network, run in Claude Code:

```
/playdate-remote:ponte pair
```

or, in a terminal, `sh plugin/scripts/bridge.sh pair`. It prints the computer's address, the port and a 6-digit code that is valid for 5 minutes. Enter them on the Playdate (left/right choose a field, up/down or the crank change it) and press A; the first time, the Playdate asks whether the app may use the network: accept it. The app saves the pairing on the device and connects.

With the Playdate connected over USB and the app open (macOS only), there is nothing to type: the bridge sends the address and code over the cable and the app pairs by itself.

If the computer's address changes, or you move to another computer, the app shows that it cannot find the bridge: press A there to pair again. The address fields start from the previous one.

## Controls

| Screen | Controls |
|---|---|
| Live messages | Crank or up/down scroll; left/right switch messages; A jumps to the latest; B opens the conversations |
| Conversations | Crank or up/down choose; A opens; B goes back |
| Open conversation | Crank or up/down scroll; left/right switch messages; A replies; B goes back |
| Reply | Up/down choose a quick reply, "Speak..." (voice) or "Type..." (the Playdate keyboard); A sends; B goes back |
| Speak | While recording: A stops and transcribes, B cancels. While reviewing the text: A sends, B discards |
| Pair | Left/right choose a field; up/down or the crank change it; A pairs; B goes back (when already paired) |
| Permission | A allows, B denies |
| Question | Up/down choose, A confirms (or toggles, in multiple choice), B leaves it to be answered on the computer |

In the system menu: "no accents" (on by default, because the Playdate's system font has no accented letters), "stay awake" (turns off auto-lock; uses more battery) and "language".

## Languages

The app has English and Portuguese, switched with the "language" item in the system menu; the choice is saved on the device. The Playdate only reports English or Japanese as its system language, so the app cannot follow it: it starts in English.

The language applies to the screens, the bridge's messages, the quick replies and voice transcription. The app states its language in every request and the bridge answers in it; the bridge's log on the computer is always in Portuguese.

To add or change texts: `playdate/Source/strings.lua` (app; the key is the Portuguese text used in `L("...")`) and `plugin/bridge/texts.mjs` (bridge). `lua test/app.test.lua` reports any app text without a translation.

## Past conversations

The bridge lists the 40 most recent Claude Code conversations on this computer, across all projects, and shows only what you and Claude wrote (no tool calls). On the last message, right fetches whatever arrived since.

Replying runs `claude -p --resume <conversation> "<text>"` in the conversation's folder, so:

- the `claude` command-line tool must be installed and signed in (`claude`, then `/login`). If it fails, the reason shows up on the Playdate as a notice;
- Claude's answer arrives on the live messages screen;
- that turn runs outside the desktop app: a conversation that is open in the Claude app does not show the new message until it is reopened, and it is best not to reply from the Playdate to a conversation Claude is working in at that moment;
- one reply at a time per conversation, with a 30-minute limit.

The quick replies can be changed in `~/.playdate-claude/config.json`, under the `"replies"` key (a list of up to 8 texts, used in both languages).

## Voice replies

In "Reply", choose "Speak...": the Playdate records from its microphone (up to 20 seconds), sends the audio to the bridge, and the transcribed text comes back for you to check before sending. The first time, the Playdate asks for microphone access. Speak close to the device: the bar on screen shows the volume, and a recording with only background noise comes back as "I heard nothing".

The Playdate's Wi-Fi uploads about 30 KB per second, so the app compresses the audio first (11 kHz, 8-bit mu-law: 11 KB per second of speech) and sends it in a single request. Measured on the device, after the recording stops: 4 seconds of audio take about 5 seconds until the text appears; 12 seconds take about 10.

Transcription runs on your computer with [whisper.cpp](https://github.com/ggml-org/whisper.cpp); the audio does not leave your network. To set it up:

```bash
brew install whisper-cpp
```

```bash
mkdir -p ~/.playdate-claude/models && curl -L -o ~/.playdate-claude/models/ggml-large-v3-turbo-q5_0.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin
```

When it starts, the bridge says whether voice is active. Without whisper.cpp or without the model, "Speak..." does not appear on the Playdate.

Settings in `~/.playdate-claude/config.json`: `"voiceLang"` (by default voice is transcribed in the app's language; `"pt"` or `"en"` fixes one, `"auto"` detects it), `"model"` (path to another model, relative to the data folder), `"whisper"` (another executable) and `"voicePrompt"` (a vocabulary hint; the default one, which exists in both languages, teaches terms such as "commit" and "pull request"). On the command line: `--whisper`, `--model`, `--lang`.

The first transcription after the computer starts takes longer (about 8 seconds on the machine it was measured on); later ones take about 2 seconds. The bridge logs the volume of each recording (peak and average), which helps tune the silence threshold in `plugin/bridge/voice.mjs` (`SILENCE_RMS`).

## Security

With past conversations enabled, anyone who has the token can also read your conversation history and send instructions to Claude in your project folders. For read-only access, start the bridge with `--read-only`.

Anyone who has the token can approve Claude's permission requests. It travels over unencrypted HTTP on the local network, so use this only on networks you trust. The token is also stored in `~/.playdate-claude/config.json`, readable by any program running under your account. To change it, delete that file, restart the bridge and pair the Playdate again.

Pairing hands the token to whoever presents the code: 6 digits, asked for on the computer itself, valid for 5 minutes and for one use, and closed after 5 wrong attempts. The code and the token also travel unencrypted on the local network.

The bridge started by the plugin listens on the local network for as long as the computer is on, even with no Claude session open. To stop it: `sh plugin/scripts/bridge.sh stop`.

## Tests

```bash
node test/bridge.test.mjs
```

```bash
lua test/app.test.lua
```

The second one runs the app's logic against a stand-in for the SDK.

With the device on USB, `test/device.py` captures the screen, simulates buttons and shows the app's log:

```bash
python3 test/device.py shot screen.png
```

`tools/mockup.py` places such a capture on a drawing of the Playdate, as in the images above (it needs `rsvg-convert`, from `brew install librsvg`):

```bash
python3 tools/mockup.py screen.png mockup.png
```

## License

[MIT](LICENSE).
