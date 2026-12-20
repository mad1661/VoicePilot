# VoicePilot

**VoicePilot** is a hands-free, local-first voice control app for macOS. You talk to your Mac the way you would talk to a person, and it opens apps, clicks controls, scrolls, types, and works through multi-step requests. It combines:

- **Zero-ducking echo cancellation**, so YouTube and other speaker audio keep playing at full volume while you talk.
- **Neural Voice ID**, a 3-layer speaker filter that blocks speaker bleed and other people in the room.
- **Instant OCR phonetic clicking**, which clicks text inside pictures and thumbnails (for example YouTube) even when speech recognition spells the words differently.
- **Hybrid command routing**: an instant fast path for common commands, plus a vision + Accessibility planner that can run on a local model (Ollama) or a cloud model.

> **Status:** Early development. APIs and defaults may change. Granting Accessibility and Screen Recording gives the app real control of your Mac, so review the safety notes below.

---

## How it works

```mermaid
flowchart TD
    MIC["Microphone (AVAudioEngine tap)"] --> AEC["Zero-ducking software AEC<br/>EchoCanceller + SystemAudioReference"]
    SYS["System audio (ScreenCaptureKit)"] --> AEC
    AEC --> STT["On-device speech recognition"]
    AEC --> GATE["Layer 1: System-audio bleed gate"]
    GATE -->|bleed| DROP["Ignored"]
    GATE -->|voice / barge-in| VID["Layers 2+3: Neural Voice ID<br/>WeSpeaker CAM++ on CoreML + multi-clip matching"]
    VID -->|not allowed| DROP
    VID -->|allowed| ROUTE{"Command routing"}
    STT --> ROUTE
    ROUTE -->|known command| FAST["Fast path (no model)"]
    ROUTE -->|click / play / open &lt;target&gt;| OCR["Window OCR + phonetic match (no model)"]
    ROUTE -->|everything else| PLAN["Vision + AX planner<br/>local Ollama or cloud"]
    FAST --> SAFE["SafetyPolicy + SecureFieldPolicy"]
    OCR --> SAFE
    PLAN --> SAFE
    SAFE --> ACT["Actions: clicks, keys, menus, apps"]
```

### 1. Audio and zero-ducking echo cancellation

- The microphone is captured with a plain AVAudioEngine input tap.
- The Mac's own speaker output is captured separately with **ScreenCaptureKit** audio capture (SystemAudioReference) and used as the far-end reference.
- A custom two-stage **software echo canceller** (EchoCanceller) removes speaker audio from the microphone signal, including a hard gate for pure speaker bleed.
- **Why not Apple's voice processing?** AVAudioEngine's setVoiceProcessingEnabled(true) puts macOS into call mode, which **ducks (lowers) all other audio** and can change the input format. VoicePilot never enables it, so videos and music keep their normal volume while you give commands.

### 2. Three-layer voice isolation and Neural Voice ID

When **Only allow selected voices** is on, every utterance passes three checks before it can act:

1. **System-audio bleed gate** (SystemAudioBleedGate). Compares the utterance's raw mic audio, the AEC-cleaned mic audio, and the recent system-audio reference. It computes the normalized cross-correlation of 10 ms RMS envelopes across acoustic lags from about -40 ms to +150 ms, plus the ratio of cleaned (residual) energy to raw mic energy. If system audio is playing and the utterance is clearly speaker bleed, it is rejected and logged as gated as system-audio bleed (corr=..., ratio=...). When you speak over a video (barge-in), the residual stays strong and correlation drops, so your voice goes on to speaker verification.
2. **Local neural speaker embeddings** (NeuralSpeakerEngine, KaldiFbank). A pretrained **WeSpeaker CAM++** model (English, VoxCeleb) converted to **CoreML**, about 28 MB, FLOAT32, producing 512-dimensional embeddings. Audio is resampled to 16 kHz, silence is trimmed, and 80-bin Kaldi log-Mel filterbank features are computed with WeSpeaker's preprocessing (25 ms / 10 ms frames, Povey window, global mean normalization). Inference takes about 4 ms in CoreML and about 9-18 ms end to end on Apple Silicon. Everything runs offline.
3. **Four-clip enrollment and closest-prototype matching** (MultiClipMatcher). Enrollment records four short clips at your normal sitting distance: "Scroll down", "Click that", "Pause", and "Open Safari and check YouTube". Each clip's embedding is stored. A live utterance is compared with every enrolled clip by cosine similarity and scored as 0.75 * best + 0.25 * mean of the top two, so short commands can match the short-command clips. The Strictness slider sets the threshold.

Older voiceprints made with the previous acoustic (pitch + spectral) method are detected as **Legacy** in Settings and keep working with the legacy scorer until you click **Re-enroll**. If the neural model file is missing, VoicePilot falls back to the legacy acoustic scorer. Verification results are logged with the backend (neural or mfcc), score, best clip, threshold, and latency.

### 3. Hybrid command routing

- **Fast path** (FastPathRouter, SpokenShortcut). Common commands such as opening and switching apps, scrolling, tabs, playback, and keyboard shortcuts are matched directly and run without any model call. After a scroll, saying "more", "keep scrolling", or "further" repeats one scroll in the same direction.
- **Zero-model window OCR and phonetic clicking** (PhoneticMatcher, OCRThumbnailCluster). For "click / play / open <target>" (and short bare phrases), VoicePilot reads the front window with Apple Vision OCR in accurate mode. Lines of text stacked inside one thumbnail or card are grouped into a single target, while each line stays clickable. The spoken target is matched against Accessibility labels and OCR text using exact, fuzzy (edit distance), and phonetic comparison, plus spacing-insensitive acronym matching ("N H R A" matches "NHRA"). Sound-alike spellings such as Cletus/Cleetus or Filly/Philly match. A hit clicks the center of the matched text in milliseconds, with no model call.
- **Vision + Accessibility planner.** Anything else goes to a planner that sees the front window as a combined Accessibility + OCR target list and, when needed, a screenshot. Local models through **Ollama** (for example gemma4:26b) use a fast text-only turn when the target list already names the controls, and retry with a screenshot when that misses. Cloud providers are also supported. Multi-step requests can continue in an autonomous loop that checks the screen after each step. Simple one-step requests (scroll, page up/down, back/forward, "more") never start that loop, and any new command cancels a running loop and discards its pending response.

### 4. Safety and privacy

- **SafetyPolicy** requires confirmation for sends, deletes, payments, and destructive shortcuts.
- **SecureFieldPolicy** blocks typing and pasting into password fields and password managers.
- Speech recognition runs on device. Voice profiles store embeddings only, never raw recordings, in ~/Library/Application Support/VoicePilot/.
- API keys are stored in the macOS Keychain, not in files.
- Logs and saved traces are scrubbed of secrets.
- **Double Escape** is the emergency stop.

---

## Project structure

```
Sources/VoicePilotCore/        Platform-independent logic: fast-path router, safety and secure-field
                               policies, echo canceller, bleed gate, Kaldi fbank, phonetic matcher,
                               OCR clustering, planner parsing, screen fusion
Sources/VoicePilotMac/         macOS app: menu bar UI, audio and speech, Accessibility reader,
                               action executor, ScreenCaptureKit capture, Vision OCR,
                               neural speaker engine, coordinator
Sources/VoicePilotMac/Models/  WeSpeakerCAMPP.mlmodelc (built locally, not committed)
Sources/VoicePilotApp/         App entry point, Info.plist, icon
Sources/VoicePilotCLI/         Command-line router for testing without the GUI
Sources/VoicePilotMCP/         MCP bridge for local automation (opt-in)
scripts/                       build-app.sh, export-speaker-model.py, fetch-speaker-model.sh
training/                      Optional dataset prep and LoRA training experiments
Tests/                         Unit tests (VoicePilotCoreTests, VoicePilotMacTests)
community/                     Optional, opt-in community command counters (Firebase rules)
```

---

## Requirements

- Mac with **Apple Silicon**, **macOS 15** or later
- **Xcode Command Line Tools** (xcode-select --install), **Swift 6.0+**
- Optional: **Ollama** with a local model such as gemma4:26b for offline planning
- Optional, to build the neural speaker model: Python 3.11 with torch, coremltools, onnx2torch, onnxruntime
- macOS permissions: **Microphone**, **Speech Recognition**, **Accessibility**, **Screen Recording** (Screen Recording is also used for the system-audio reference)

## Quick start

```bash
git clone https://github.com/mad1661/VoicePilot.git
cd VoicePilot

# Build the Neural Voice ID model (optional but recommended)
python3 -m venv .venv && source .venv/bin/activate
pip install "torch==2.7.0" "torchvision==0.22.0" "numpy<2.3" onnx onnxruntime onnx2torch coremltools
python3 scripts/export-speaker-model.py

# Build, sign, and open the app
./scripts/build-app.sh
open dist/VoicePilot.app
```

scripts/build-app.sh signs with VOICEPILOT_SIGN_IDENTITY if set; otherwise it uses the first "Apple Development" identity in your keychain, or ad-hoc signing if none exists. Keeping the same signing identity between builds helps macOS remember the Accessibility permission.

From the menu bar icon:

1. Open **Permissions…** (or the Setup Wizard) and grant Microphone, Speech Recognition, Accessibility, and Screen Recording.
2. Choose a planner model under model settings (a local Ollama model or a cloud provider with an API key).
3. To restrict commands to your voice, open the voice settings, record the four Neural Voice ID clips, and turn on **Only allow selected voices**.
4. Start listening and try "scroll down", "switch to Safari", "click <something on screen>", or "more".

### Router CLI

```bash
swift build --product voicepilot-cli
swift run voicepilot-cli route "scroll down"
```

## Tests

```bash
swift test
PYTHONPATH=. python3 -m unittest discover -s training/tests -p 'test_*.py'
```

To include sample-window scenarios against a local Ollama model:

```bash
VOICEPILOT_TEST_OLLAMA_MODEL=gemma4:26b swift test
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Issues and pull requests are welcome.

## License

[MIT](LICENSE). Copyright (c) 2026 Mark Dawson and VoicePilot contributors.
