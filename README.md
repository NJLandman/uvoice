# uVoice

uVoice is a small offline speech-to-text app for Windows. It turns a WAV or MP3 recording into text on your own computer, and nothing is sent to the internet. A service listens only on `127.0.0.1`, keeps the speech model in memory, and deletes each recording as soon as it has been transcribed. Other apps on the same computer can call it over a plain local HTTP request.

The speech engine is Microsoft's VibeASR.cpp with the VibeVoice-ASR-BitNet model (both MIT-licensed). uVoice is the wrapper around it: the background service, the window, and the scripts.

## What is in it

- `uvoice.cpp`: the local HTTP service (health check and transcribe), with a 50 MB upload cap, WAV and MP3 only, an optional token, and no user input passed to a shell.
- `uVoiceApp.cs`: one branded window with Start and Stop, a status light (amber while the model loads, green when ready), drop a clip or Record, Transcribe and Copy.
- Scripts to set up, compile, start, stop and test it (`uvoice-setup.ps1`, `compile-app.ps1`, `start-uvoice.bat`, `stop-uvoice.bat` and the test scripts).
- `uvoice.json.example`: the settings file (port, threads, upload cap and an optional token).

## Calling it from another app

```
curl http://127.0.0.1:8765/health
curl -s -X POST http://127.0.0.1:8765/transcribe --data-binary "@clip.wav" -H "Content-Type: audio/wav"
```

A good reply looks like `{"text":"...","seconds":11.0,"rtf":1.27}`. If you set a `token` in `uvoice.json`, every transcribe call must send it as `Authorization: Bearer <token>` or in an `X-uVoice-Token` header.

## How it was built

Nico Landman built uVoice in November 2026 with Grok Bot. Grok Bot wrote the service and the window and ran the build and the tests from his brief. A dedicated uVoice bot now owns it.

## Status

- Works on the author's laptop. On an 11-second clip, tests took between about 9 and 14 seconds on that older machine.
- Open items: a security review, and whether the 50 MB recording cap should rise.
- There is no installer. The scripts expect the original folder layout (a `uVoice` folder holding `src`, `models`, `tools` and `src-uvoice`), so treat them as reference for how it was put together.

## Not included

The Microsoft engine source, the model files (over 1 GB), the MinGW toolchain, test recordings, logs and any built `.exe`. `uvoice-setup.ps1` shows how each is downloaded at a pinned version.

## Licence

MIT for uVoice's own code (`LICENSE.txt`, Copyright 2026 NJ Landman). The Microsoft engine and model are MIT as well. See `LICENSE-NOTES.md`.
