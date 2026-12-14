# Camera-only dictation benchmark

Measure how well this Mac can transcribe short, silently mouthed English phrases before building the dictation app. Camera clips, transcripts, and model inference stay on the Mac.

## Run the baseline

From Terminal in this folder on Apple Silicon, with Homebrew FFmpeg and uv installed and the Swift toolchain selected, run:

```sh
python3 benchmark.py record baseline
bash setup-benchmark.sh
python3 benchmark.py run baseline
```

Allow camera access if macOS asks. Face the camera in good light. Wait for the ready cue, mouth each phrase silently, and press Return when finished. You can quit and resume recording. Keep each clip under 15 seconds. Use `--device` with a camera index if the default camera is wrong.

Setup downloads the pinned SilentFlow checkout, the Python runtime and dependencies, and about 1.2 GB of Auto-AVSR and language model files. The recognizer works offline after setup. It runs with SilentFlow’s optional generative correction disabled. [SilentFlow](https://github.com/ahosseini06/silent-flow/tree/44b4f9fdfd7cb5939150a4db3bdcfd840e6f0c42)

The result passes if at least 8 of 10 phrases need at most one word edit each and median warm processing time is under three seconds. The timing includes reading the saved clip, tracking and cropping the mouth, resampling, and decoding. See `.benchmark/baseline/report.json` for the individual transcripts and times.

## If accuracy misses the target

```sh
python3 benchmark.py record calibration
python3 benchmark.py calibrate
python3 benchmark.py record retest
python3 benchmark.py run retest
```

Calibration uses 9 phrases for training and 3 for validation. Retest uses 10 different phrases. If calibration is rejected by SilentFlow, retest uses the original model. If the baseline misses only on speed, calibration is not expected to help.

All local artifacts are under `.benchmark/`, including the camera clips, logs, calibration data, and reports. The setup is for private, noncommercial evaluation of the pretrained weights.

## Compare the top five guesses

After a personal calibration is saved, run `python3 benchmark.py compare` to score both models on the same retest clips. For the original set of clips, run `python3 benchmark.py compare baseline`.

The `comparison.json` report in each clip folder includes every candidate and its word edit count. Best-of-five uses the known reference to choose the closest candidate. It measures the potential benefit of better ranking and does not change the app build target.

## Retest with clearer mouthing

```sh
python3 benchmark.py record clear &&
python3 benchmark.py run clear
```

The `clear` round repeats the retest phrases with the same model and saves its files separately in `.benchmark/clear/`. Use the same camera, position, and lighting if possible. Open your mouth a little more and form each word clearly while keeping your voice off and your pace comfortable.

## Run the macOS prototype

The clearer-mouthing round reached **9 of 10 phrases within one word edit** with a **1.12-second median**. It repeated the earlier retest phrases.

```sh
bash build-app.sh
open .build/SilentDictation.app
```

In the menu bar, open **Silent Dictation**. The menu shows which permissions macOS has already granted. Choose **Allow Camera Access** or **Allow Text Insertion** if you still need access. macOS may require enabling the app in **System Settings → Privacy & Security → Accessibility**. If access stops working after rebuilding, grant it again for the new build.

Open **Settings** in the menu to choose **Lips**, **Whisper**, or **Whisper + lips**. Use **Change Shortcut…** to record a new hold shortcut. The default is **Control–Shift–Space**. The app saves the mode and shortcut across launches.

### Lips mode

1. Focus a text field in TextEdit or a browser.
2. Hold the configured shortcut. Wait for the camera cue, then silently mouth one phrase.
3. Release to insert the transcript. If you change focus, use **Copy Last Transcript** from the menu.

The app loads the calibrated model from this checkout, uses the camera during the hold, and processes mouth crops in memory. Silent mode can run offline after setup.

Run `make install` to build the app and install it in `/Applications`. Set `APPLICATIONS_DIR` to use a different folder. The app uses the model files in this checkout after installation. If you move the checkout, rebuild and reinstall the app.

### Whisper mode

Choose **Allow Whisper Access** if the menu does not show **Microphone Access Allowed**. Focus a text field and hold the configured shortcut. Wait for the microphone cue, whisper, and release to insert the transcript.

Whisper mode uses the default microphone and runs Whisper large-v3 turbo locally. It works independently of the lip-reading model. The microphone stops on release, and audio stays in memory on the Mac. [Faster Whisper](https://github.com/SYSTRAN/faster-whisper)

If the menu says Whisper is missing, run `bash setup-whisper.sh` and choose **Restart Recognizer**. Setup reuses the model from the local cache when available. Model-loading and inference errors are written to `.benchmark/whisper.log`.

### Whisper + lips mode

With camera and microphone access allowed, hold the configured shortcut. Wait for the ready cue, face the camera, and whisper one phrase. Release to insert the transcript.

Both recognizers process the same phrase locally. The app uses the lip reading to replace one low-confidence Whisper word when the rest of the phrase agrees. If only one recognizer returns text, the app uses that result. The camera and microphone stop on release.

## macOS releases

Push a tag such as `0.2.0` or `v0.2.0` to publish a DMG on GitHub Releases. The DMG filename uses the full tag, and the app version uses its numeric part.

The DMG supports Apple Silicon with macOS 15 or later. Drag the app into Applications. For recognition, put a checkout of the tagged source in `~/Library/Application Support/Silent Dictation` and run the setup for your mode there. Lips mode also needs a personal calibration. The app uses an ad-hoc signature.
