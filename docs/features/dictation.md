# Dictation

Hold the Globe key, talk, let go, and the words land in the app in front. Dictation is off until it is
turned on, runs on this Mac, and is English only. It is the part of BetterCast that is not Tinycast's. How
it listens and draws follows [Hex](https://github.com/anomalyco/hex); see [NOTICE.md](../../NOTICE.md).

A recording goes through five steps, each its own type:

1. `DictationCapture` records 16 kHz mono.
2. `DictationPieceTranscriber` has the recording transcribed at its pauses while the rest is still being
   said, and sets every finished sentence aside.
3. `DictationModelStore` hands the audio to the helper, which runs Cohere Transcribe 2 or 2 Nano as a 4-bit
   GGUF on the GPU through [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp).
4. `DictationProcessor` applies the vocabulary and the word rules (`DictationCleanup`), then asks a
   language model for a rewrite when the mode wants one.
5. `DictationDelivery` puts the result into the app in front, onto the clipboard, or both.

`DictationCoordinator` runs them, and owns the shortcut, the panel and the `DictationSession`.

`Sources/DictationCore/` holds what the app and `Helpers/DictationHelper/` share: model metadata, audio
segmentation and messages. `Packages/SpeechEngine` wraps a prebuilt static library, which
`Scripts/build-speech-engine.sh` rebuilds from a pinned commit without Xcode.

## Invariants

- **Only `DictationCoordinator` records.** `AppCore` owns the model store and the coordinator; the
  microphone session, panel and focused target belong to the coordinator alone. Launching the app or
  opening Settings never starts a recording.
- **The enable switch is consent.** It explains microphone and Accessibility access before turning on. No
  Dictation preference travels in a backup, so importing settings cannot arm a recording shortcut.
- **A stale recording never pastes.** Every step after an `await` checks that its `DictationSession` is
  still the current one, and the check runs again when a queued insertion runs.
- **Speech is never just dropped.** A rewrite that fails or can't be trusted falls back to the plain
  words, and a paste that fails leaves them on the clipboard.
- **A rewrite is checked before it is used.** `DictationRewriteGuard` rejects an answer, a refusal, a
  number nobody said, or a text that lost too much or opens with words that weren't spoken.
- **Audio never leaves the Mac.** Only text goes to a language model, and only to another machine when
  the mode's model is one the person set up in AI settings. The default is Apple's on-device model.
- **A mode sees only what it asks for.** `DictationContext.limited(to:)` removes the app, selection and
  clipboard before any prompt is built, unless the mode has them switched on.
- **The command line and agent hooks are off until asked for**, cannot switch themselves on, and are
  never carried by a settings import.
- **A hook never breaks its agent.** It always exits 0 and prints nothing when there is nobody to ask.
- **Models live in the helper.** The app never links the engine, so stopping the helper frees all of it.
- **`Model/` imports Foundation and CoreGraphics only.**

## Starting and stopping

`HotKeyAction.dictation` uses the shared recorder and conflict handling. Turning Dictation on binds the
Globe key to it, and Globe+D to Draw on Screen, when nothing else has them.

- **Hold to talk** (the default) takes a key combination or a single modifier. The microphone opens on the
  press, silently, and the recording is confirmed after 250 ms alone, so an ordinary chord never starts
  one. See [hotkeys](hotkeys.md) for the monitor.
- **A double tap** records hands-free, and one more tap finishes.
- A Bluetooth headset is never opened early, since that would drop its music on every tap.
- Return finishes, ⌘Return finishes and presses Return in the app, Escape cancels. Cancelling a recording
  over 30 seconds asks first. While drawing, Escape only puts the pen down. Arrow keys change the mode.
- People let go while still saying the last word, so the microphone stays open a little longer
  (`DictationReleaseTail`): 40 ms after a silence, 200 ms usually, and until the voice stops, at most
  600 ms, when it carries on.
- The recording window, a mouse button, the menu bar item, a launcher command and a deep link start it too.
- An hour is the longest recording; reaching it finishes the recording instead of losing it.
- AI Chat's composer mic always inserts into its own field (`toggle(into:)`), whatever the shortcut's
  mode, the focus or the destination setting. Closing the composer cancels only its own session.

**Paste Last Dictation** puts the latest one in again, without recording.

## Speech model

**Letting go only waits for the open sentence.** `DictationPauseListener` calls for a hearing at a pause of
0.4 seconds, once 3 seconds were said since the last one, or after 6 seconds without a pause. Every
sentence but the last is then settled and never heard again. If nothing was said since the last hearing, the
text is ready at once. `DictationSpeechLevel` tells speech from the room by how far it rises above the
quietest sound so far, so it needs no model and no fixed threshold.

**The open sentence is heard again with what follows it.** A model ends every piece as if the speaker had
finished, so cutting at each pause, as Hex does, leaves a full stop wherever somebody stopped to think. Only
a sentence still open after 30 seconds is cut, and `DictationSeams` then takes the full stop and the capital
back out where the words plainly carry on. Settled sentences are cut by the model's word timings, moved to the
quietest moment nearby.

A hearing that fails is tried again when the recording ends, and only then reported. Silence at the end isn't
sent to the model, which would make words of it. The classic window shows the text as it comes.

The helper starts for the first transcription and is reaped after the idle delay, one minute unless
changed. Switching models reaps it before the next loads. `DictationProcessor` puts one request at a time
through it; a request with the model is never cancelled midway, because that would unload it.

Downloads use an ephemeral session with no URL cache. Repository, revision, size and SHA-256 are pinned in
`DictationModel`, files are staged, and a model appears only when all of them match. A file lock keeps two
downloads out of one cache folder. Models live under this build's bundle ID in Caches.

## Modes

A `DictationProfile` is a preset plus its choices: voice model, language model, tone, polish, context,
instructions, examples, and the apps, kinds of app and sites it takes over in.

| Preset        | Result                                                              |
| ------------- | ------------------------------------------------------------------- |
| Message       | The same words, tidied; Heavy polish and Formal tone rephrase        |
| Voice to text | What was said, through the vocabulary and word rules only           |
| Mail          | An email body                                                       |
| Note          | Short paragraphs and points                                         |
| Super         | The words, spelled with the help of the app, selection and clipboard |
| Custom        | Whatever the person's instructions say                              |

The mode comes from the site, then the app, then the kind of app, then the one last picked. A mode chosen
by hand during a recording stays for that recording. In Super, a spoken order with text selected edits the
selection instead.

**What was taken back gets a turn of its own.** While tidying, the Mac's own model misses about half of
"Tuesday, no, Wednesday", mostly in requests. So `DictationCorrections` first asks it only that, and only for the
sentences around a "no", "sorry" or "I mean". The answer counts only when all it did was drop words that stand in
front of such a cue; anything else leaves the sentence for the rewrite. A lone "no", "sorry" or "actually" is often
an ordinary word, so after one the new words must also stand in for the old: "I can't come, sorry, I have a meeting"
keeps both halves, and "sugar, no milk" needs its pause after "no" to count. That costs about half a second for each
such sentence and nothing otherwise. A model set up in AI settings and Custom modes skip it.

`DictationPrompt` writes the instructions and gives examples as earlier turns of the conversation. Examples
inside the instructions made small models answer questions and obey orders. Long texts that keep their
wording are rewritten in parts of about 350 words so nothing gets summarised. Generation is greedy, so the
same words come out the same way. Fewer than four words skip the model.

## Vocabulary and word rules

Cohere's models take no word list, so `DictationVocabulary` corrects afterwards: a listed word replaces
close misspellings of itself, and a snippet replaces what was said with a longer text. `DictationCleanup`
removes "um" and stutters and turns "new line", "bullet point" or "quote … end quote" into formatting.

## Drawing

While recording, holding Left Shift and moving the pointer draws on the screen; the pen button in the
recording window does the same with the mouse button, for longer drawings. Draw on Screen starts a recording
with the pen already on, or turns it on in the current one, and so does Space while recording. Either way the
recording then goes on without the key held, until the next tap, Return, or Draw on Screen again.
`DictationPen` decides what counts: Shift has to be held for a quarter second and the pointer has to move, and
a key typed meanwhile means it was a capital. What was drawn before that is kept. With the pen on, the ink
panel takes the clicks, so drawing on a page never presses its buttons; otherwise clicks go through.

`DictationInk` makes the line: smoothed, thinner where the hand was fast, and one filled outline, so a
crossing isn't darker. The screenshot draws the same outline over a white edge, which keeps it readable on
red. All lines of a picture stay on screen until it is taken, so what is visible is what gets pasted.

The first line's end takes a screenshot, before the page can scroll. Lines within 1.2 seconds belong to one
picture. A drawing keeps its place among the words where the wording stays, and follows them otherwise. A
terminal gets a file path, since its agents open one. Screen Recording access is asked for on the first line,
not before.

## History

`DictationHistoryStore` keeps a folder per dictation in Application Support: `entry.json`, `audio.m4a` and
drawings. Text is kept until deleted and recordings for a month, both changeable, and **Don't keep** writes
nothing. An entry can be run through another mode from its audio, or from its words once the audio is gone.
Audio and video files are transcribed in two-minute parts, so a dictation in between only waits for one.

## Command line and MCP

The app's executable with `--role=cli` is `bettercast`; Settings installs a small script for it in a folder
on the PATH, or `~/.local/bin`. It talks to the running app over a Unix socket open to this user only, and
starts the app if it isn't running. `bettercast help` lists the commands. `bettercast mcp` serves the
history, vocabulary and transcription to an MCP client over standard input and output.

## Coding agents

Installing an agent adds hooks to its own settings file and leaves the rest of it as it was.

| Agent       | File                      | Pops up when it                             |
| ----------- | ------------------------- | ------------------------------------------- |
| Claude Code | `~/.claude/settings.json` | finishes, asks a question, wants permission |
| Codex       | `~/.codex/hooks.json`     | finishes, wants permission                  |
| Cursor      | `~/.cursor/hooks.json`    | finishes                                    |

The answer can be spoken, typed or clicked. A spoken approval counts only when it is plainly a yes or a no;
anything else is shown to confirm by hand. Nothing pops up while the agent's own window is in front, or for
an agent run by a script or the SDK, and going to its window hands the question back. Codex asks to review
new hooks with `/hooks` first.

## Sound

Other audio is lowered, muted, paused or left alone while recording, and put back afterwards. The volume and
device are written to a file before each step, so the next launch restores them after a crash, but only if
nobody has changed the volume since. With sounds on, lowering waits for the start cue, and
the stop cue waits until the microphone is closed. The macOS cues come
from `AssistantServices.framework`; that path is undocumented, so a missing one is skipped silently. A
Bluetooth microphone delays the start cue by half a second, because the headset is still switching.

The waveform shows 21 logarithmic bands from 32 to 5000 Hz, at most 20 times a second, from one reused
512-point transform.

## Validation

The suites are under `Tests/TinycastTests/Features/Dictation` and need no model, microphone or permission:
`DictationRecording` is a coordinator with fake ones, and `DictationWorkerTests` runs the real pipe against
a Node stub.

By hand, with a real microphone:

- Hold, double tap, ⌘Return, Escape, a chord such as Globe+E, and the mouse button.
- Both models: download, remove, switch, a short and a ten-minute recording, idle release and reload.
- Each mode, with a correction ("Tuesday, no wait, Wednesday"), a question and an order in the dictation.
- Pasting into a native app, a browser, a terminal and a password field, and with Accessibility refused.
- Drawing on each display, and with Screen Recording refused. With the pen button: the pencil pointer, a
  click that must not reach the page, Escape, and drawing again after it.
- Letting go in the middle of the last word, and after a pause.
- An agent's three questions, answered by voice and by hand.
- Volume and music after finishing, cancelling and quitting, on speakers and a Bluetooth headset.
- Debug and Release helper names and signatures.

A changed prompt needs the real language model: transcribe the same clips with
`bettercast transcribe <file> --mode <mode> --json` before and after.
