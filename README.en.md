# AiMouse M108L Voice

[中文（默认）](README.md) | **English**

A local macOS voice-input tool for the **AiMouse M108L voice mouse**, replacing the **speech recognition and text-entry functions of MicLink Pro**.

I built this because the original software's Chinese recognition did not meet my needs, while the mouse microphone and voice button were still useful. This project keeps the hardware, runs Qwen3-ASR locally, and automatically pastes the transcript into the current input field.

This is an unofficial alternative, not a modification of the vendor's model or mouse firmware. It is not affiliated with the manufacturer, and other mouse models are not guaranteed to work.

## Using it

**Focus an input field → hold the mouse voice button and speak → release → wait for the text.**

- Receives mouse audio over HID and decodes/transcribes it locally.
- Uses **Qwen3-ASR 0.6B 8-bit / MLX**. The recognition language is currently fixed to Chinese; an English README does not imply English recognition support.
- Automatically pastes into the active input field. **Never presses Return or sends a message automatically.**
- Does not use the vendor software for recognition or create a virtual microphone.
- Provides `⌘ ⇧ Space` as a fallback for recording from the system microphone.

## Supported setup

| Component | Current scope |
| --- | --- |
| Mouse | AiMouse M108L; matched HID device ID: `248A:71AC`, validated over BLE |
| Computer | Apple Silicon Mac; tested on macOS 15.3.1 |
| Toolchain | Python 3.12, Xcode Command Line Tools, local MLX environment |
| Model | Pinned ModelScope snapshot with per-file SHA-256 verification |
| Validation | Version 0.3.2 was tested with real mouse audio, local recognition, and automatic insertion into a chat input; dedicated native and WebKit inputs were also tested |

**macOS only. There is no Windows version; Windows support is deferred.** Other mice, Intel Macs, and Linux have not been validated. These results do not guarantee automatic insertion in every application.

## Hardware and other models

Validation covers the tested M108L unit over **BLE**, not every transport or hardware revision. M108 and M191 are related products worth investigating, not confirmed to use the same audio protocol or supported by this app. See the [hardware and compatibility investigation (Chinese)](docs/hardware-compatibility.md) for evidence and open questions about the chip, PCB, and firmware.

## Install from source

Build on your own Mac. Model weights, the Python environment, and compiled apps are not distributed in this repository.

1. Install Python 3.12 and Xcode Command Line Tools. If the latter are missing, run `xcode-select --install`.
2. Choose a location where you intend to keep the repository, then run:

```bash
git clone https://github.com/reknottycat/aimouse-m108l-voice.git
cd aimouse-m108l-voice
bash ./安装.command
```

The installer installs `mlx-audio==0.6.4`, downloads the model from ModelScope, and builds the app. Python packages are fetched from the Aliyun PyPI mirror. Initial installation requires internet access and several GB of free space.

3. Quit any previous app instance, then install to a stable location:

```bash
mkdir -p "$HOME/Applications"
ditto "轻声输入.app" "$HOME/Applications/轻声输入.app"
open "$HOME/Applications/轻声输入.app"
```

The menu-bar application is still named **轻声输入**. **It depends on `.venv/` and `models/` in this checkout. Do not delete or move the checkout after installation.**

## Permissions and first use

1. Quit MicLink Pro to avoid duplicate recognition or input.
2. In **System Settings → Privacy & Security**, enable **Accessibility** and **Input Monitoring** for the installed app in your user Applications folder, not the development copy in the checkout.
3. Reopen the app, click its 🎙 menu-bar icon, and select **启用鼠标语音输入…** (enable mouse voice input).
4. Focus the destination field, hold the mouse voice button, speak, release, and wait. Do not switch applications, windows, or fields while recognition is in progress.
5. Normally, no manual `⌘V` is needed. Stop mouse input from the menu or quit the app.

Mouse listening must be explicitly enabled after each restart. The system-microphone fallback also requires Microphone permission. The app's current interface is in Chinese.

### Permissions look enabled, but text is only copied?

The app is ad-hoc signed. Rebuilding can invalidate old permissions even when the switches still appear enabled. Finish the build first, remove the old entries from Accessibility and Input Monitoring, add **the same installed app** again, then restart it. Avoid alternating rebuilds and permission changes.

The **查看自动填字诊断** menu item opens metadata-only diagnostics. `keys_posted` means keyboard events were sent, not that the destination actually received the text; verify the field itself.

## Automatic insertion limits

The Command-V event construction is reused from VoiceInk, without including the full VoiceInk application. The app checks the foreground application, permissions, clipboard changes, physical modifiers, and system secure-input state. Known password fields, non-editable controls, and detected field changes block insertion.

**Some applications do not expose accessible input-field metadata. Standard paste is still allowed for compatibility, but the app cannot distinguish a field or window change within the same application in that case. Text may land wherever focus currently is.** Keep focus in the original field and check the result. The app does not bring windows back to the front or retry a paste that may already have happened.

## Local data and limitations

- Recognition loads the model from disk. Installation and downloads require internet access. This project's code does not intentionally upload recordings; dependency network behavior has not been fully audited.
- Transcripts replace the clipboard contents and may remain there when automatic insertion is cancelled.
- Temporary audio and result files are restricted to the current user and deleted after processing. Crashes or forced termination may leave them behind.
- Bounded insertion diagnostics contain timestamps, process IDs, and reason codes, not audio, clipboard text, field contents, or window titles. Transcription errors go to `运行日志.txt`; inspect it before sharing.
- Each utterance is limited to roughly one minute. New speech is discarded with a status message while the previous utterance is processing. The model is loaded for each transcription, so there may be a delay. Streaming captions, a resident model, and an audio queue are not implemented.
- This replaces the speech-input pipeline; it does not claim to fix firmware, radio interference, or other causes of pointer lag.

## Development and tests

```bash
./test.sh   # Python decoder tests and Swift release/debug regression suites
./build.sh  # Build the app in this checkout; does not replace the installed copy
```

Regression tests do not open the real mouse or type into other applications. They cover audio segmentation, buffering, focus state, asynchronous lifecycles, key timing, and paste conditions. Hardware-to-chat acceptance still needs testing on the destination machine.

`Sources/` contains the menu-bar app, mouse listener, and insertion controller; `mouse_audio.py` decodes HID audio; `transcribe.py` runs local inference; `download_model.py` and `model-manifest.json` download and verify the pinned snapshot. Launching with `--health-check` writes the current app's permission and environment status to `.build/app-health.json`, without starting a recording.

## License and acknowledgments

Source code is distributed under [GPL-3.0](LICENSE). Original notices for reused VoiceInk code are preserved; see [ThirdParty/VoiceInk/UPSTREAM.md](ThirdParty/VoiceInk/UPSTREAM.md) for the pinned commit and adaptations. Model weights and third-party dependencies retain their own licenses and are not included here.

Thanks to Qwen, MLX / MLX Audio, mlx-community, ModelScope, and VoiceInk. AiMouse and MicLink Pro are named only to identify the compatible hardware and the software functionality being replaced.
