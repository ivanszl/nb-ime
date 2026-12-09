"""Evaluate ASR over local edits, or compare stages from synthetic --test-file replays.

Usage:
  python3 tools/eval_edits.py --limit 25 --runs 2
  python3 tools/eval_edits.py --url ws://127.0.0.1:16016 --limit 30 --runs 2 --json /tmp/eval.json
  python3 tools/eval_edits.py --fixtures tools/dictation_fixtures.json --synthesize /tmp/nbime-clips
  python3 tools/eval_edits.py --fixtures tools/dictation_fixtures.json --replays /tmp/replays
"""
import argparse
from array import array
import json
import math
from pathlib import Path
import re
import statistics
import subprocess
import sys
import tempfile
import time
import wave

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "server"))
import transcribe_api as api


def normalize_eval(text: str) -> str:
    return re.sub(r"[\s，,。\.！？!\?、；;：:\"'“”‘’()（）\[\]【】\-_]+", "", text).lower()


def edit_distance(a: str, b: str) -> int:
    if a == b:
        return 0
    if not a:
        return len(b)
    if not b:
        return len(a)
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        curr = [i] + [0] * len(b)
        for j, cb in enumerate(b, 1):
            cost = 0 if ca == cb else 1
            curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
        prev = curr
    return prev[-1]


def load_pcm_f32(wav_path: Path) -> bytes:
    with wave.open(str(wav_path), "rb") as w:
        if (w.getframerate(), w.getnchannels(), w.getsampwidth()) != (16000, 1, 2):
            raise ValueError(f"Expected 16kHz mono PCM16: {wav_path}")
        samples = array("h", w.readframes(w.getnframes()))
    return array("f", (v / 32768.0 for v in samples)).tobytes()


def load_hotwords(path: Path) -> str:
    if not path.exists():
        return ""
    words = []
    seen = set()
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        for sep in ("~=", "=>", "->", "→", "＝", "="):
            if sep in line:
                line = line.split(sep, 1)[1].strip()
                break
        if line and line not in seen:
            seen.add(line)
            words.append(line)
    return "，".join(words)


def load_samples(edits_dir: Path, limit: int, min_sec: float, max_sec: float):
    jsonl = edits_dir / "edits.jsonl"
    rows = []
    for raw in jsonl.read_text(encoding="utf-8").splitlines():
        if not raw.strip():
            continue
        row = json.loads(raw)
        audio = row.get("audio") or ""
        secs = float(row.get("seconds") or 0)
        final = (row.get("final") or "").strip()
        if not row.get("changed") or not audio or not final:
            continue
        if not (min_sec <= secs <= max_sec):
            continue
        wav = edits_dir / audio
        if wav.exists():
            rows.append((wav, secs, row.get("recognized", ""), final))
    return rows[-limit:] if limit > 0 else rows


def percentile(vals, p):
    if not vals:
        return 0.0
    s = sorted(vals)
    idx = min(len(s) - 1, max(0, int((len(s) - 1) * p)))
    return s[idx]


def replay_rows(case, paths):
    for path in paths:
        stages = {}
        timing = {}
        observed = None
        native_match = False
        for line in path.read_text(encoding="utf-8").splitlines():
            tag, _, data = line.partition(" ")
            if tag in ("REPLAY_ASR", "REPLAY_RULES", "REPLAY_POLISH", "REPLAY_FINAL"):
                stages[tag.removeprefix("REPLAY_").lower()] = json.loads(data)
            elif tag == "DICTATION_TIMING":
                timing = dict(field.split("=", 1) for field in data.split())
            elif tag == "DICTATION_OBSERVED":
                observed = dict(field.split("=", 1) for field in data.split())
            elif line == "PASTE_HOST exact":
                native_match = True
        comparison = {}
        for stage, data in stages.items():
            text = data["text"]
            ref = case.get("final_reference", case["reference"]) if stage == "final" else case["reference"]
            normalized = normalize_eval(ref)
            comparison[stage] = {
                "reference": ref, "text": text, "exact": text == ref,
                "missing_keys": [key for key in case["keys"] if key not in text],
                "normalized_errors": edit_distance(normalized, normalize_eval(text)),
                "normalized_length": max(1, len(normalized)),
                **({"note": data["note"]} if "note" in data else {}),
            }
        if observed and native_match and observed["id"] == timing.get("id"):
            timing["observed_ms"] = observed["observed_ms"]
        if native_match:
            timing["native_match"] = True
        yield {"sample": case["id"], "run": path.stem.rsplit(".", 1)[-1],
               "group": case["group"], "timing": timing, "stages": comparison}


def replay_summary(rows):
    def series(start, end):
        values = sorted(int(t[end]) - int(t[start]) for row in rows if (t := row["timing"])
                        and t.get(start, "-") != "-" and t.get(end, "-") != "-")
        return {"n": len(values), "p50_ms": statistics.median(values),
                "p95_ms": values[math.ceil(len(values) * 0.95) - 1]} if values else {"n": 0}

    quality = {}
    for stage in ("asr", "rules", "polish", "final"):
        results = [row["stages"][stage] for row in rows if stage in row["stages"]]
        if not results:
            continue
        quality[stage] = {
            "n": len(results), "exact": sum(result["exact"] for result in results),
            "all_keys": sum(not result["missing_keys"] for result in results),
            "normalized_cer": round(sum(r["normalized_errors"] for r in results)
                                    / sum(r["normalized_length"] for r in results), 4),
        }
    outcomes = {}
    for row in rows:
        outcome = row["timing"].get("outcome", "missing")
        outcomes[outcome] = outcomes.get(outcome, 0) + 1
    preview_rows = [row for row in rows if row["timing"].get("preview") == "on"]
    without_draft = sum(row["timing"]["draft_ms"] == "-" for row in preview_rows)
    return {
        "n": len(rows), "outcomes": outcomes, "preview_on": len(preview_rows), "without_draft": without_draft,
        "native_exact": sum(row["timing"].get("native_match", False) for row in rows),
        "press_to_voice": series("pressed_ms", "voice_ms"), "voice_to_draft": series("voice_ms", "draft_ms"),
        "release_to_final": series("released_ms", "polished_ms"),
        "release_to_asr": series("released_ms", "asr_ms"), "asr_to_final": series("asr_ms", "polished_ms"),
        "release_to_post": series("released_ms", "posted_ms"), "release_to_observed": series("released_ms", "observed_ms"),
        "quality": quality,
    }


def evaluate_replays(fixtures, replays):
    cases = json.loads(fixtures.read_text(encoding="utf-8"))
    rows = [row for case in cases for row in replay_rows(case, sorted(replays.glob(f'{case["id"]}.*.log')))]
    if not rows:
        raise SystemExit("No synthetic replay logs found.")
    groups = {case["group"] for case in cases}
    return {
        "summary": replay_summary(rows),
        "groups": {group: replay_summary([row for row in rows if row["group"] == group]) for group in sorted(groups)},
        "missing_samples": [case["id"] for case in cases if not any(row["sample"] == case["id"] for row in rows)],
        "details": rows,
    }


def synthesize(fixtures, destination):
    """Generate disposable 16 kHz clips using the macOS test rig's built-in voices."""
    destination.mkdir(parents=True, exist_ok=True)
    voices = {"zh": "Tingting", "en": "Samantha"}
    cases = json.loads(fixtures.read_text(encoding="utf-8"))
    with tempfile.TemporaryDirectory(prefix="nbime-speech-") as temporary:
        aiff = Path(temporary) / "part.aiff"
        wav = Path(temporary) / "part.wav"
        for case in cases:
            frames = array("h", [0] * 1600)
            for language, text, *gain in case["speech"]:
                aiff.unlink(missing_ok=True)
                wav.unlink(missing_ok=True)
                subprocess.run(["say", "-v", voices[language], "-r", "185", "-o", str(aiff), text],
                               check=True, timeout=15)
                subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)],
                               check=True, timeout=15)
                with wave.open(str(wav)) as clip:
                    pcm = array("h", clip.readframes(clip.getnframes()))
                active = [i for i, sample in enumerate(pcm) if abs(sample) >= 120]
                if not active:
                    raise ValueError(f"No audible synthetic speech for {case['id']}")
                pcm = pcm[max(0, active[0] - 320):active[-1] + 480]
                if gain:
                    pcm = array("h", (round(sample * gain[0]) for sample in pcm))
                frames.extend(pcm)
                frames.extend([0] * 1120)
            path = destination / f'{case["id"]}.wav'
            with wave.open(str(path), "wb") as clip:
                clip.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
                clip.writeframes(frames.tobytes())
            print(f"{path.name}: {len(frames) / 16000:.2f}s")


def main():
    default_dir = Path.home() / "Library/Application Support/NBIME"
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--data-dir", type=Path, default=default_dir)
    p.add_argument("--url", default="ws://127.0.0.1:16016")
    p.add_argument("--limit", type=int, default=20)
    p.add_argument("--runs", type=int, default=2)
    p.add_argument("--min-sec", type=float, default=0.8)
    p.add_argument("--max-sec", type=float, default=15.0)
    p.add_argument("--no-hotwords", action="store_true")
    p.add_argument("--json", type=Path)
    p.add_argument("--fixtures", type=Path, help="Synthetic manifest for --replays or --synthesize.")
    synthetic = p.add_mutually_exclusive_group()
    synthetic.add_argument("--replays", type=Path, help="Directory of <sample-id>.<run>.log output from --test-file.")
    synthetic.add_argument("--synthesize", type=Path, help="Write synthetic WAV clips on the macOS test rig.")
    args = p.parse_args()

    if args.fixtures or args.replays or args.synthesize:
        if not args.fixtures or not (args.replays or args.synthesize):
            p.error("provide --fixtures with --replays or --synthesize")
        if args.synthesize:
            synthesize(args.fixtures, args.synthesize)
            return
        report = evaluate_replays(args.fixtures, args.replays)
        if args.json:
            args.json.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
        print(json.dumps({key: value for key, value in report.items() if key != "details"},
                         ensure_ascii=False, indent=2))
        return

    api.args = argparse.Namespace(asr=args.url)
    context = "" if args.no_hotwords else load_hotwords(args.data_dir / "hotwords.txt")
    samples = load_samples(args.data_dir / "edits", args.limit, args.min_sec, args.max_sec)
    if not samples:
        print("No matching samples found.")
        return

    latencies = []
    total_dist = 0
    total_ref = 0
    consistent = 0
    exact = 0
    slow_over_3s = 0
    details = []

    for idx, (wav, secs, _, ref) in enumerate(samples, 1):
        pcm = load_pcm_f32(wav)
        outputs = []
        run_ms = []
        for _ in range(args.runs):
            t0 = time.perf_counter()
            out = api.recognize(pcm, context, "auto")
            ms = (time.perf_counter() - t0) * 1000
            outputs.append(out)
            run_ms.append(round(ms, 1))
            latencies.append(ms)
            if ms >= 3000:
                slow_over_3s += 1
        same = len(set(outputs)) == 1
        if same:
            consistent += 1
        exact += outputs[0] == ref
        ref_norm = normalize_eval(ref)
        hyp_norm = normalize_eval(outputs[0])
        dist = edit_distance(ref_norm, hyp_norm)
        total_dist += dist
        total_ref += max(1, len(ref_norm))
        details.append(dict(
            audio=wav.name, secs=round(secs, 2), run_ms=run_ms,
            consistent=same, exact=outputs[0] == ref, cer=round(dist / max(1, len(ref_norm)), 4),
        ))
        print(f"[{idx:02d}/{len(samples)}] {wav.name} ({secs:.1f}s) ms={run_ms} same={same} cer={dist/max(1,len(ref_norm)):.3f}", flush=True)

    summary = dict(
        samples=len(samples),
        runs_per_sample=args.runs,
        consistent_samples=consistent,
        consistency_rate=round(consistent / len(samples), 4),
        avg_cer=round(total_dist / max(1, total_ref), 4),
        exact_samples=exact,
        p50_ms=round(statistics.median(latencies), 1),
        p95_ms=round(percentile(latencies, 0.95), 1),
        max_ms=round(max(latencies), 1),
        slow_over_3s=slow_over_3s,
    )
    print("SUMMARY:", json.dumps(summary, ensure_ascii=False))
    if args.json:
        args.json.write_text(json.dumps({"summary": summary, "details": details}, ensure_ascii=False, indent=2), encoding="utf-8")


if __name__ == "__main__":
    main()
