# Launch copy

Run `python3 scripts/check-launch-copy.py launch-kit/launch-copy.md` after editing.

## Name

Count: 10 / 40

```text
Token Diet
```

## Tagline

Count: 47 / 60

```text
Trim the junk from your AI coding CLI's prompts
```

## Short description

Count: 206 / 260

```text
A macOS app that trims repeated file reads, noisy test logs and lockfile dumps from your AI coding CLI's requests before they are sent. Runs locally, open source, with a robot called Byte who eats the junk.
```

## Full description

Count: 385 / 500

```text
Token Diet is a local proxy with a face. It sits between Claude Code, Codex, Gemini CLI or Aider and the API, and trims tool output: duplicate reads, passing-test spam, stack frames, lockfiles. X-Ray shows what was cut. In my own sessions it cut 0.8% of input tokens overall, 21% in the best one. Caching lowers the dollar value further, and cuts can hide detail. Free, MIT, macOS 14+.
```

## Maker comment

Count: 1374 / 5000

```text
Hi, I'm Brian. I made Token Diet because coding CLIs sometimes resend the same stuff: the file they already read, two hundred lines of passing tests, a stack trace that is mostly framework frames.

Token Diet is a small proxy on your own Mac. It rewrites only tool results, never what you typed or the system prompt, and leaves a note wherever it removed something so the model can ask again. It is deterministic and works from the start of the conversation forward, so it does not keep rewriting your history and breaking prompt caching.

What I measured: 0.8% fewer input tokens overall across 411 requests sampled from 24 of my own Claude Code sessions. The median session saved nothing and the best saved 21%. Tool output was only about 13% of what was sent.

What to know before trusting it:

- Cached input is already cheap, so fewer tokens does not mean the same share off your bill.
- Cutting text can hide something the model needed. X-Ray shows you exactly what went.
- Aggressive mode folds older files to signatures. It cuts more and is riskier.
- Your history stays in ~/.token-diet/telemetry.db, including snippets from the last 250 requests.

Claude Code, Codex, Gemini CLI (API key sign-in) and Aider are routed automatically. Hermes Agent and OpenCode need one config line. It is MIT licensed, and I would like to hear where it cuts something it should not.
```

## Show HN

Title:

Count: 76 / 80

```text
Show HN: Token Diet – a local proxy that trims AI coding CLI prompts (macOS)
```

Text:

Count: 1036 / 2000

```text
I built a macOS app that runs a proxy on 127.0.0.1 and trims tool results in requests from Claude Code, Codex, Gemini CLI and Aider: identical repeated reads, passing-test lines, framework stack frames, lockfile and binary dumps, ANSI codes.

The part I cared most about is prompt caching. Rewriting earlier messages differently from one turn to the next would break the cached prefix and cost more than it saves, so rules depend only on content at or before the block they change. The exception is the optional Aggressive mode, which folds older files in steps and breaks the cache once per step.

Measured: 0.8% fewer input tokens overall across 411 requests sampled from 24 of my own Claude Code sessions. The median session saved nothing and the best saved 21%. Tool output was only about 13% of what was sent.

Limits: cached tokens are cheap, so token savings overstate dollar savings; compression can hide detail; token counts are partly estimated; HTTP only.

Swift, no dependencies, MIT: https://github.com/huy100408/token-diet
```

## r/MacApps

Title:

Count: 85 / 300

```text
Token Diet: a free, open source menu bar app that trims what your AI coding CLI sends
```

Text:

Count: 780 / 3000

```text
I made a small native app for people who use AI coding tools in the terminal. It runs locally, cuts repeated file reads and noisy logs out of requests, and shows you what it cut. There is a robot called Byte who chews while it works and naps when you turn it off.

Measured: 0.8% fewer input tokens overall across 411 requests sampled from 24 of my own Claude Code sessions. The median session saved nothing and the best saved 21%. Tool output was only about 13% of what was sent.

macOS 14+, SwiftUI, MIT licensed, no account and no analytics. It does edit your shell startup file when you press Install (it backs it up and Uninstall removes the block). Snippets from your last 250 requests are stored locally so you can inspect the cuts.

https://github.com/huy100408/token-diet
```

## r/ClaudeAI

Title:

Count: 86 / 300

```text
I made a local proxy that trims repeated reads and test spam from Claude Code requests
```

Text:

Count: 924 / 3000

```text
Claude Code sometimes carries the same file twice, long test output or deep stack traces in its context. Token Diet is a macOS app that trims those tool results before the request leaves your Mac. Your messages and the system prompt are not touched.

It is built around prompt caching: Safe Mode rewrites a block the same way every turn, so the cached prefix stays identical.

Measured: 0.8% fewer input tokens overall across 411 requests sampled from 24 of my own Claude Code sessions. The median session saved nothing and the best saved 21%. Tool output was only about 13% of what was sent.

Be aware: cache reads are already cheap, so the money saved is much smaller than the token count suggests, and on a subscription you save usage limits rather than money. Cutting output can hide detail. Aggressive mode is riskier. Bedrock and Vertex modes are not routed.

Open source (MIT): https://github.com/huy100408/token-diet
```

## X

Count: 253 / 280

```text
I made Token Diet: a free Mac app that trims repeated file reads and noisy logs from your AI coding CLI's prompts, locally. A little robot eats the junk.

On my own sessions: 0.8% overall, 21% at best. See yours.

https://github.com/huy100408/token-diet
```
