#!/usr/bin/env python3
"""Local Faster Whisper worker. Requests contain mono float32 microphone samples."""

import json
import os
import sys

import av
import numpy as np
from faster_whisper import WhisperModel


def send(**message):
    print(json.dumps(message), flush=True)


def prepare_audio(raw, rate):
    audio = np.frombuffer(raw, dtype="<f4").copy()
    if rate != 16000:
        resampler = av.AudioResampler(format="flt", layout="mono", rate=16000)
        frame = av.AudioFrame.from_ndarray(audio.reshape(1, -1), format="flt", layout="mono")
        frame.sample_rate = rate
        frames = resampler.resample(frame) + resampler.resample(None)
        audio = np.concatenate([frame.to_ndarray().reshape(-1) for frame in frames])
    peak = float(np.max(np.abs(audio)))
    if peak < 0.00005:
        return None
    # Give quiet recordings more level while preserving their dynamics.
    return audio * min(20.0, max(1.0, 0.6 / peak))


def main():
    model = WhisperModel(
        sys.argv[1], device="cpu", compute_type="int8",
        cpu_threads=min(6, os.cpu_count() or 1), local_files_only=True,
    )
    send(type="ready")
    stream = sys.stdin.buffer
    for line in stream:
        request = json.loads(line)
        rate = int(request["rate"])
        count = int(request["samples"])
        if not (8000 <= rate <= 192000 and 0 <= count <= rate * 20):
            raise ValueError("Invalid microphone format or duration.")
        raw = stream.read(count * 4)
        if len(raw) != count * 4:
            break
        if count < rate / 4:
            send(type="result", id=request["id"], text="", done=True,
                 error="Hold until you finish whispering.")
            continue
        try:
            audio = prepare_audio(raw, rate)
            if audio is None:
                send(type="result", id=request["id"], text="", done=True,
                     error="The microphone captured almost no signal. Check the input in Sound settings.")
                continue
            include_words = request.get("include_words", False)
            segments, _ = model.transcribe(
                audio, language="en", beam_size=3, temperature=0,
                vad_filter=False, condition_on_previous_text=False,
                word_timestamps=include_words,
            )
            segments = list(segments)
            text = "".join(segment.text for segment in segments).strip()
            result = {"type": "result", "id": request["id"], "text": text, "done": True}
            if include_words:
                result["words"] = [
                    {"text": word.word, "probability": word.probability}
                    for segment in segments for word in (segment.words or [])
                ]
            send(**result)
        except Exception as error:
            print(f"Whisper inference failed: {error}", file=sys.stderr, flush=True)
            send(type="result", id=request["id"], text="", done=True,
                 error="Local Whisper failed. See .benchmark/whisper.log.")


if __name__ == "__main__":
    main()
