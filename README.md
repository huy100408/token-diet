# Token Diet

![Byte, the Token Diet robot, eating a token block](launch-kit/1-meet-byte.png)

A macOS menu bar app that sits between your AI coding CLI and the model API, and trims tool output before it is sent: repeated file reads, noisy test logs, lockfile dumps. A small robot called Byte shows what got eaten.

It runs a proxy on `127.0.0.1:4848`. Nothing goes to a server of mine, because I don't have one.

Needs macOS 14 or later.

![Dashboard with sample data](launch-kit/2-dashboard.png)

## Install

### From the DMG

1. Download `TokenDiet.dmg` from this repository's Releases page.
2. Open it and drag TokenDiet to Applications.
3. Open the app and press **Install & Activate**.
4. Open a new terminal and run your CLI as usual. Keep Token Diet running.

The release is signed and notarized by Apple. macOS asks once before opening it.

### From source

You need Xcode.

```sh
./scripts/build-dmg.sh      # writes dist/TokenDiet.app and dist/TokenDiet.dmg
```

The build is ad hoc signed. Set `SIGN_IDENTITY` to sign with your own identity, and also `NOTARY_KEY`, `NOTARY_KEY_ID` and `NOTARY_ISSUER` to notarize.

## Supported CLIs

| CLI | How it is routed | Limits |
| --- | --- | --- |
| Claude Code | Automatic | Bedrock and Vertex modes are not routed. |
| Codex CLI | Automatic | Not routed with a custom `model_provider`. |
| Gemini CLI | Automatic | Only with Gemini API key sign-in. |
| Aider | Automatic | |
| Hermes Agent | Manual: you set `model.base_url` in `~/.hermes/config.yaml` | The app shows the exact URL. Works only while Token Diet runs. |
| OpenCode | Manual: you set `baseURL` in `opencode.json` | The app shows the exact URL. Works only while Token Diet runs. |

## What Install changes

- Adds a marked block to `~/.zshrc`, and to `~/.bashrc` and `~/.config/fish/config.fish` if they exist. The originals are copied to `~/.token-diet/backups` first.
- Writes small launcher scripts to `~/.token-diet/bin` and puts that folder first on your `PATH`.
- Records the API base URLs you already use in `~/.token-diet/upstreams.json`, so requests still go to the same place.

The shell block and launchers check that the proxy is answering. If it is not, your CLI talks to the API directly.

## How it works

The proxy only rewrites tool results (file reads and command output) inside requests. Your messages and the system prompt are left as they are. If it cannot parse a request, it forwards the original bytes.

| Stage | What it does | Safe | Aggressive |
| --- | --- | --- | --- |
| Duplicate reads | An identical earlier result is replaced by a short pointer to it. | on | on |
| Lockfiles, binary, ANSI | Omits lockfile and binary dumps and very long minified or base64 lines; removes terminal color codes. | on | on |
| Stack traces and test logs | Folds runs of passing tests and framework stack frames. | on | on |
| Whitespace | Trims trailing spaces and extra blank lines in command output. | on | on |
| Signature skeletons | Folds older source file reads down to imports and declarations. | off | on |

Omitted content is replaced by a `[token-diet: ...]` note, so the model knows something is missing and can ask again. You can switch each stage off, or turn on Bypass to send everything untouched.

![X-Ray with sample data](launch-kit/3-xray.png)

X-Ray shows, per request, what was removed (up to 40 cuts per request, long ones shortened). The Diet Receipt is a picture of your last 7 days that you can copy or save.

## Privacy

Everything stays on your Mac, apart from the requests you were already sending to your model provider (or your own gateway).

- `~/.token-diet/telemetry.db` holds per-request counts (time, CLI, model, tokens) and, for the newest 250 requests, snippets of your prompts' tool results: the removed and replacement lines X-Ray shows. These can include source code, and anything secret that was in that output. The file is readable only by your user.
- API keys pass through the proxy to your provider. They are not logged or stored by it.
- The rc file backups in `~/.token-diet/backups` are copies of your shell files, including any keys you keep there.
- No analytics, no account, no update check.

## Uninstall

1. Press **Uninstall** in the app. This removes the shell block and launchers.
2. If you set up Hermes or OpenCode by hand, undo that edit.
3. Quit the app, open new terminals, and delete the app.
4. To remove your history, settings and rc backups too:

```sh
rm -rf ~/.token-diet
defaults delete dev.tokendiet.app
```

## How much it saves

Less than I hoped. I replayed 24 of my own Claude Code sessions (411 sampled requests, 42.6 million input tokens as reported by the providers) through the engine:

| | Safe | Aggressive |
| --- | --- | --- |
| Input tokens cut, overall | 0.8% | 0.8% |
| Median session | 0% | 0% |
| 90th percentile session | 7% | 7% |
| Best session | 21% | 21% |

Tool output was only about 13% of what those sessions sent. The rest was system prompts, tool definitions, my messages and the model's own turns, which Token Diet does not touch. Sessions that reread the same files or dump lockfiles save the most.

This is one person's usage, rebuilt from local transcripts, with cuts estimated at 4 bytes per token. Yours will differ. The dashboard shows your own number.

The screenshots use three made-up requests chosen to show every feature, so their percentages are much higher than normal use.

## Limits

- **Savings in tokens are not savings in money at the same rate.** Providers bill cached prompt prefixes at a small fraction of the normal input price, so in long sessions the dollar value of a cut token is much lower. The app prices cuts using each request's cached share, at public list prices; unknown models count as $0. On a flat-rate plan you save usage limits, not money.
- **Compression can hide detail** the model needed. It may then read the file or run the command again, which costs tokens.
- **Aggressive mode is riskier.** A skeleton drops function bodies, and folding older reads changes the prompt prefix now and then, which breaks the provider's cache at that point.
- Token counts are partly estimated on your Mac (about 4 bytes per token).
- HTTP and SSE only, no WebSockets.
- A terminal opened while Token Diet was running keeps its proxy variables after you quit. The launchers notice and go direct; other tools that read those variables will fail to connect until you open a new terminal.

## Contributing

Issues and pull requests are welcome. Run `swift test` before sending one. Tests must not touch real config files or port 4848. A new compression rule has to depend only on the content at or before the block it rewrites, or it will break prompt caching.

## License

MIT. Copyright 2026 Brian Nguyen Thai Huy.
