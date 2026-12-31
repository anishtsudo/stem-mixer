# Stem Mixer

![Demo: a song plays in Stem Mixer while the vocals, music, drums and bass are switched 

https://github.com/user-attachments/assets/de179c5d-4720-40df-a29c-15b9622f6a51

on and off and a volume slider is moved](docs/demo.gif)

A Mac app that splits a song into vocals, drums, bass and everything else, so you can listen to just the vocals, just the music, or any mix in between.

Drop in an MP3, M4A, WAV or FLAC. [Demucs](https://github.com/adefossez/demucs) separates it on your Mac, using the GPU, and nothing is uploaded anywhere. On an M4, a 4-minute song takes about 20 seconds.

## Install

You need an Apple silicon Mac on macOS 14 or later, Python 3.12 to 3.14, and Apple's command line tools (`xcode-select --install`).

```bash
./build.sh
```

This puts **Stem Mixer** on your Desktop. Double-click it to open it. You can also pass another folder, such as `./build.sh /Applications`.

The first time it opens, it downloads Demucs (about 150 MB). The first song also downloads the model (about 85 MB). After that it works offline.

## Using it

- **Full song**, **Vocals** and **Music** are one-click mixes.
- Each part has an on/off button, an **Only** button and a volume slider.
- Click a waveform to jump to that spot. Space plays and pauses.

Songs can be up to 15 minutes or 300 MB.

## Storage

Everything lives in `~/Library/Application Support/Stem Mixer`: about 890 MB for Demucs and its model, plus about 7 MB per minute of music. Your original files are never changed. To uninstall, delete that folder and the app.

## How it works

| File | What it does |
|---|---|
| `server.py` | Decodes audio with macOS's `afconvert`, runs Demucs in a background thread, and serves the page and the separated parts on `127.0.0.1` |
| `static/index.html` | The mixer. Plays the four parts in sync with the Web Audio API |
| `mac/main.swift` | The app window. Starts the server and stops it on quit |
| `mac/launch.sh` | Installs Demucs on first launch, then starts the server |
| `mac/make_icon.swift` | Draws the app icon |
| `build.sh` | Builds the app |

To run it in a browser instead of the app:

```bash
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python server.py
```
