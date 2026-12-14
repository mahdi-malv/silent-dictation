#!/usr/bin/env python3
"""Record and evaluate camera-only English dictation on this Mac."""

import argparse
import csv
import json
import os
import queue
import re
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from bisect import bisect_left
from contextlib import contextmanager
from pathlib import Path


ROOT = Path(__file__).resolve().parent
STATE = ROOT / ".benchmark"
SOURCE = STATE / "silent-flow"
FRAME_BYTES = 96 * 96
PROMPTS = {
    "baseline": [
        "Can you check this before lunch?",
        "I moved the meeting to Friday.",
        "Send me the link when you can.",
        "Let me know what you think.",
        "The first version is ready to test.",
        "We should discuss that tomorrow morning.",
        "Please add this to the agenda.",
        "I found a bug in the app.",
        "Thanks for taking a look.",
        "I will finish the notes tonight.",
    ],
    "calibration": [
        "The screen goes dark after a minute.",
        "Will you be free this afternoon?",
        "Could we try a different approach?",
        "The blue folder is on my desk.",
        "I can pick that up tomorrow.",
        "Save a copy of the old file.",
        "It took longer than I expected.",
        "The new design should be easier to use.",
        "I left my glasses by the window.",
        "Please read the last line again.",
        "There is a package at the door.",
        "My laptop needs a new charger.",
    ],
    "retest": [
        "I can join the call at three.",
        "Please put these files in the folder.",
        "Can I get back to you later?",
        "We have enough time to fix this.",
        "There are two changes in the latest draft.",
        "The build finished a few minutes ago.",
        "I will send the update after dinner.",
        "Can you share your screen for a moment?",
        "This works better with the lights on.",
        "Thanks for getting back so quickly.",
    ],
}


def words(text):
    return re.findall(r"[a-z0-9]+(?:'[a-z0-9]+)*", text.lower().replace("’", "'"))


def word_edits(reference, hypothesis):
    expected, actual = words(reference), words(hypothesis)
    previous = list(range(len(actual) + 1))
    for row, left in enumerate(expected, 1):
        current = [row]
        for column, right in enumerate(actual, 1):
            current.append(min(
                previous[column] + 1,
                current[column - 1] + 1,
                previous[column - 1] + (left != right),
            ))
        previous = current
    return previous[-1]


def clips_for(round_name):
    phrases = PROMPTS["retest" if round_name == "clear" else round_name]
    return [
        (STATE / round_name / f"{index:02}.mp4", phrase)
        for index, phrase in enumerate(phrases, 1)
    ]


def stop_process(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def capture(destination, device):
    with tempfile.TemporaryDirectory(dir=destination.parent) as scratch:
        clip = Path(scratch) / "clip.mp4"
        command = [
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-nostats",
            "-stats_period", "0.1", "-progress", "pipe:1", "-f", "avfoundation",
            "-framerate", "30", "-i", f"{device}:none", "-map", "0:v:0",
            "-an", "-t", "15", "-c:v", "libx264", "-preset", "ultrafast",
            "-pix_fmt", "yuv420p", str(clip),
        ]
        with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
            status = queue.Queue()

            def read_progress():
                ready = False
                for line in process.stdout:
                    if not ready and line.startswith(b"frame=") and int(line.split(b"=", 1)[1]) > 0:
                        ready = True
                        status.put(True)
                if not ready:
                    status.put(False)

            progress = threading.Thread(target=read_progress, daemon=True)
            progress.start()
            try:
                try:
                    ready = status.get(timeout=45)
                except queue.Empty:
                    ready = False
                if not ready or process.poll() is not None:
                    raise RuntimeError("The camera did not start. Check camera access and device selection.")
                input("Camera ready. Mouth the phrase silently, then press Return. ")
                if process.poll() == 0:
                    print("The 15-second limit expired. Try the phrase again.")
                    return False
                try:
                    process.stdin.write(b"q")
                    process.stdin.flush()
                except BrokenPipeError:
                    pass
                if process.wait(timeout=10) != 0:
                    raise RuntimeError("Could not save the camera clip.")
            finally:
                stop_process(process)
                progress.join()

        if input("Return to keep, or type r to redo. ").strip().lower() == "r":
            return False
        clip.replace(destination)
        return True


def record(round_name, device):
    clips = clips_for(round_name)
    clips[0][0].parent.mkdir(parents=True, exist_ok=True)
    print("Sit facing the camera in good light. Allow Terminal camera access if macOS asks.")
    for index, (destination, phrase) in enumerate(clips, 1):
        while not destination.exists():
            print(f"\n{index}/{len(clips)}  {phrase}")
            if input("Return to start the camera, or type q to quit. ").strip().lower() == "q":
                return
            capture(destination, device)
    print(f"Saved {len(clips)} video-only clips in {clips[0][0].parent.relative_to(ROOT)}.")


def mouth_frames(probe, clip):
    with tempfile.TemporaryDirectory(dir=STATE) as scratch:
        folder = Path(scratch)
        output = subprocess.run([probe, "--probe", clip, folder], capture_output=True, timeout=60)
        if output.returncode:
            raise RuntimeError(f"Could not process {clip.name}. {output.stderr.decode(errors='replace').strip()}")
        crops = (folder / "crops.raw").read_bytes()
        with (folder / "frames.csv").open(newline="") as stream:
            frames = list(csv.DictReader(stream))
        if not frames:
            raise RuntimeError(
                f"The macOS video probe decoded no frames from {clip.name}. "
                "If running in a restricted session, rerun the benchmark in macOS Terminal."
            )
        if len(crops) != len(frames) * FRAME_BYTES:
            raise RuntimeError(f"The probe produced incomplete mouth crops for {clip.name}.")
        if not any(frame["face"] == "1" for frame in frames):
            raise RuntimeError(f"No face landmarks were detected in {clip.name}. Check the video and retry.")
        times = [float(frame["t"]) for frame in frames]
        if times != sorted(times):
            raise RuntimeError(f"{clip.name} has out-of-order frames.")

        # Probe emits one crop per source frame. Match Auto-AVSR's 25 fps input.
        resampled = bytearray()
        frame_count = int((times[-1] - times[0]) * 25) + 1
        for index in range(frame_count):
            timestamp = times[0] + index / 25
            after = bisect_left(times, timestamp)
            neighbors = range(max(0, after - 1), min(len(times), after + 1))
            nearest = min(neighbors, key=lambda neighbor: abs(times[neighbor] - timestamp))
            start = nearest * FRAME_BYTES
            resampled.extend(crops[start:start + FRAME_BYTES])
        if frame_count < 10:
            raise RuntimeError(f"{clip.name} is too short. Record this clip again.")
        return resampled


class Sidecar:
    def __init__(self, process):
        self.process = process
        self.messages = queue.Queue()
        self.reader = threading.Thread(target=self.read_messages, daemon=True)
        self.reader.start()

    def read_messages(self):
        for line in self.process.stdout:
            self.messages.put(line)
        self.messages.put(None)

    def receive(self, timeout):
        try:
            line = self.messages.get(timeout=timeout)
        except queue.Empty:
            raise RuntimeError("The local recognizer timed out.") from None
        if line is None:
            raise RuntimeError("The local recognizer exited. See .benchmark/inference.log.")
        return json.loads(line)

    def send(self, header, payload):
        self.process.stdin.write(json.dumps(header).encode() + b"\n")
        self.process.stdin.write(payload)
        self.process.stdin.flush()


def recognizer_python():
    python = SOURCE / "inference/.venv/bin/python"
    if not python.is_file():
        raise RuntimeError("Run bash setup-benchmark.sh to install the local recognizer.")
    for model in ("vsr", "lm"):
        for filename in ("model.json", "model.pth"):
            if not (STATE / "models" / model / filename).is_file():
                raise RuntimeError("Run bash setup-benchmark.sh to download the local model files.")
    return python


@contextmanager
def recognizer(profile):
    python = recognizer_python()
    profile.mkdir(parents=True, exist_ok=True)
    command = [
        python, SOURCE / "inference/server.py", "--models", STATE / "models",
        "--profile", profile, "--no-llm",
    ]
    with (STATE / "inference.log").open("w") as log, subprocess.Popen(
        command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log,
        env={**os.environ, "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1"},
    ) as process:
        try:
            sidecar = Sidecar(process)
            if sidecar.receive(timeout=180)["type"] != "ready":
                raise RuntimeError("Unexpected response from the local recognizer.")
            yield sidecar
        finally:
            stop_process(process)
            sidecar.reader.join()


def measure(round_name, clips, probe):
    profile = STATE / ("baseline-profile" if round_name == "baseline" else "personal-profile")
    results = []
    with recognizer(profile) as sidecar:
        for index, (clip, phrase) in enumerate(clips, 1):
            started = time.perf_counter()
            payload = mouth_frames(probe, clip)
            sidecar.send({"type": "decode", "id": index, "frames": len(payload) // FRAME_BYTES,
                          "final": True, "quiet": True, "beam": 10}, payload)
            result = sidecar.receive(timeout=60)
            elapsed = time.perf_counter() - started
            if result["type"] != "result" or result["id"] != index or not result["done"]:
                raise RuntimeError("Unexpected response from the local recognizer.")
            if result.get("encode_ms") == result.get("search_ms") == 0:
                raise RuntimeError("The recognizer could not decode a clip. See .benchmark/inference.log.")
            transcript = result["text"]
            edits = word_edits(phrase, transcript)
            results.append({
                "clip": clip.name, "reference": phrase, "transcript": transcript,
                "word_edits": edits, "seconds": elapsed,
            })
            print(f"{phrase}\n  {transcript or '(empty)'}  |  {edits} edits, {elapsed:.2f} s", flush=True)

    usable = sum(result["word_edits"] <= 1 for result in results)
    median = statistics.median(result["seconds"] for result in results)
    passed = usable >= 8 and median < 3
    report = {
        "passed": passed, "phrases_with_at_most_one_edit": usable,
        "median_seconds": median, "results": results,
    }
    path = STATE / round_name / "report.json"
    path.write_text(json.dumps(report, indent=2) + "\n")
    print(f"Gate {'passed' if passed else 'missed'}. {usable}/10 phrases, {median:.2f} s median.")
    print(f"Report saved in {path.relative_to(ROOT)}.")
    return 0 if passed else 1


def calibrate(clips, probe):
    profile = STATE / "personal-profile"
    phrases = []
    payload = bytearray()
    for clip, phrase in clips:
        frames = mouth_frames(probe, clip)
        phrases.append({"text": phrase, "frames": len(frames) // FRAME_BYTES})
        payload.extend(frames)
    with tempfile.TemporaryDirectory(dir=STATE) as scratch:
        working_profile = Path(scratch)
        with recognizer(working_profile) as sidecar:
            sidecar.send({"type": "calibrate", "phrases": phrases, "val": [9, 10, 11]}, payload)
            message = sidecar.receive(timeout=300)
            while message["type"] == "progress":
                print(f"Calibration step {message['step']}/{message['total']}", flush=True)
                message = sidecar.receive(timeout=300)
        if message["type"] != "calibrated":
            raise RuntimeError("Unexpected response during calibration.")
        if "error" in message:
            raise RuntimeError(message["error"])
        if message["kept"]:
            profile.mkdir(exist_ok=True)
            (working_profile / "adapted.pt").replace(profile / "adapted.pt")
            print("Personal calibration kept.")
        else:
            print("This calibration did not improve validation. Using the prior model.")


def compare_predictions(engine, config, samples):
    rows = []
    for clip, reference, frames in samples:
        hypotheses, _ = engine.decode(frames, config)
        candidates = [
            {"text": guess.text, "score": guess.score, "word_edits": word_edits(reference, guess.text)}
            for guess in hypotheses
        ]
        edits = [candidate["word_edits"] for candidate in candidates] or [len(words(reference))]
        rows.append({
            "clip": clip.name, "reference": reference, "candidates": candidates,
            "top_one_word_edits": edits[0], "best_of_five_word_edits": min(edits),
        })
    return {
        "top_one_with_at_most_one_edit": sum(row["top_one_word_edits"] <= 1 for row in rows),
        "best_of_five_with_at_most_one_edit": sum(row["best_of_five_word_edits"] <= 1 for row in rows),
        "top_one_exact": sum(row["top_one_word_edits"] == 0 for row in rows),
        "best_of_five_exact": sum(row["best_of_five_word_edits"] == 0 for row in rows),
        "results": rows,
    }


def compare(round_name, clips, probe):
    profile = STATE / "personal-profile/adapted.pt"
    if not profile.is_file():
        raise RuntimeError("A saved personal calibration is required for the paired comparison.")
    python = recognizer_python()
    if Path(sys.prefix).resolve() != python.parent.parent.resolve():
        return subprocess.call(
            [python, "-B", __file__, "compare", round_name],
            env={**os.environ, "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1"},
        )

    # These imports use the pinned SilentFlow checkout and its Python environment.
    sys.path.insert(0, str(SOURCE / "inference"))
    import numpy as np
    import torch
    from adapt import load_adapted_state
    from vsr_engine import DecodeConfig, VSREngine

    print(f"Preparing {len(clips)} saved {round_name} clips.", flush=True)
    samples = [
        (clip, reference, np.frombuffer(mouth_frames(probe, clip), dtype=np.uint8).reshape(-1, 96, 96))
        for clip, reference in clips
    ]
    engine = VSREngine(str(STATE / "models"))
    config = DecodeConfig(beam_size=10, nbest=5)
    original = compare_predictions(engine, config, samples)
    load_adapted_state(engine, torch.load(profile, map_location="cpu", weights_only=True)["state"])
    personal = compare_predictions(engine, config, samples)

    path = STATE / round_name / "comparison.json"
    report = {"clip_set": round_name, "beam_size": config.beam_size, "original": original, "personal": personal}
    path.write_text(json.dumps(report, indent=2) + "\n")
    for name, result in (("Original", original), ("Calibrated", personal)):
        top_one = result["top_one_with_at_most_one_edit"]
        best_of_five = result["best_of_five_with_at_most_one_edit"]
        print(f"{name}: {top_one}/{len(clips)} within one edit at rank 1, {best_of_five}/{len(clips)} in the top five.")
    print(f"Report saved in {path.relative_to(ROOT)}.")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("record", "run", "calibrate", "compare"))
    parser.add_argument("round", choices=(*PROMPTS, "clear"), nargs="?")
    parser.add_argument("--device", default="default", help="AVFoundation camera name or index")
    args = parser.parse_args()
    defaults = {"calibrate": "calibration", "compare": "retest"}
    round_name = args.round or defaults.get(args.action, "baseline")
    if (args.action == "calibrate" and round_name != "calibration"
            or args.action in ("run", "compare") and round_name == "calibration"):
        parser.error("Use calibration clips for training and baseline, retest, or clear clips for scoring.")
    if args.action == "record":
        return record(round_name, args.device)

    clips = clips_for(round_name)
    if any(not clip.is_file() for clip, _ in clips):
        parser.error(f"Record all clips first with python3 benchmark.py record {round_name}.")
    probe = STATE / "swift/release/SilentFlow"
    if not probe.is_file():
        parser.error("Run bash setup-benchmark.sh to build the local video probe.")
    if args.action == "calibrate":
        return calibrate(clips, probe)
    if args.action == "compare":
        return compare(round_name, clips, probe)
    return measure(round_name, clips, probe)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, RuntimeError, subprocess.SubprocessError, ValueError) as error:
        raise SystemExit(str(error)) from None
    except (EOFError, KeyboardInterrupt):
        raise SystemExit("\nStopped.") from None
