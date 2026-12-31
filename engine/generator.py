#!/usr/bin/env python3
"""Generate a vertical short with bounded, trusted external integrations."""

from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import textwrap
import time
import uuid
from urllib.parse import urlsplit

try:
    import edge_tts
except ImportError:
    edge_tts = None

try:
    import requests
except ImportError:
    requests = None

ROOT = Path(__file__).resolve().parent.parent
ASSETS = Path(__file__).resolve().parent / "assets"
OUTPUT = ROOT / "output"
WIDTH, HEIGHT, FPS = 1080, 1920, 30
MAX_DURATION = 90.0
MAX_MEDIA_BYTES = 200 * 1024 * 1024


def flag(value: str) -> bool:
    return value.strip().lower() in {"true", "1", "yes"}


def clean_title(value: str) -> str:
    # Keep user text out of filter expressions and subtitle formatting.
    value = "".join(c if c.isprintable() else " " for c in value)
    value = re.sub(r"[<>{}\\]", "", value)
    return " ".join(value.split())[:1000] or "İlham veren fikirler"


def bounded_json(response, limit: int = 1024 * 1024):
    response.raise_for_status()
    if not 200 <= response.status_code < 300:
        raise ValueError("Unexpected redirect")
    data = bytearray()
    deadline = time.monotonic() + 30
    for chunk in response.iter_content(16384):
        data.extend(chunk)
        if len(data) > limit or time.monotonic() > deadline:
            raise ValueError("API response too large")
    return json.loads(data)


def create_script(title: str) -> str:
    title = clean_title(title)
    prompt = ("Aşağıdaki konu veya metin için yaklaşık 45–55 saniyelik, "
              "doğal Türkçe bir video seslendirme metni yaz. "
              "Yalnızca seslendirme metnini döndür: " + title)
    providers = [
        ("Gemini", os.environ.get("GEMINI_API_KEY"),
         "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent",
         {"contents": [{"parts": [{"text": prompt}]}], "generationConfig": {"maxOutputTokens": 512}}),
        ("Groq", os.environ.get("GROQ_API_KEY"),
         "https://api.groq.com/openai/v1/chat/completions",
         {"model": "llama-3.3-70b-versatile", "messages": [{"role": "user", "content": prompt}],
          "max_tokens": 512}),
    ]
    for name, key, url, payload in providers:
        if not key or requests is None:
            continue
        headers = {"x-goog-api-key": key} if name == "Gemini" else {"Authorization": "Bearer" + " " + key}
        try:
            with requests.post(url, headers=headers, json=payload, timeout=(5, 25),
                               allow_redirects=False, stream=True) as response:
                body = bounded_json(response)
            if name == "Gemini":
                text = body["candidates"][0]["content"]["parts"][0]["text"]
            else:
                text = body["choices"][0]["message"]["content"]
            if not isinstance(text, str) or not text.strip():
                raise ValueError("Empty script")
            return clean_title(text)
        except (requests.RequestException, ValueError, KeyError, IndexError, TypeError):
            print(f"{name} script generation unavailable; trying fallback.", file=sys.stderr)
    print("Using supplied text directly as the narration script.", file=sys.stderr)
    return title


def pexels_video(title: str, work: Path) -> Path | None:
    key = os.environ.get("PEXELS_API_KEY")
    if not key or requests is None:
        return None
    try:
        with requests.get(
            "https://api.pexels.com/videos/search", headers={"Authorization": key},
            params={"query": title[:120], "orientation": "portrait", "per_page": 5},
            timeout=(5, 20), allow_redirects=False, stream=True,
        ) as response:
            result = bounded_json(response)
        for video in result.get("videos", []):
            candidates = sorted(video.get("video_files", []),
                                key=lambda item: abs((item.get("height") or 0) - 1920))
            for candidate in candidates:
                url = candidate.get("link", "")
                parsed = urlsplit(url)
                if (parsed.scheme != "https" or parsed.hostname != "videos.pexels.com"
                        or parsed.port not in (None, 443) or parsed.username or parsed.password
                        or candidate.get("file_type") != "video/mp4"):
                    continue
                path = work / "pexels.mp4"
                with requests.get(url, timeout=(5, 30), allow_redirects=False, stream=True) as response:
                    response.raise_for_status()
                    if not 200 <= response.status_code < 300:
                        raise ValueError("Unexpected redirect")
                    length = int(response.headers.get("Content-Length", "0"))
                    if length > MAX_MEDIA_BYTES:
                        raise ValueError("Stock video too large")
                    size = 0
                    deadline = time.monotonic() + 90
                    with path.open("wb") as file:
                        for chunk in response.iter_content(65536):
                            size += len(chunk)
                            if size > MAX_MEDIA_BYTES or time.monotonic() > deadline:
                                raise ValueError("Stock video too large")
                            file.write(chunk)
                if size:
                    return path
        return None
    except (requests.RequestException, ValueError, KeyError, TypeError, AttributeError, OSError):
        print("Pexels unavailable; using local visual fallback.", file=sys.stderr)
        return None


def local_media(folder: Path, extensions: set[str]) -> list[Path]:
    """Only accept regular, non-symlinked files inside the designated asset tree."""
    if folder.is_symlink() or not folder.is_dir():
        return []
    root = ASSETS.resolve()
    files = []
    for path in sorted(folder.iterdir()):
        try:
            if (
                not path.is_symlink()
                and path.is_file()
                and path.resolve().is_relative_to(root)
                and path.suffix.lower() in extensions
                and path.stat().st_size <= MAX_MEDIA_BYTES
            ):
                files.append(path.resolve())
        except OSError:
            continue
        if len(files) == 6:
            break
    return files


def run(command: list[str], *, cwd: Path, timeout: int) -> None:
    subprocess.run(
        command, cwd=cwd, check=True, timeout=timeout,
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
    )


def duration(path: Path, cwd: Path) -> float:
    result = subprocess.run(
        ["ffprobe", "-v", "error", "-show_entries", "format=duration",
         "-of", "default=noprint_wrappers=1:nokey=1", str(path)],
        cwd=cwd, check=True, timeout=30, stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    value = float(result.stdout.strip())
    if not 0 < value <= MAX_DURATION:
        raise ValueError("Invalid narration duration")
    return value


async def edge_speech(script: str, voice: str, path: Path) -> list[tuple[float, float, str]]:
    boundaries = []
    written = 0
    communicator = edge_tts.Communicate(script, voice, boundary="WordBoundary",
                                        connect_timeout=8, receive_timeout=15, max_retries=0)
    with path.open("wb") as file:
        async for part in communicator.stream():
            if part["type"] == "audio":
                written += len(part["data"])
                if written > 20 * 1024 * 1024:
                    raise ValueError("Speech output too large")
                file.write(part["data"])
            elif part["type"] == "WordBoundary":
                start = part["offset"] / 10_000_000
                end = start + part["duration"] / 10_000_000
                text = clean_title(part["text"])
                if 0 <= start < end <= MAX_DURATION:
                    boundaries.append((start, end, text))
    if not written:
        raise ValueError("Empty speech output")
    return boundaries


def narration(script: str, voice: str, work: Path) -> tuple[Path | None, float, list[tuple[float, float, str]]]:
    (work / "script.txt").write_text(script, encoding="utf-8")
    neural_voice = "tr-TR-AhmetNeural" if voice == "Ahmet" else "tr-TR-EmelNeural"
    if edge_tts is not None:
        try:
            boundaries = asyncio.run(asyncio.wait_for(
                edge_speech(script, neural_voice, work / "speech.mp3"), timeout=45))
            return work / "speech.mp3", duration(work / "speech.mp3", work), boundaries
        except Exception:
            print("Online speech unavailable; trying offline speech.", file=sys.stderr)
    espeak = shutil.which("espeak-ng") or shutil.which("espeak")
    if espeak:
        try:
            run([espeak, "-v", "tr", "-s", "160", "-f", "script.txt",
                 "-w", "speech.wav"], cwd=work, timeout=45)
            return work / "speech.wav", duration(work / "speech.wav", work), []
        except (subprocess.SubprocessError, OSError, ValueError):
            print("Offline speech unavailable; using silent narration.", file=sys.stderr)
    else:
        print("No speech synthesizer found; using silent narration.", file=sys.stderr)
    return None, min(MAX_DURATION, max(8.0, len(script.split()) / 2.3)), []


def timestamp(seconds: float) -> str:
    milliseconds = max(0, round(seconds * 1000))
    hours, milliseconds = divmod(milliseconds, 3_600_000)
    minutes, milliseconds = divmod(milliseconds, 60_000)
    seconds, milliseconds = divmod(milliseconds, 1000)
    return f"{hours:02}:{minutes:02}:{seconds:02},{milliseconds:03}"


def make_subtitles(script: str, seconds: float, path: Path,
                   boundaries: list[tuple[float, float, str]] | None = None) -> None:
    def wrap(text: str) -> str:
        lines = textwrap.wrap(text, width=10)
        if len(lines) > 2:
            lines = lines[:2]
            lines[-1] = lines[-1][:9] + "…"
        return "\n".join(lines)

    if boundaries:
        with path.open("w", encoding="utf-8") as file:
            for index, (start, end, word) in enumerate(boundaries, 1):
                if start >= seconds:
                    break
                file.write(f"{index}\n{timestamp(start)} --> {timestamp(min(end, seconds))}\n{wrap(word)}\n\n")
        return
    chunks: list[str] = []
    current = ""
    for word in script.split():
        candidate = f"{current} {word}".strip()
        if current and len(candidate) > 20:
            chunks.append(current)
            current = word
        else:
            current = candidate
    if current:
        chunks.append(current)
    total = sum(len(chunk) for chunk in chunks)
    elapsed = 0.0
    with path.open("w", encoding="utf-8") as file:
        for index, chunk in enumerate(chunks, 1):
            end = seconds if index == len(chunks) else elapsed + seconds * len(chunk) / total
            file.write(f"{index}\n{timestamp(elapsed)} --> {timestamp(end)}\n{wrap(chunk)}\n\n")
            elapsed = end


def render(work: Path, target: Path, mode: str, pro: bool,
           music_enabled: bool, speech: Path | None, seconds: float,
           *, stock_video: Path | None = None,
           background_only: bool = False, images_only: bool = False) -> None:
    images = local_media(ASSETS / "images", {".png", ".jpg", ".jpeg", ".webp"})
    videos = local_media(ASSETS / "videos", {".mp4", ".mov", ".mkv"})
    visuals = [] if background_only else (
        ([stock_video] if stock_video else videos)
        if mode == "stok_video" and (stock_video or videos) and not images_only else images
    )
    if not visuals:
        print("No local visuals found; using a generated background.", file=sys.stderr)
    music = local_media(ASSETS / "music", {".mp3", ".wav", ".m4a", ".aac", ".ogg"}) if music_enabled else []
    if music_enabled and not music:
        print("No local music found; generating ambient music.", file=sys.stderr)

    cmd = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y"]
    segment = seconds / len(visuals) if visuals else seconds
    for visual in visuals:
        if visual in videos or visual == stock_video:
            cmd += ["-stream_loop", "-1"]
        else:
            cmd += ["-loop", "1", "-framerate", str(FPS)]
        cmd += ["-protocol_whitelist", "file,pipe", "-t", str(segment), "-i", str(visual)]
    if not visuals:
        cmd += ["-f", "lavfi", "-t", str(seconds), "-i",
                f"gradients=s=360x640:r={FPS}:c0=0x172b4d:c1=0x502e68:speed=0.05"]
    visual_count = max(1, len(visuals))
    if speech:
        cmd += ["-protocol_whitelist", "file,pipe", "-i", str(speech)]
    else:
        cmd += ["-f", "lavfi", "-t", str(seconds), "-i", "anullsrc=r=44100:cl=stereo"]
    if music:
        cmd += ["-stream_loop", "-1", "-protocol_whitelist", "file,pipe", "-i", str(music[0])]
    elif music_enabled:
        cmd += ["-f", "lavfi", "-t", str(seconds), "-i",
                "aevalsrc=0.18*(sin(2*PI*220*t)+sin(2*PI*277.18*t)+sin(2*PI*329.63*t))*(0.6+0.4*sin(2*PI*0.08*t)):s=44100"]

    filters = []
    for index in range(visual_count):
        base = (
            f"[{index}:v]scale={WIDTH}:{HEIGHT}:force_original_aspect_ratio=increase,"
            f"crop={WIDTH}:{HEIGHT},setsar=1,fps={FPS},format=yuv420p"
        )
        if visuals and visuals[index] in images:
            base += (f",zoompan=z='min(zoom+0.0007,1.15)':x='iw/2-iw/zoom/2':"
                     f"y='ih/2-ih/zoom/2':d=1:s={WIDTH}x{HEIGHT}:fps={FPS}")
        filters.append(base + f",setpts=PTS-STARTPTS[v{index}]")
    if visual_count > 1:
        filters.append("".join(f"[v{i}]" for i in range(visual_count)) +
                       f"concat=n={visual_count}:v=1:a=0[background]")
        background = "background"
    else:
        background = "v0"
    style = "FontName=DejaVu Sans,FontSize=20,PrimaryColour=&H0000FFFF,OutlineColour=&H00000000,BorderStyle=1,Outline=2,Alignment=10"
    video_filter = f"[{background}]subtitles=captions.srt:force_style='{style}'"
    if not pro:
        video_filter += ",drawtext=text='Shorts Studio AI':fontcolor=white@0.8:fontsize=36:x=w-tw-35:y=h-th-50"
    filters.append(video_filter + "[video]")
    if music_enabled:
        filters.append(f"[{visual_count + 1}:a]volume=0.12[music]")
        filters.append(f"[{visual_count}:a][music]amix=inputs=2:duration=first:dropout_transition=2[audio]")
        audio = "[audio]"
    else:
        audio = f"{visual_count}:a:0"
    cmd += ["-filter_complex", ";".join(filters), "-map", "[video]", "-map", audio,
            "-t", str(seconds), "-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
            "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k",
            "-movflags", "+faststart", str(target)]
    try:
        run(cmd, cwd=work, timeout=1200)
    except subprocess.CalledProcessError:
        if music_enabled:
            print("Media render failed; retrying without background music.", file=sys.stderr)
            render(work, target, mode, pro, False, speech, seconds,
                   stock_video=stock_video, background_only=background_only, images_only=images_only)
        elif visuals and stock_video:
            print("Downloaded stock video failed; trying local visuals.", file=sys.stderr)
            render(work, target, mode, pro, False, speech, seconds)
        elif visuals and visuals == videos and images:
            print("Videos could not be rendered; retrying with local images.", file=sys.stderr)
            render(work, target, mode, pro, False, speech, seconds, images_only=True)
        elif visuals:
            print("Visuals could not be rendered; retrying with a generated background.", file=sys.stderr)
            render(work, target, mode, pro, False, speech, seconds, background_only=True)
        else:
            raise


def main() -> int:
    if not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        print("ffmpeg and ffprobe are required.", file=sys.stderr)
        return 1
    title = clean_title(os.environ.get("KONU_BASLIGI", ""))
    mode = os.environ.get("VIDEO_MODU", "yerel_gorseller")
    if mode not in {"stok_video", "yerel_gorseller"}:
        print("Unsupported VIDEO_MODU.", file=sys.stderr)
        return 1
    voice = os.environ.get("SES_SECIMI", "Emel")
    if voice not in {"Emel", "Ahmet"}:
        print("Unsupported SES_SECIMI.", file=sys.stderr)
        return 1
    OUTPUT.mkdir(parents=True, exist_ok=True)
    work = OUTPUT / f".engine-{uuid.uuid4().hex}"
    work.mkdir(mode=0o700)
    target = OUTPUT / "shorts_final.mp4"
    try:
        script = create_script(title)
        speech, seconds, boundaries = narration(script, voice, work)
        make_subtitles(script, seconds, work / "captions.srt", boundaries)
        stock = pexels_video(title, work) if mode == "stok_video" else None
        # Publish only a successfully rendered file; never leave a partial output.
        render(work, work / "final.mp4", mode, flag(os.environ.get("IS_PRO", "false")),
               flag(os.environ.get("ARKA_PLAN_MUZIGI", "false")), speech, seconds,
               stock_video=stock)
        (work / "final.mp4").replace(target)
        print(f"Video created: {target}")
        return 0
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f"Video generation failed: {exc}", file=sys.stderr)
        if isinstance(exc, subprocess.CalledProcessError) and exc.stderr:
            print(exc.stderr.decode("utf-8", errors="replace")[-2000:], file=sys.stderr)
        return 1
    finally:
        shutil.rmtree(work)


if __name__ == "__main__":
    sys.exit(main())
