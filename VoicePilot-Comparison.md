# VoicePilot comparison and test guide

December 19, 2026 · Staged Swift changes

## Settings and voice access

Open Settings from the menu bar or the floating bar’s More menu. Use sidebar search for “display”, “voiceprint”, “Ollama”, “teach” or “memory”. Matrix View is also a section of the same window.

In Voice Profiles, enter your name, record each prompt for five seconds and save. The first saved voice activates filtering. Later profiles are inactive until selected. “Only this voice” deselects everyone else. Several people can be selected. No selected profiles means voice commands are blocked while filtering is enabled. Turning the filter off allows all speakers. All allowed speakers share this Mac’s permissions, saved preferences and routines.

Use Test voice with your own voice and a second person, repeating short and long phrases. Raise strictness if other speakers are accepted. Lower it cautiously if your own commands are missed. Test voice records a sample without dispatching a command. A local acoustic comparison uses pitch and spectral shape. It can confuse similar speakers, combined speech or recordings and is unsuitable as identity authentication. The score is a similarity measure, not a probability. No human-speaker accuracy estimate is available yet.

With filtering enabled, VoicePilot uses on-device speech recognition and checks a complete utterance before acting. Early partial actions and the separate Live Stream transport are disabled in that mode. Double Escape remains available. The profile file is local to the macOS account and contains features, not raw recordings. Removing a profile never enables a different speaker automatically. If you remove the last selected profile, select or enroll one and start listening again.

## What to try after signing and deployment

1. Say “Remember that I prefer Safari for race results.” Open Settings → Memory & Instructions and choose Review saved preferences. Quit and relaunch VoicePilot, then confirm the preference remains. A local planning request about race results should receive the note. An unrelated Photoshop request should not. Fixed shortcuts do not consult planner preferences.
2. Say “Remember routine race setup as open Safari then new tab then open Notes then new note.” No apps should open on save. The saved phrase is “Run routine race setup”. Check the four steps in the existing routine library.
3. Run the phrase with Guide Me off. Expect Safari, a new tab, Notes, and a blank note. Repeat after relaunch. Each run intentionally creates a new tab and note. There is no unattended schedule. The routine checks whether the app accepted each menu command, without verifying the final document contents.
4. Try teaching the same name again or adding “then send”. Neither definition should replace the original. Focus another app during a menu wait to check that execution pauses or stops. Double Escape remains the emergency stop.
5. In Photoshop, request a visible Create control. Move the window while the planner is deciding. A stale coordinate must be rejected. Repeat without moving the window and compare the target ID and actual click.

## Comparison

| Capability | Skydive public behavior | VoicePilot implementation and limits |
|---|---|---|
| Live control | Speech and screen video can overlap action. Users can steer during execution. | Reversible scrolling can start on partial speech. Other commands generally wait for a complete utterance. Planner actions use bounded bursts and re-observation. |
| Persistent context | Custom instructions and memory reset are documented. The cited pages do not establish how retrieval works. | Explicit preferences persist on disk. Up to six matching notes reach a local loopback planner, ordered by word overlap and recency. No background screen history is added by this change. |
| Repeatable work | Cross-app interaction is documented. I could not verify an equivalent saved voice routine format. | Named, user-defined routines store bundle IDs and standard menu commands. They replay without a model call. Free-form work still uses the planner. |
| Intervention | Mouse and keyboard activity can pause work. | The app checks focus, takeover and stop state. Menu discovery retries are bounded. A press that may have succeeded is never automatically repeated by the routine runner. |

[Skydive overview](https://learn.chatgpt.com/docs/features/skydive) · [OpenAI usage guide](https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows)

No private Skydive implementation or side-by-side timing data was available. These are behavioral comparisons. For a useful speed comparison, record the same commands in the same front window, with the same starting state, separating cold and warm runs. Measure end-of-speech to first correct action and verified completion separately. Record wrong targets, interventions and duplicate actions.

## Open-source implementation references

The changes use independent Swift implementations. No upstream files, model weights, hosted services or new runtime dependencies are included.

| Source inspected | Adaptation |
|---|---|
| [macOS-use tree builder](https://github.com/browser-use/macOS-use/blob/main/mlx_use/mac/tree.py#L128-L235) · [MIT](https://github.com/browser-use/macOS-use/blob/main/LICENSE) | Track visited AX handles per scan, reuse one scan for close and ordinary candidates, and discard the set after capture. |
| [mac-computer-use sheet checks](https://github.com/TheGuyWithoutH/mac-computer-use/blob/main/helper/ComputerUseNativeHelper.swift#L3587-L3627) · [MIT](https://github.com/TheGuyWithoutH/mac-computer-use/blob/main/LICENSE) | Bind planner clicks to the captured process, window and frame. Check live AX hit ancestry and control identity before native presses. Custom canvases still use window-order checks where AX is missing. |
| [Playwright action checks](https://github.com/microsoft/playwright/blob/main/packages/injected/src/injectedScript.ts#L705-L750) · [Apache 2.0](https://github.com/microsoft/playwright/blob/main/LICENSE) | Compare captured and live bounds, reject changed controls, and retry menu discovery only until ready. This uses macOS AX observations, without browser animation frames. |
| [Mem0 keyword retrieval](https://github.com/mem0ai/mem0/blob/main/mem0/memory/main.py#L1661-L1674) · [Apache 2.0](https://github.com/mem0ai/mem0/blob/main/LICENSE) | Rank local notes by matching words and break ties by insertion order. This simpler approach does not perform vector retrieval or BM25. |

## Privacy and scope

Preferences are local JSON, not a credential vault. Avoid saving secrets. The preference handler rejects common credential patterns and long numeric codes. Reset memory clears preference notes only. Routines have separate deletion controls. Prior task transcripts, model-generated working memory and screenshots are never used to create routines automatically. Selecting a cloud planner excludes these stored preferences from the planner extras. Existing transcript, history and logging settings are separate.
