#!/usr/bin/env python3
"""Replay the old and current SegmenterCore. Read private audio in place."""
from __future__ import annotations

import argparse
import io
import math
from dataclasses import dataclass
from pathlib import Path
from zipfile import ZipFile

import numpy as np
import soundfile as sf

RATE = 16000
FRAME = 320
PRE_ROLL = 7360
MAX_SAMPLES = 240000


@dataclass(frozen=True)
class Cut:
    start: float
    end: float
    samples: int
    cap: bool
    pending: bool


def frames(samples):
    for offset in range(0, len(samples), FRAME):
        frame = samples[offset:offset + FRAME]
        squares = frame * frame  # Swift multiplies Float before accumulating Double.
        rms = math.sqrt(float(np.sum(squares, dtype=np.float64)) / len(frame))
        yield offset, offset + len(frame), 20 * math.log10(max(rms, 0.00001))


def segment(source_frames, margin=None, required=3, silence_ms=1000):
    noise, opener, ref = [], [], []
    noise_floor = -50.0
    warmup = 0
    pre = active = run = 0
    opened = False
    start = last = 0.0
    silence_start = None
    cuts = []

    def finish(end, cap=False, pending=False):
        nonlocal opened, active, pre, run, silence_start
        duration = max(0, end - start)
        trailing = max(0, int((active / RATE - duration) * RATE))
        count = active - trailing if 0 < trailing < active else active
        cuts.append(Cut(start, end, count, cap, pending))
        opened = False
        active = pre = run = 0
        silence_start = None
        opener.clear()
        ref.clear()

    for begin, end, level in source_frames:
        size, frame_start, frame_end = end - begin, begin / RATE, end / RATE
        if not opened:
            if warmup < 50 or level < noise_floor + 6:
                warmup = min(warmup + 1, 50)
                noise.append(level)
                noise = noise[-150:]
                noise_floor = sorted(noise)[len(noise) // 5]
            pre = min(pre + size, PRE_ROLL)
            if level >= noise_floor + 10:
                opener.append(level)
                if len(opener) == 8:
                    opened, active = True, pre
                    start, last = max(0, frame_end - pre / RATE), frame_end
                    pre = 0
                    if margin is not None:
                        ref.extend(quantize(value) for value in opener)
            else:
                opener.clear()
            continue
        active += size
        if margin is None:
            confirmed = level >= noise_floor + 6
        else:
            ref.append(quantize(level))
            p95 = sorted(ref)[math.ceil(len(ref) * .95) - 1]
            run = run + 1 if level >= max(noise_floor + 6, p95 - margin) else 0
            confirmed = run >= required
        if confirmed:
            last, silence_start = frame_end, None
        elif silence_start is None:
            silence_start = frame_start
        if silence_start is not None and frame_end - last >= silence_ms / 1000:
            finish(silence_start if margin is None else last)
        elif active >= MAX_SAMPLES:
            finish(frame_start, cap=True)
    if opened:
        finish(last, pending=True)
    return cuts


def quantize(db):
    return min(240, max(0, math.floor((db + 120) * 2 + .5))) * .5 - 120


def load(path):
    audio, sample_rate = sf.read(path, dtype='float32', always_2d=True)
    mono = audio.mean(axis=1)
    if sample_rate != RATE:
        from scipy.signal import resample_poly
        gcd = math.gcd(RATE, sample_rate)
        mono = resample_poly(mono, RATE // gcd, sample_rate // gcd).astype(np.float32)
    return mono


def composite(sentence, room=False):
    state = 0x4f1bbcdc

    def noise():
        nonlocal state
        state = (state * 2862933555777941757 + 3037000493) & ((1 << 64) - 1)
        return ((state >> 33) & 65535) / 32767.5 - 1

    prefix = np.zeros(24000, dtype=np.float32) if room else np.array(
        [noise() * 0.00316227766 for _ in range(24000)], dtype=np.float32)
    source = np.concatenate((prefix, sentence, np.zeros(8000, dtype=np.float32),
                             sentence, np.zeros(48000 if room else 32000, dtype=np.float32)))
    if room:
        for i in range(len(source)):
            source[i] += np.float32(noise() * 0.0005011872 * 1.7320508)
        for start in range(0, len(source), 11200):
            for i in range(start, min(len(source), start + 640)):
                source[i] += np.float32(noise() * 0.0012589254 * 1.7320508)
    return source, (32000 + 2 * len(sentence)) / RATE


def describe(cuts):
    return '[' + '; '.join(f'{c.start:.3f}..{c.end:.3f}s samples={c.samples} cap={c.cap} pending={c.pending}' for c in cuts) + ']'


def evaluate(cuts, expected):
    delta = cuts[0].end - 1.5 - expected if cuts else float('nan')
    return len(cuts) == 1 and not (cuts[0].cap or cuts[0].pending) and -.3 <= delta <= .5, delta


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--root', type=Path, required=True)
    parser.add_argument('--margin', type=float, default=30)
    parser.add_argument('--run', type=int, default=3)
    parser.add_argument('--sweep', action='store_true')
    args = parser.parse_args()
    fixture_dir = Path(__file__).resolve().parents[1] / 'tests' / 'fixtures'
    for name in ('zh', 'en'):
        sentence = load(fixture_dir / f'{name}_01_sentence_16k.wav')
        for room in (False, True):
            source, expected = composite(sentence, room)
            levels = list(frames(source))
            print(f'FIXTURE {name} room={room} expected={expected:.3f}s old={describe(segment(levels))} '
                  f'new={describe(segment(levels, args.margin, args.run))}')

    recordings = args.root / 'recordings'
    with ZipFile(recordings / 'raw' / 'e2e5_20261230-164501.zip') as archive:
        room = load(io.BytesIO(archive.read('4.wav')))[7 * RATE:14 * RATE]
        assert len(room) == 7 * RATE
        print(f'ROOM7S rate={RATE} samples={len(room)}')
        field = []
        for distance in ('1m', '2m'):
            paths = sorted((recordings / distance).glob('*.wav'))
            assert len(paths) == 30, (distance, len(paths))
            for path in paths:
                raw = load(path)
                raw_frames = list(frames(raw))
                p95 = sorted(level for _, _, level in raw_frames)[math.ceil(len(raw_frames) * .95) - 1]
                last = max(end / RATE for _, end, level in raw_frames if level >= p95 - 25)
                levels = list(frames(np.concatenate((room[:24000], raw, room[:48000]))))
                field.append((f'{distance}/{path.name}', levels, last))
        real = [(f'{i}.wav', list(frames(np.concatenate((room[:24000], load(io.BytesIO(archive.read(f'{i}.wav'))))))))
                for i in range(1, 5)]
    scores = []
    for path, levels, expected in field:
        old = segment(levels)
        new = segment(levels, args.margin, args.run)
        ok, delta = evaluate(new, expected)
        scores.append(ok)
        print(f'{path} old={len(old)} {describe(old)} new={len(new)} {describe(new)} '
              f'raw_last_voice={expected:.3f}s delta={delta:+.3f}s pass={ok}')
    print(f'FIELD SUMMARY {sum(scores)}/{len(scores)} margin={args.margin}dB run={args.run}')
    for name, levels in real:
        print(f'REAL {name} old={describe(segment(levels))} new={describe(segment(levels, args.margin, args.run))}')
    if args.sweep:
        for margin in range(20, 31):
            for run in range(2, 6):
                field_cuts = [(path, segment(levels, margin, run), expected) for path, levels, expected in field]
                failures = [path for path, cuts, expected in field_cuts if not evaluate(cuts, expected)[0]]
                counts = sum(len(cuts) == 1 for _, cuts, _ in field_cuts)
                real_cuts = [segment(levels, margin, run) for _, levels in real]
                real_ok = len(real_cuts[0]) >= 2 and not any(c.cap for cuts in real_cuts for c in cuts)
                print(f'SWEEP margin={margin} run={run} single={counts}/60 pass={60-len(failures)}/60 '
                      f'real_pass={real_ok} failures={",".join(failures)}')


if __name__ == '__main__':
    main()
