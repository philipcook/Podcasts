#!/usr/bin/env python3
"""Run Podium's chapter comparison outside the app. Requires Python 3.9+.

    python3 scripts/cloudflare_chapters.py episode.mp3
    python3 scripts/cloudflare_chapters.py "Get Transcript.txt"

Audio (macOS afconvert) goes to Whisper. Podium timestamped .txt bypasses
Whisper. Both send the whole transcript to GPT-OSS via Cloudflare Workers AI.
Use Wrangler on PATH or set WRANGLER to its executable, or supply
CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID. No Worker deployment.
Results are cached by content under dist/cloudflare. Use a new --out for
an independent run. Cloudflare account quotas and billing apply.
"""
import argparse
import base64
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
import wave

API = "https://api.cloudflare.com/client/v4/accounts"
WHISPER = "@cf/openai/whisper-large-v3-turbo"
GPT = "@cf/openai/gpt-oss-20b"
PROMPT = Path(__file__).resolve().parents[1] / "prompts/Prompt-3.txt"


def request(url, token, data=None):
    req = urllib.request.Request(url, data, {
        "Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=300) as response:
            body = json.load(response)
    except urllib.error.HTTPError as error:
        raise RuntimeError(f"Cloudflare HTTP {error.code}: {error.read(500).decode(errors='replace')}") from None
    if not body.get("success"):
        raise RuntimeError(body.get("errors", "Cloudflare request failed"))
    return body["result"]


def connect():
    token = os.getenv("CLOUDFLARE_API_TOKEN")
    if not token:
        token = subprocess.check_output(
            [os.getenv("WRANGLER", "wrangler"), "auth", "token"],
            text=True, env=dict(os.environ, WRANGLER_HIDE_BANNER="true")).strip()
    account = os.getenv("CLOUDFLARE_ACCOUNT_ID")
    if not account:
        accounts = request(API, token)
        if len(accounts) != 1:
            raise ValueError("Set CLOUDFLARE_ACCOUNT_ID to select one account.")
        account = accounts[0]["id"]
    return lambda model, data: request(f"{API}/{account}/ai/run/{model}", token, data)


def infer(run, folder, name, model, payload):
    data = json.dumps(payload, ensure_ascii=False).encode()
    key = hashlib.sha256(model.encode() + data).hexdigest()[:16]
    cache = folder / f"{name}-{key}.json"
    if not cache.exists():
        print(f"  {model} {name}", flush=True)
        start = time.monotonic()
        result = run(model, data)
        if model == GPT and "choices" in result:
            choice = result["choices"][0]
            if choice.get("finish_reason") != "stop":
                raise ValueError(f"Incomplete chapter response: {choice.get('finish_reason')} {result.get('usage')}")
            result = {"response": choice["message"]["content"], "usage": result.get("usage")}
        record = {"model": model, "seconds": round(time.monotonic()-start, 2), "result": result}
        temporary = cache.with_suffix(".tmp")
        temporary.write_text(json.dumps(record, ensure_ascii=False, indent=2))
        temporary.replace(cache)
    return json.loads(cache.read_text())["result"]


def timestamp(ms):
    return f"{ms//60000:02}:{ms//1000%60:02}.{ms%1000:03}"


def transcribe(run, source, folder):
    lines = []
    with tempfile.TemporaryDirectory() as temp:
        pcm = str(Path(temp) / "audio.wav")
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000",
                        "-c", "1", str(source.resolve()), pcm], check=True)
        with wave.open(pcm) as audio:
            while audio.tell() < audio.getnframes():
                offset = audio.tell() / 16000
                block = audio.readframes(16000 * 180)
                if not block:
                    raise ValueError("Incomplete audio")
                buffer = io.BytesIO()
                with wave.open(buffer, "wb") as chunk:
                    chunk.setparams((1, 2, 16000, 0, "NONE", "NONE"))
                    chunk.writeframes(block)
                result = infer(run, folder, f"audio-{int(offset):05}", WHISPER,
                               {"audio": base64.b64encode(buffer.getvalue()).decode()})
                if result.get("text", "").strip() and not result.get("segments"):
                    raise ValueError("Whisper did not return timed segments")
                for segment in result.get("segments", []):
                    text = " ".join(segment["text"].split())
                    start = float(segment["start"])
                    if not 0 <= start < len(block)/32000:
                        raise ValueError("Whisper timestamp outside audio block")
                    if text:
                        lines.append(f"{timestamp(round((offset+start)*1000))} {text}")
    return "\n".join(lines)


def parse(text):
    rows = {}
    for line in text.strip().splitlines():
        if not line.strip():
            continue
        match = re.fullmatch(r"(\d+):([0-5]\d)\.(\d{3})\s+(.+)", line.strip())
        if not match:
            raise ValueError(f"Expected mm:ss.mmm text, got {line[:70]!r}")
        minutes, seconds, ms, title = match.groups()
        start = int(minutes)*60000 + int(seconds)*1000 + int(ms)
        if rows and start <= next(reversed(rows)):
            raise ValueError(f"Repeated or unordered timestamp {timestamp(start)}")
        rows[start] = title
    if not rows:
        raise ValueError("Empty transcript or chapter list")
    return rows


def process(run, source, out):
    digest = hashlib.sha256()
    with source.open("rb") as stream:
        for block in iter(lambda: stream.read(1024*1024), b""):
            digest.update(block)
    folder = out / f"{source.stem}-{digest.hexdigest()[:12]}"
    folder.mkdir(parents=True, exist_ok=True)
    print(folder.resolve(), flush=True)
    transcript = (source.read_text(encoding="utf-8-sig") if source.suffix.lower() == ".txt"
                  else transcribe(run, source, folder))
    speech = parse(transcript)
    (folder / "transcript.txt").write_text(transcript)
    prompt = (PROMPT.read_text().strip().removesuffix("Repeat Item")
              .replace("Repeat Index", "1").replace("chunkCount", "1"))
    (folder / "instructions.txt").write_text(prompt)
    for effort, temperature in (("low", 0.6), ("medium", 0.6), ("medium", 0.35)):
        attempt = f"{effort}-{temperature}"
        try:
            result = infer(run, folder, "chapters", GPT, {
                "messages": [{"role": "user", "content": prompt + transcript}],
                "temperature": temperature, "reasoning_effort": effort, "max_tokens": 16384})
            answer = result["response"].strip()
            (folder / f"candidate-{attempt}.txt").write_text(answer + "\n")
            chapters = validate(answer, speech)
        except ValueError as error:
            print(f"  {attempt}: {error}", flush=True)
            if temperature == 0.35:
                raise
            continue
        (folder / "chapters.txt").write_text(answer + "\n")
        print(f"  {len(chapters)} chapters ({effort})", result.get("usage", {}))
        break


def validate(answer, speech):
    chapters = parse(answer)
    if next(iter(chapters)) != 0:
        raise ValueError("First chapter must start at zero")
    for start in chapters:
        if start and start not in speech:
            raise ValueError(f"Invented chapter boundary {timestamp(start)}")
    for label in ("intro", "outro"):
        if sum(title.lower() == label for title in chapters.values()) > 1:
            raise ValueError(f"Multiple {label} chapters")
    return chapters


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("episodes", nargs="+", type=Path)
    parser.add_argument("--out", type=Path, default=Path("dist/cloudflare"))
    args = parser.parse_args()
    cloudflare = connect()
    for episode in args.episodes:
        process(cloudflare, episode, args.out)
