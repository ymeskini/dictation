# Dictation

A native macOS menu-bar dictation app. Hold a key, speak, and the text is typed at your cursor in whatever app is in front. Recognition runs entirely on the Mac with [TinyASR](https://huggingface.co/TelegramMessenger/TinyASR); no audio leaves the computer.

Languages: English, French and Arabic, with automatic detection between them.

## Use

- **Hold Right Option** and speak; release to insert the text.
- **Tap once** to keep recording hands-free; tap again to finish.
- **Esc** cancels.

A floating pill shows the microphone level and the live transcript while you speak. The hotkey, language, microphone and insertion method are in Settings (menu-bar icon).

The app needs two permissions: Microphone, and Accessibility (for the global hotkey and for typing into other apps).

## Build and install

Requirements: macOS 15 or later on Apple Silicon, Xcode, and Rust (`brew install rustup && rustup default stable`).

```sh
scripts/install.sh
```

This builds the Rust engine, downloads the models from Hugging Face (about 100 MB), builds the app, signs it and installs it to `/Applications/Dictation.app`. If an Apple Development certificate is in the keychain it is used, so the permission grants survive rebuilds; otherwise the app is signed ad hoc.

Other entry points:

- `scripts/build-engine.sh` builds `libtinyasr.a` and unpacks the models into `Resources/Models`.
- `scripts/build-app.sh` builds `build/Dictation.app` without installing.
- `swift test` runs the tests (needs the engine and models).
- `swift run dictation-cli <file.wav> [--lang en|fr|ar|auto]` transcribes a file; `--mic` records from the microphone.

## Layout

| Path | Contents |
| --- | --- |
| `Sources/DictationCore` | Model loading, streaming recognition, language detection, microphone capture |
| `Sources/SystemKit` | Global hotkey, text insertion, permissions, sounds, launch at login |
| `Sources/DictationApp` | Menu-bar app: coordinator, recording pill, settings, onboarding, history |
| `Sources/dictation-cli` | Command-line transcription tool |
| `Vendor/tinyasr` | TinyASR engine source (Rust), vendored from [dkaraush/tinyasr](https://github.com/dkaraush/tinyasr) |

## License

Apache-2.0. The TinyASR engine and models are Apache-2.0 (see `Vendor/tinyasr/LICENSE`); the bundled Silero VAD model is MIT.
