#!/usr/bin/env python3
"""Generate a vertical Turkish Shorts video using optional online services."""

from __future__ import annotations

import asyncio
import json
import math
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
from pathlib import Path
from typing import Any

import requests
from PIL import Image, ImageDraw, ImageFont, ImageOps

ROOT = Path(__file__).resolve().parent
ASSETS = ROOT / "assets"
IMAGES = ASSETS / "images"
MUSIC = ASSETS / "music"
OUTPUT = ROOT / "output" / "shorts_final.mp4"
WIDTH, HEIGHT, FPS = 1080, 1920, 24
VOICE_MAP = {
    "emel": "tr-TR-EmelNeural",
    "ahmet": "tr-TR-AhmetNeural",
}


def run(command: list[str], *, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(command, check=check, text=True, capture_output=True)


def ensure_assets() -> None:
    IMAGES.mkdir(parents=True, exist_ok=True)
    MUSIC.mkdir(parents=True, exist_ok=True)
    if not any(IMAGES.glob("*.jpg")) and not any(IMAGES.glob("*.png")):
        palettes = [("#071b33", "#15b8a6"), ("#30114d", "#f0a04b"), ("#10283f", "#4868e8")]
        for index, (top, bottom) in enumerate(palettes, start=1):
            image = Image.new("RGB", (720, 1280))
            draw = ImageDraw.Draw(image)
            a = tuple(int(top[i : i + 2], 16) for i in (1, 3, 5))
            b = tuple(int(bottom[i : i + 2], 16) for i in (1, 3, 5))
            for y in range(image.height):
                ratio = y / max(1, image.height - 1)
                color = tuple(int(a[c] * (1 - ratio) + b[c] * ratio) for c in range(3))
                draw.line((0, y, image.width, y), fill=color)
            draw.ellipse((390, 160, 900, 670), fill=(45, 70, 105), outline=(245, 248, 255), width=4)
            image.save(IMAGES / f"sample_{index}.jpg", quality=88)
    if not any(MUSIC.glob("*.mp3")) and not any(MUSIC.glob("*.wav")):
        ffmpeg = shutil.which("ffmpeg")
        if ffmpeg:
            run(
                [
                    ffmpeg, "-y", "-f", "lavfi", "-i",
                    "sine=frequency=110:sample_rate=44100:duration=60",
                    "-af", "volume=0.025,lowpass=f=500", "-codec:a", "libmp3lame",
                    "-q:a", "8", str(MUSIC / "ambient.mp3"),
                ],
                check=False,
            )


def _request_script(topic: str) -> dict[str, Any] | None:
    prompt = (
        "Türkçe, merak uyandıran 45-55 saniyelik bir YouTube Shorts anlatısı yaz. "
        "Sadece JSON döndür: {\"script\":\"...\","
        "\"scenes\":[{\"text\":\"sahne özeti\",\"keywords\":\"English visual keywords\"}]}. "
        "Senaryo konuşma dilinde ve güvenli olsun. Konu: " + topic
    )
    groq_key = os.getenv("GROQ_API_KEY")
    gemini_key = os.getenv("GEMINI_API_KEY")
    try:
        if groq_key:
            response = requests.post(
                "https://api.groq.com/openai/v1/chat/completions",
                headers={"Authorization": f"Bearer {groq_key}"},
                json={
                    "model": os.getenv("GROQ_MODEL", "llama-3.3-70b-versatile"),
                    "messages": [{"role": "user", "content": prompt}],
                    "temperature": 0.8,
                },
                timeout=45,
            )
            response.raise_for_status()
            content = response.json()["choices"][0]["message"]["content"]
        elif gemini_key:
            response = requests.post(
                "https://generativelanguage.googleapis.com/v1beta/models/"
                "gemini-1.5-flash:generateContent",
                params={"key": gemini_key},
                json={"contents": [{"parts": [{"text": prompt}]}]},
                timeout=45,
            )
            response.raise_for_status()
            content = response.json()["candidates"][0]["content"]["parts"][0]["text"]
        else:
            return None
        content = re.sub(r"^```(?:json)?\s*|\s*```$", "", content.strip(), flags=re.I)
        parsed = json.loads(content)
        if not isinstance(parsed.get("script"), str) or not parsed["script"].strip():
            return None
        return parsed
    except (requests.RequestException, KeyError, ValueError, TypeError) as error:
        print(f"Script API unavailable; using entered text instead: {error}", file=sys.stderr)
        return None


def make_script(topic: str) -> tuple[str, list[dict[str, str]]]:
    response = _request_script(topic)
    if response:
        scenes = response.get("scenes", [])
        valid = [
            {"text": str(scene.get("text", "")), "keywords": str(scene.get("keywords", ""))}
            for scene in scenes if isinstance(scene, dict)
        ]
        return response["script"].strip(), valid
    words = topic.strip().split()
    if len(words) < 15:
        topic = (topic.strip().rstrip(".!?") + ". ") * max(1, math.ceil(90 / max(1, len(words))))
    sentences = re.split(r"(?<=[.!?])\s+", topic.strip())
    sentences = [sentence for sentence in sentences if sentence.strip()]
    group_size = max(1, math.ceil(len(sentences) / 6))
    scenes = [
        {
            "text": " ".join(sentences[index : index + group_size]),
            "keywords": " ".join(sentences[index : index + group_size])[:90] + ", cinematic illustration",
        }
        for index in range(0, len(sentences), group_size)
    ]
    return topic.strip(), scenes or [{"text": topic, "keywords": "abstract colorful background"}]


async def _edge_tts(script: str, voice: str, audio_path: Path) -> list[dict[str, Any]]:
    import edge_tts

    communicator = edge_tts.Communicate(script, voice)
    boundaries: list[dict[str, Any]] = []
    with audio_path.open("wb") as audio_file:
        async for chunk in communicator.stream():
            if chunk["type"] == "audio":
                audio_file.write(chunk["data"])
            elif chunk["type"] == "WordBoundary":
                boundaries.append(
                    {
                        "text": chunk["text"],
                        "start": chunk["offset"] / 10_000_000,
                        "duration": chunk["duration"] / 10_000_000,
                    }
                )
    return boundaries


def create_voice(script: str, voice: str, audio_path: Path) -> list[dict[str, Any]]:
    try:
        import edge_tts  # noqa: F401

        boundaries = asyncio.run(_edge_tts(script, voice, audio_path))
        if audio_path.stat().st_size:
            return boundaries
    except Exception as error:  # Network TTS is optional; the local fallback keeps CI usable.
        print(f"edge-tts unavailable; trying a local speech engine: {error}", file=sys.stderr)
    espeak = shutil.which("espeak-ng") or shutil.which("espeak")
    if espeak:
        wav_path = audio_path.with_suffix(".wav")
        run([espeak, "-v", "tr", "-s", "150", "-w", str(wav_path), script], check=False)
        if wav_path.exists() and wav_path.stat().st_size:
            run(
                ["ffmpeg", "-y", "-i", str(wav_path), "-codec:a", "libmp3lame", str(audio_path)],
                check=False,
            )
            wav_path.unlink(missing_ok=True)
    if not audio_path.exists() or audio_path.stat().st_size == 0:
        raise RuntimeError("Speech generation failed. Install edge-tts with internet or espeak-ng.")
    return []


def audio_duration(path: Path) -> float:
    result = run(
        ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "default=nw=1:nk=1", str(path)]
    )
    return max(1.0, float(result.stdout.strip()))


def _font(size: int, bold: bool = True) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    candidates = [
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/liberation2/LiberationSans-Bold.ttf",
    ]
    for candidate in candidates:
        if Path(candidate).exists():
            return ImageFont.truetype(candidate, size)
    return ImageFont.load_default()


def make_backgrounds(scenes: list[dict[str, str]], mode: str, work: Path) -> list[Path]:
    pictures = sorted([*IMAGES.glob("*.jpg"), *IMAGES.glob("*.png")])
    if not pictures:
        ensure_assets()
        pictures = sorted([*IMAGES.glob("*.jpg"), *IMAGES.glob("*.png")])
    outputs: list[Path] = []
    for index, scene in enumerate(scenes):
        source = pictures[index % len(pictures)]
        image = Image.open(source).convert("RGB")
        image = ImageOps.fit(image, (WIDTH, HEIGHT), method=Image.Resampling.LANCZOS)
        # A soft scene label makes generated fallback visuals feel intentional.
        draw = ImageDraw.Draw(image, "RGBA")
        draw.rectangle((0, HEIGHT - 400, WIDTH, HEIGHT), fill=(0, 0, 0, 62))
        label = scene["text"][:75]
        draw.text((64, HEIGHT - 330), textwrap.fill(label, 22), font=_font(42), fill=(255, 255, 255, 220))
        image_path = work / f"background_{index:03d}.jpg"
        image.save(image_path, quality=90)
        outputs.append(image_path)
    return outputs


def get_stock_video() -> Path | None:
    key = os.getenv("PEXELS_API_KEY")
    if not key:
        return None
    try:
        response = requests.get(
            "https://api.pexels.com/videos/search",
            headers={"Authorization": key},
            params={"query": "abstract nature cinematic", "orientation": "portrait", "per_page": 1},
            timeout=30,
        )
        response.raise_for_status()
        videos = response.json().get("videos", [])
        files = videos[0].get("video_files", []) if videos else []
        candidates = sorted(
            (item for item in files if item.get("link") and item.get("width", 0) <= 1920),
            key=lambda item: abs(item.get("height", HEIGHT) - HEIGHT),
        )
        if not candidates:
            return None
        path = ROOT / "output" / "pexels_background.mp4"
        with requests.get(candidates[0]["link"], stream=True, timeout=60) as download:
            download.raise_for_status()
            with path.open("wb") as out:
                for block in download.iter_content(1024 * 256):
                    if block:
                        out.write(block)
        return path
    except (requests.RequestException, IndexError, KeyError, OSError, ValueError) as error:
        print(f"Pexels unavailable; using local animated backgrounds: {error}", file=sys.stderr)
        return None


def make_ass(boundaries: list[dict[str, Any]], script: str, duration: float, output: Path) -> None:
    words = boundaries
    if not words:
        tokens = re.findall(r"\S+", script)
        if not tokens:
            tokens = [script]
        weights = [max(1, len(re.sub(r"\W", "", word))) for word in tokens]
        total = sum(weights)
        cursor = 0.0
        words = []
        for word, weight in zip(tokens, weights):
            span = max(0.08, duration * weight / total)
            words.append({"text": word, "start": cursor, "duration": span})
            cursor += span
    def stamp(seconds: float) -> str:
        centiseconds = max(0, int(seconds * 100))
        return f"{centiseconds // 360000:01d}:{(centiseconds // 6000) % 60:02d}:{(centiseconds // 100) % 60:02d}.{centiseconds % 100:02d}"
    header = """[Script Info]
ScriptType: v4.00+
PlayResX: 1080
PlayResY: 1920
WrapStyle: 2
[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,DejaVu Sans,72,&H00FFFFFF,&H0000FFFF,&HCC000000,&H66000000,-1,0,0,0,100,100,0,0,1,6,3,5,72,72,0,1
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
    lines = [header]
    for offset in range(0, len(words), 5):
        group = words[offset : offset + 5]
        start = float(group[0]["start"])
        end = min(duration, max(start + 0.2, float(group[-1]["start"]) + float(group[-1]["duration"])))
        tokens = []
        for item in group:
            length = max(1, round(float(item["duration"]) * 100))
            safe = str(item["text"]).replace("{", "(").replace("}", ")")
            tokens.append(f"{{\\k{length}}}{safe}")
        lines.append(
            f"Dialogue: 0,{stamp(start)},{stamp(end)},Default,,0,0,0,,"
            + " ".join(tokens)
            + "\n"
        )
    output.write_text("".join(lines), encoding="utf-8")


def make_video(
    script: str,
    scenes: list[dict[str, str]],
    boundaries: list[dict[str, Any]],
    audio: Path,
    mode: str,
    is_pro: bool,
    background_music: bool,
) -> None:
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    duration = audio_duration(audio)
    with tempfile.TemporaryDirectory(prefix="shorts-") as temp_dir:
        work = Path(temp_dir)
        subtitles = work / "captions.ass"
        make_ass(boundaries, script, duration, subtitles)
        stock = get_stock_video() if mode == "stok_video" else None
        if stock:
            video_args = [
                "-stream_loop", "-1", "-i", str(stock), "-i", str(audio),
                "-vf",
                f"scale={WIDTH}:{HEIGHT}:force_original_aspect_ratio=increase,crop={WIDTH}:{HEIGHT},"
                f"subtitles={subtitles}:fontsdir=/usr/share/fonts/truetype/dejavu",
                "-map", "0:v:0", "-map", "1:a:0", "-t", f"{duration:.3f}",
                "-r", str(FPS),
            ]
        else:
            backgrounds = make_backgrounds(scenes, mode, work)
            per_scene = duration / max(1, len(backgrounds))
            clips = []
            for index, image in enumerate(backgrounds):
                clip = work / f"clip_{index:03d}.mp4"
                run(
                    [
                        "ffmpeg", "-y", "-loop", "1", "-i", str(image), "-t", f"{per_scene:.3f}",
                        "-vf",
                        f"scale={WIDTH * 2}:{HEIGHT * 2},zoompan=z='min(zoom+0.0007,1.12)':"
                        f"x='iw/2-(iw/zoom/2)':y='ih/2-(ih/zoom/2)':d=1:s={WIDTH}x{HEIGHT}:fps={FPS},"
                        f"format=yuv420p",
                        "-an", "-r", str(FPS), "-c:v", "libx264", "-preset", "veryfast",
                        "-pix_fmt", "yuv420p", str(clip),
                    ]
                )
                clips.append(clip)
            concat_list = work / "concat.txt"
            concat_list.write_text("".join(f"file '{clip.as_posix()}'\n" for clip in clips), encoding="utf-8")
            silent = work / "silent.mp4"
            run(["ffmpeg", "-y", "-f", "concat", "-safe", "0", "-i", str(concat_list), "-c", "copy", str(silent)])
            video_args = [
                "-i", str(silent), "-i", str(audio),
                "-vf", f"subtitles={subtitles}:fontsdir=/usr/share/fonts/truetype/dejavu",
                "-map", "0:v:0", "-map", "1:a:0", "-t", f"{duration:.3f}", "-r", str(FPS),
            ]
        brand_filter = ""
        if not is_pro:
            brand_filter = (
                "drawtext=text='Shorts Studio':fontfile=/usr/share/fonts/truetype/dejavu/"
                "DejaVuSans.ttf:fontsize=30:fontcolor=white@0.60:"
                "box=1:boxcolor=black@0.18:boxborderw=12:x=w-tw-36:y=h-th-42,"
            )
            video_args[video_args.index("-vf") + 1] = brand_filter + video_args[video_args.index("-vf") + 1]
        output_args = [
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "21",
            "-c:a", "aac", "-b:a", "192k", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
        ]
        if background_music:
            music = next(iter([*MUSIC.glob("*.mp3"), *MUSIC.glob("*.wav")]), None)
            if music:
                vf_index = video_args.index("-vf")
                video_args[vf_index:vf_index] = [
                    "-stream_loop", "-1", "-i", str(music),
                ]
                vf_index = video_args.index("-vf")
                video_args[vf_index:vf_index] = [
                    "-filter_complex", "[2:a]volume=0.12[m];[1:a][m]amix=inputs=2:duration=first[a]",
                ]
                audio_map = video_args.index("1:a:0")
                video_args[audio_map] = "[a]"
        run(["ffmpeg", "-y", *video_args, *output_args, str(OUTPUT)])
        if stock:
            stock.unlink(missing_ok=True)


def main() -> None:
    topic = os.getenv("KONU_BASLIGI", "Uzayda sessizce büyüyen gizemli bir keşif")
    mode = os.getenv("VIDEO_MODU", "stok_video")
    voice_key = os.getenv("SES_SECIMI", "emel").lower()
    is_pro = os.getenv("IS_PRO", "false").strip().lower() == "true"
    music = os.getenv("ARKA_PLAN_MUZIGI", "true").strip().lower() == "true"
    if not topic.strip():
        raise ValueError("KONU_BASLIGI cannot be empty.")
    if mode not in {"stok_video", "yerel_gorseller"}:
        raise ValueError("VIDEO_MODU must be stok_video or yerel_gorseller.")
    ensure_assets()
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    script, scenes = make_script(topic)
    audio_path = OUTPUT.parent / "narration.mp3"
    voice = VOICE_MAP.get(voice_key, VOICE_MAP["emel"])
    boundaries = create_voice(script, voice, audio_path)
    make_video(script, scenes, boundaries, audio_path, mode, is_pro, music)
    audio_path.unlink(missing_ok=True)
    print(f"Video created: {OUTPUT}")


if __name__ == "__main__":
    main()
