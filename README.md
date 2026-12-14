# Silent Dictation

Silent Dictation is a macOS menu bar app that inserts text as you silently mouth words or whisper. Hold a keyboard shortcut to capture a phrase, then release it to insert the transcript into the active text field. Recognition runs on your Mac and works offline after setup.

## Install

On an Apple Silicon Mac with macOS 15 or later, download and open the DMG. Drag **Silent Dictation** into Applications. [GitHub Releases](https://github.com/mahdi-malv/silent-dictation/releases)

## Use the app

1. Open **Silent Dictation** in the menu bar and choose a mode under **Settings**.
2. Choose **Allow Text Insertion** and enable Silent Dictation in **System Settings → Privacy & Security → Accessibility**. Choose **Allow Camera Access** for **Lips**, **Allow Whisper Access** for **Whisper**, or both for **Whisper + lips**.
3. Focus a text field and hold **Control–Shift–Space**. Wait for the ready cue, then silently mouth one phrase in **Lips** mode or whisper in **Whisper** mode. In **Whisper + lips** mode, face the camera as you whisper.
4. Release the shortcut to insert the transcript. If you changed focus, choose **Copy Last Transcript** from the menu.

Use **Settings → Change Shortcut…** to set a different shortcut. If the menu reports a missing recognizer, [set up the local models](#set-up-local-models).

## Set up local models

The app loads its recognition models from disk. For the release app, download the **Source code (zip)** archive from the same release and extract its contents into `~/Library/Application Support/Silent Dictation`. For a local build, use your existing checkout.

Install `uv` and the Swift toolchain, then run `bash setup-benchmark.sh` from that folder. Finish setup for your mode.

- **Lips**. Install FFmpeg, run `python3 benchmark.py record calibration`, then run `python3 benchmark.py calibrate`. Allow Terminal to use the camera if prompted.
- **Whisper**. Run `bash setup-whisper.sh`.
- **Whisper + lips**. Complete both steps above.

If the app is open, choose **Restart Recognizer**. Dictation capture stays in memory on your Mac. Calibration saves its camera clips locally under `.benchmark/`.

## Development

From the project directory, fetch the build dependencies and use the Makefile to build and copy the app to `/Applications`.

```sh
bash setup-benchmark.sh --source-only
make install
```

Use `make build` to build the app in `.build/`. Set `APPLICATIONS_DIR` to copy it elsewhere with `make install`. Local builds use the project directory’s path, so rebuild if you move it. To publish a DMG through GitHub Actions, push a version tag such as `0.2.0` or `v0.2.0`.

## Benchmark lip reading

With FFmpeg and the local recognition runtime installed, run `python3 benchmark.py record baseline` and `python3 benchmark.py run baseline` to measure accuracy and processing time on your Mac. Results are in `.benchmark/baseline/report.json`. After calibration, use `retest` in place of `baseline` to record and score a different set of phrases. The pretrained lip-reading weights are for private, noncommercial evaluation.
