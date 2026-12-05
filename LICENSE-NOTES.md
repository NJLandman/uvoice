# Licence notes (uVoice)

## uVoice's own code

MIT, Copyright 2026 NJ Landman (`LICENSE.txt`). This was already the licence chosen in the project, so it is kept. NICO TO CONFIRM: if you would rather publish this repository as all rights reserved like the other three, delete `LICENSE.txt` and change the last section of the README.

## Third-party parts (not stored in this repository)

| Part | Use | Licence |
|---|---|---|
| Microsoft VibeASR.cpp (pinned commit c4334009c88060f86cdbbd684b62662f710b6c20) | Speech engine | MIT, Copyright Microsoft Corporation (`LICENSE.VibeASR.cpp`) |
| VibeVoice-ASR-BitNet model files | Speech model, downloaded from Hugging Face | MIT, per the project notice (`NOTICE.txt`) |
| llama.cpp fork used by VibeASR.cpp (a fork named in `uvoice-setup.ps1`, pinned commit) | Runs the model | MIT is expected for llama.cpp. NICO TO CONFIRM against the fork's own licence file. |
| w64devkit (MinGW toolchain) | Compiles the service | Downloaded by the setup script. Check its licence page. |

The Microsoft licence text is kept so the notice travels with any copy of this code.

## Test audio

The scripts refer to a sample file called `jfk.wav`. It is not included. Use your own test clip.
