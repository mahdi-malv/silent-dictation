# Silent Dictation

Silent Dictation is a macOS menu bar app that inserts text as you silently mouth words or whisper. Hold a keyboard shortcut to capture a phrase, then release it to insert the transcript into the active text field. Recognition runs on your Mac and works offline after setup.

## Install

Silent Dictation requires an Apple Silicon Mac with macOS 15 or later.

1. Download the DMG from [GitHub Releases](https://github.com/mahdi-malv/silent-dictation/releases) and drag **Silent Dictation** into Applications.
2. Clone this repository into `~/Library/Application Support/Silent Dictation` and check out the tag that matches the DMG. For example, for `SilentDictation-0.0.1.dmg`:

   ```sh
   git clone --branch 0.0.1 https://github.com/mahdi-malv/silent-dictation.git \
     "$HOME/Library/Application Support/Silent Dictation"
   cd "$HOME/Library/Application Support/Silent Dictation"
   ```

3. Install `uv` and the Swift toolchain. From the checkout, download the local recognition runtime and models:

   ```sh
   bash setup-benchmark.sh
   ```

4. Set up the modes you want to use:

   - **Lips** requires a personal calibration. Install FFmpeg, then record the prompts and calibrate. Allow Terminal to use your camera if macOS asks.

     ```sh
     python3 benchmark.py record calibration
     python3 benchmark.py calibrate
     ```

   - **Whisper** requires the local Whisper model. Run `bash setup-whisper.sh`.
   - **Whisper + lips** requires both setups.

The release app loads its recognizers from the checkout in Application Support. The DMG app uses an ad-hoc signature.

## Use the app

1. Open **Silent Dictation** in the menu bar and choose a mode under **Settings**.
2. Choose **Allow Text Insertion** and enable Silent Dictation in **System Settings → Privacy & Security → Accessibility**. Choose **Allow Camera Access** for **Lips**, **Allow Whisper Access** for **Whisper**, or both for **Whisper + lips**.
3. Focus a text field and hold **Control–Shift–Space**. Wait for the ready cue, then silently mouth one phrase in **Lips** mode or whisper in **Whisper** mode. In **Whisper + lips** mode, face the camera as you whisper.
4. Release the shortcut to insert the transcript. If you changed focus, choose **Copy Last Transcript** from the menu.

Use **Settings → Change Shortcut…** to set a different shortcut. If you finish installing models while the app is open, choose **Restart Recognizer**. The app captures only during the hold and processes camera crops and microphone audio in memory. The separate calibration step saves camera clips locally under `.benchmark/`.

## Build from source

From your checkout, run:

```sh
bash setup-benchmark.sh --source-only
make build
open .build/SilentDictation.app
```

Run the model setup above in the same checkout to use dictation. Use `make install` to build and copy the app to `/Applications`. Set `APPLICATIONS_DIR` to install elsewhere. Local builds use the checkout’s path, so rebuild if you move it. To publish a DMG through GitHub Actions, push a version tag such as `0.2.0` or `v0.2.0`.

## Benchmark lip reading

With FFmpeg and the local recognition runtime installed, run `python3 benchmark.py record baseline` and `python3 benchmark.py run baseline` to measure accuracy and processing time on your Mac. Results are in `.benchmark/baseline/report.json`. After calibration, use `retest` in place of `baseline` to record and score a different set of phrases. The pretrained lip-reading weights are for private, noncommercial evaluation.
