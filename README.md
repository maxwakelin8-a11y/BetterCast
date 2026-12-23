<h1 align="center">
  <img src="docs/images/icon.png" alt="BetterCast app icon" width="128" height="128"><br>
  BetterCast
</h1>

<p align="center">
  Dictation that runs on your Mac, inside a native launcher.
</p>

BetterCast is a fork of [Tinycast](https://github.com/abue-ammar/tinycast) by Abue Ammar, with its
dictation rebuilt. The launcher, clipboard history, snippets, window management and the rest are
Tinycast's work. If you want the launcher without this dictation, install Tinycast.

## Dictation

- **Local speech recognition.** Cohere Transcribe 2, or the smaller Nano, both 4-bit. Neither is
  bundled; Settings downloads the one you choose. Audio is never uploaded.
- **Talk from anywhere.** Hold 🌐 to talk, double-tap it to keep recording hands-free, or use a key
  chord or a mouse button.
- **Modes.** Each has its own rewriting, vocabulary, context and output, and can switch on by itself
  for an app or website.
- **Rewriting.** Apple Intelligence on the Mac, or a provider you set up yourself.
- **Vocabulary, replacements and spoken snippets.**
- **History** you can search, replay, reprocess and export.
- **Audio and video files**, transcribed to text or subtitles.
- **Draw** on the screen while you talk, and keep the picture with the recording.
- **A `bettercast` command and MCP server**, and pop-ups that let you answer Claude Code, Codex or
  Cursor by voice.

[How dictation works](docs/features/dictation.md)

## Build

There are no downloads yet. You need an Apple silicon Mac with macOS 26 or newer, and Xcode 27.

1. Create the local signing identity: [signing.md](docs/signing.md).
2. Open `Tinycast.xcodeproj` and run the `Tinycast` scheme.

The project, module and folders keep Tinycast's name so changes from upstream merge cleanly.
`website/` is Tinycast's site and isn't used here. More in [development.md](docs/development.md).

A build has its own bundle ID and settings, so it runs beside Tinycast. It never updates itself:
see [updates.md](docs/features/updates.md).

## Support

Tinycast's author made nearly everything here. [Support Tinycast](https://tinycast.dev/support).

## License

[AGPL-3.0](LICENSE), like Tinycast. Third-party notices are in [NOTICE.md](NOTICE.md).
