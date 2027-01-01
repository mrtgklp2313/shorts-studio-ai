#!/usr/bin/env python3
"""Generate a 9:16 Turkish Shorts video.

Usage: generate_video.py [script|media|render|all]

The stages share state through output/work_<job_id>/ so that the workflow can run
them as separate steps and the app can report real progress. Every online service
except speech synthesis has an offline fallback.
"""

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
import time
import wave
from io import BytesIO
from pathlib import Path
from typing import Any
from urllib.parse import quote

import numpy as np
import requests
from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageOps

OUTPUT_DIR = Path(__file__).resolve().parent.parent / "output"
WIDTH, HEIGHT, FPS = 1080, 1920, 24
VOICES = ("tr-TR-EmelNeural", "tr-TR-AhmetNeural")
MODES = ("stok_video", "cizgi_film")
GEMINI_MODELS = ("gemini-2.5-flash", "gemini-2.0-flash")
SCENE_COUNT = 5
MUSIC_VOLUME = 0.15
MAX_DOWNLOAD_BYTES = 150 * 1024 * 1024
FONTS = (
    "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
    "/usr/share/fonts/truetype/liberation2/LiberationSans-Bold.ttf",
)
# Turkish word stems -> English search terms, used only when Gemini is unavailable.
KEYWORD_HINTS = {
    "ahtapot": "octopus", "deniz": "ocean", "okyanus": "ocean", "balık": "fish",
    "köpekbalığı": "shark", "uzay": "space", "gezegen": "planet", "yıldız": "stars",
    "ay": "moon", "güneş": "sun", "dünya": "earth", "mars": "mars planet",
    "hayvan": "animals", "kedi": "cat", "köpek": "dog", "kuş": "birds",
    "orman": "forest", "doğa": "nature", "dağ": "mountains", "yağmur": "rain",
    "kalp": "heart", "kalb": "heart", "beyin": "brain", "beyn": "brain", "insan": "people",
    "tarih": "ancient history", "piramit": "pyramid", "teknoloji": "technology",
    "robot": "robot", "yapay": "artificial intelligence", "şehir": "city",
    "para": "money", "yemek": "food", "spor": "sport", "bilim": "science",
    "görünmez": "mystery silhouette",
}
GENERIC_KEYWORDS = (
    "cinematic nature", "night sky stars", "ocean waves", "city lights", "abstract particles",
)


def run(command: list[str]) -> str:
    return subprocess.run(command, check=True, text=True, capture_output=True).stdout


def clean_text(text: str) -> str:
    return re.sub(r"\s+", " ", re.sub(r"[*_#`<>\[\]{}|]+", " ", text)).strip()


def split_sentences(text: str) -> list[str]:
    parts = re.split(r"(?<=[.!?…])\s+|\n+", text)
    sentences = []
    for part in map(clean_text, parts):
        if re.search(r"\w", part):
            sentences.append(part if part[-1] in ".!?…" else part + ".")
    return sentences


def fallback_keywords(topic: str) -> list[str]:
    keywords: list[str] = []
    for word in re.findall(r"\w+", topic.replace("İ", "i").lower()):
        for stem, english in KEYWORD_HINTS.items():
            # Short stems must match exactly ("ay" is not "ayakkabı").
            matches = word == stem if len(stem) <= 3 else word.startswith(stem)
            if matches and english not in keywords:
                keywords.append(english)
    for generic in GENERIC_KEYWORDS:
        if len(keywords) >= SCENE_COUNT:
            break
        keywords.append(generic)
    return keywords[:SCENE_COUNT]


def fallback_script(topic: str) -> tuple[list[str], list[str]]:
    sentences = split_sentences(topic) or ["Bugün ilginç bir konuya bakıyoruz."]
    if sum(len(sentence.split()) for sentence in sentences) < 30:
        sentences = [
            "Bunu hiç merak ettin mi?",
            *sentences,
            "Sen ne düşünüyorsun?",
            "Yorumlara yaz ve daha fazlası için takipte kal.",
        ]
    return sentences, fallback_keywords(topic)


def parse_gemini(content: str) -> tuple[list[str], list[str]]:
    content = re.sub(r"^```(?:json)?\s*|\s*```$", "", content.strip(), flags=re.I)
    data = json.loads(content)
    sentences = split_sentences(str(data["script"]))
    prompts = data["prompts"]
    if not isinstance(prompts, list):
        raise ValueError("prompts must be a list")
    keywords = [clean_text(str(item)) for item in prompts if clean_text(str(item))]
    if not sentences or len(keywords) < 4:
        raise ValueError("incomplete script")
    return sentences, keywords[:SCENE_COUNT]


def make_script(topic: str) -> tuple[list[str], list[str]]:
    key = os.getenv("GEMINI_API_KEY", "").strip()
    if not key:
        return fallback_script(topic)
    prompt = (
        "35-45 saniyelik (80-100 kelime), vurucu bir Türkçe YouTube Shorts anlatım metni yaz. "
        "Ayrıca sahneler için 5 kısa İngilizce görsel arama ifadesi ver. Sadece şu JSON'u döndür: "
        '{"script":"...","prompts":["...","..."]}. Güvenli içerik olsun. Konu: ' + topic
    )
    for model in GEMINI_MODELS:
        try:
            response = requests.post(
                f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent",
                headers={"x-goog-api-key": key},
                json={
                    "contents": [{"parts": [{"text": prompt}]}],
                    "generationConfig": {"responseMimeType": "application/json"},
                },
                timeout=60,
            )
            response.raise_for_status()
            return parse_gemini(response.json()["candidates"][0]["content"]["parts"][0]["text"])
        except Exception as error:  # Any API or format problem must fall back.
            print(f"{model} failed ({type(error).__name__})", file=sys.stderr)
    return fallback_script(topic)


async def edge_speech(text: str, voice: str, path: Path) -> list[dict[str, Any]]:
    import edge_tts

    timings: list[dict[str, Any]] = []
    communicate = edge_tts.Communicate(text, voice, boundary="SentenceBoundary")
    with path.open("wb") as audio:
        async for chunk in communicate.stream():
            if chunk["type"] == "audio":
                audio.write(chunk["data"])
            elif chunk["type"] == "SentenceBoundary":
                start = chunk["offset"] / 10_000_000
                timings.append(
                    {"text": chunk["text"], "start": start, "end": start + chunk["duration"] / 10_000_000}
                )
    return timings


def estimate_timings(sentences: list[str], duration: float) -> list[dict[str, Any]]:
    total = sum(len(sentence) for sentence in sentences)
    timings, cursor = [], 0.0
    for sentence in sentences:
        end = cursor + duration * len(sentence) / total
        timings.append({"text": sentence, "start": cursor, "end": end})
        cursor = end
    return timings


def audio_duration(path: Path) -> float:
    return float(
        run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "default=nw=1:nk=1", str(path)])
    )


def make_voice(sentences: list[str], voice: str, path: Path) -> list[dict[str, Any]]:
    text = " ".join(sentences)
    for attempt in range(3):
        try:
            timings = asyncio.run(edge_speech(text, voice, path))
            if path.stat().st_size:
                return timings or estimate_timings(sentences, audio_duration(path))
        except Exception as error:
            print(f"edge-tts attempt {attempt + 1} failed: {type(error).__name__}", file=sys.stderr)
            time.sleep(2 * attempt)
    espeak = shutil.which("espeak-ng")
    if not espeak:
        raise RuntimeError("Speech generation failed: edge-tts unreachable and espeak-ng not installed.")
    wav_path = path.with_suffix(".wav")
    run([espeak, "-v", "tr", "-s", "150", "-w", str(wav_path), text])
    run(["ffmpeg", "-y", "-i", str(wav_path), "-codec:a", "libmp3lame", str(path)])
    wav_path.unlink()
    return estimate_timings(sentences, audio_duration(path))


def download(url: str, path: Path) -> None:
    with requests.get(url, stream=True, timeout=60) as response:
        response.raise_for_status()
        size = 0
        with path.open("wb") as out:
            for block in response.iter_content(1024 * 256):
                size += len(block)
                if size > MAX_DOWNLOAD_BYTES:
                    raise ValueError("download too large")
                out.write(block)


def pick_pixabay_video(hits: list[dict[str, Any]], used: set[str]) -> str | None:
    """Prefer vertical files, then the height closest to 1920."""
    candidates = []
    for rank, hit in enumerate(hits):
        for size in ("medium", "large"):
            item = hit.get("videos", {}).get(size, {})
            url = item.get("url")
            if url and url not in used:
                width, height = item.get("width", 0), item.get("height", 0)
                candidates.append((height <= width, abs(height - HEIGHT), rank, url))
    return min(candidates)[3] if candidates else None


def stock_clip(query: str, used: set[str], path: Path) -> bool:
    key = os.getenv("PIXABAY_API_KEY", "").strip()
    if not key:
        return False
    try:
        response = requests.get(
            "https://pixabay.com/api/videos/",
            params={"key": key, "q": query[:100], "per_page": 5},
            timeout=30,
        )
        response.raise_for_status()
        url = pick_pixabay_video(response.json().get("hits", []), used)
        if not url:
            return False
        download(url, path)
        used.add(url)
        return True
    except Exception as error:  # Never print the exception text: it contains the API key.
        print(f"Pixabay unavailable ({type(error).__name__})", file=sys.stderr)
        return False


def cartoon_frame(prompt: str, seed: int, path: Path) -> bool:
    url = "https://image.pollinations.ai/prompt/" + quote(
        f"{prompt}, vibrant cartoon illustration, colorful, no text", safe=""
    )
    for attempt in range(2):
        try:
            response = requests.get(
                url, params={"width": WIDTH, "height": HEIGHT, "nologo": "true", "seed": seed}, timeout=90
            )
            response.raise_for_status()
            Image.open(BytesIO(response.content)).convert("RGB").save(path, quality=92)
            return True
        except Exception as error:
            print(f"Pollinations unavailable ({type(error).__name__})", file=sys.stderr)
            if attempt == 0:
                time.sleep(10)
    return False


def gradient_art(index: int, colorful: bool, path: Path) -> None:
    palettes = (
        [((255, 94, 98), (86, 54, 196)), ((0, 198, 167), (42, 72, 190)), ((255, 175, 64), (180, 45, 130)),
         ((66, 186, 255), (130, 60, 200)), ((250, 80, 150), (40, 150, 170))]
        if colorful
        else [((12, 24, 52), (40, 12, 64)), ((8, 42, 52), (14, 18, 40)), ((44, 16, 48), (10, 16, 34)),
              ((16, 30, 66), (6, 40, 44)), ((34, 20, 60), (8, 12, 28))]
    )
    top, bottom = (np.array(color, dtype=np.float32) for color in palettes[index % len(palettes)])
    ratio = np.linspace(0, 1, HEIGHT // 4, dtype=np.float32)[:, None, None]
    pixels = np.repeat(top * (1 - ratio) + bottom * ratio, WIDTH // 4, axis=1)
    image = Image.fromarray(pixels.astype(np.uint8))
    glow = Image.new("RGBA", image.size)
    draw = ImageDraw.Draw(glow)
    rng = random.Random(index)
    for _ in range(9 if colorful else 5):
        x, y, radius = rng.randrange(image.width), rng.randrange(image.height), rng.randrange(25, 80)
        color = tuple(rng.randrange(90, 256) for _ in range(3))
        draw.ellipse((x - radius, y - radius, x + radius, y + radius), fill=(*color, 120 if colorful else 55))
    image.paste(glow, (0, 0), glow)
    image = image.filter(ImageFilter.GaussianBlur(3 if colorful else 14))
    image.resize((WIDTH, HEIGHT), Image.Resampling.BICUBIC).save(path, quality=92)


def make_scenes(keywords: list[str], mode: str, duration: float, work: Path) -> list[dict[str, str]]:
    scenes, used = [], set()
    per_scene = duration / len(keywords)
    for index, keyword in enumerate(keywords):
        image = work / f"scene_{index}.jpg"
        if mode == "stok_video":
            source, clip = work / f"source_{index}.mp4", work / f"scene_{index}.mp4"
            if stock_clip(keyword, used, source):
                try:
                    run(
                        ["ffmpeg", "-y", "-stream_loop", "-1", "-i", str(source), "-t", f"{per_scene + 0.5:.3f}",
                         "-vf", f"scale={WIDTH}:{HEIGHT}:force_original_aspect_ratio=increase,"
                         f"crop={WIDTH}:{HEIGHT},setsar=1,fps={FPS}",
                         "-an", "-c:v", "libx264", "-preset", "veryfast", "-crf", "20",
                         "-pix_fmt", "yuv420p", str(clip)]
                    )
                    source.unlink()
                    scenes.append({"type": "video", "path": str(clip)})
                    continue
                except subprocess.CalledProcessError:
                    print("Unreadable stock clip; using a gradient", file=sys.stderr)
            gradient_art(index, False, image)
        elif not cartoon_frame(keyword, index + 1, image):
            gradient_art(index, True, image)
        scenes.append({"type": "image", "path": str(image)})
    return scenes


def ken_burns(image: Image.Image, progress: float, index: int) -> Image.Image:
    """Smooth zoom (in or out, alternating) with a slight pan."""
    zoom = 1.04 + 0.14 * (progress if index % 2 == 0 else 1 - progress)
    width, height = image.width / zoom, image.height / zoom
    pan = progress if index % 4 < 2 else 1 - progress
    left, top = (image.width - width) * pan, (image.height - height) / 2
    return image.resize((WIDTH, HEIGHT), Image.Resampling.BILINEAR, box=(left, top, left + width, top + height))


def subtitle_chunks(timings: list[dict[str, Any]], size: int = 4) -> list[dict[str, Any]]:
    chunks = []
    for sentence in timings:
        words = sentence["text"].split()
        total = sum(len(word) for word in words)
        cursor = sentence["start"]
        for offset in range(0, len(words), size):
            group = words[offset : offset + size]
            end = cursor + (sentence["end"] - sentence["start"]) * sum(map(len, group)) / total
            chunks.append({"text": " ".join(group), "start": cursor, "end": end})
            cursor = end
    return chunks


def load_font(size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    for candidate in FONTS:
        if Path(candidate).exists():
            return ImageFont.truetype(candidate, size)
    return ImageFont.load_default(size)


def subtitle_overlay(text: str) -> Image.Image:
    size = 82
    while True:
        font = load_font(size)
        lines: list[str] = []
        for word in text.split():
            candidate = f"{lines[-1]} {word}" if lines else word
            if lines and font.getlength(candidate) <= WIDTH - 160:
                lines[-1] = candidate
            else:
                lines.append(word)
        # Shrink until even a single very long word fits.
        if size <= 30 or max(font.getlength(line) for line in lines) <= WIDTH - 100:
            break
        size -= 6
    line_height = int(size * 1.3)
    overlay = Image.new("RGBA", (WIDTH, line_height * len(lines) + 24))
    draw = ImageDraw.Draw(overlay)
    for row, line in enumerate(lines):
        draw.text(
            (WIDTH / 2, 12 + line_height * row + line_height / 2), line, font=font, anchor="mm",
            fill="white", stroke_width=max(3, size // 12), stroke_fill="black",
        )
    return overlay


def ambient_music(duration: float, path: Path, rate: int = 44100) -> None:
    """Soft synth pad: slow Am-F-C-G chords with faded edges."""
    chords = ((220.0, 261.63, 329.63), (174.61, 220.0, 261.63), (196.0, 261.63, 329.63), (196.0, 246.94, 293.66))
    length = 4 * rate
    seconds = np.arange(length) / rate
    envelope = np.minimum(1, np.minimum(seconds, seconds[::-1]) / 1.2)
    blocks = []
    for index in range(math.ceil(duration / 4)):
        tone = sum(
            np.sin(2 * np.pi * f * seconds) + 0.4 * np.sin(2 * np.pi * f * 0.501 * seconds)
            for f in chords[index % len(chords)]
        )
        blocks.append(tone * envelope)
    samples = np.concatenate(blocks)
    samples = (samples / np.abs(samples).max() * 0.8 * 32767).astype(np.int16)
    with wave.open(str(path), "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(rate)
        out.writeframes(samples.tobytes())


def mix_audio(voice: Path, music: bool, duration: float, work: Path) -> Path:
    mixed = work / "audio.m4a"
    command = ["ffmpeg", "-y", "-i", str(voice)]
    if music:
        music_path = work / "ambient.wav"
        ambient_music(duration, music_path)
        command += [
            "-i", str(music_path), "-filter_complex",
            f"[1:a]volume={MUSIC_VOLUME}[m];[0:a][m]amix=inputs=2:duration=first:normalize=0[a]",
            "-map", "[a]",
        ]
    run([*command, "-c:a", "aac", "-b:a", "192k", "-ar", "44100", str(mixed)])
    return mixed


def render(state: dict[str, Any], music: bool, work: Path, output: Path) -> None:
    from moviepy.editor import VideoClip, VideoFileClip

    voice = Path(state["audio"])
    duration = audio_duration(voice)
    per_scene = duration / len(state["scenes"])
    sources = [
        VideoFileClip(scene["path"], audio=False)
        if scene["type"] == "video"
        # Upscaled margin keeps the zoomed crop sharp.
        else ImageOps.fit(Image.open(scene["path"]).convert("RGB"), (int(WIDTH * 1.2), int(HEIGHT * 1.2)))
        for scene in state["scenes"]
    ]
    captions = [(chunk, subtitle_overlay(chunk["text"])) for chunk in subtitle_chunks(state["timings"])]

    def make_frame(t: float) -> np.ndarray:
        index = min(len(sources) - 1, int(t / per_scene))
        source, local = sources[index], t - index * per_scene
        if isinstance(source, Image.Image):
            frame = ken_burns(source, min(1.0, local / per_scene), index)
        else:
            frame = Image.fromarray(source.get_frame(min(local, source.duration - 1 / FPS)))
        for chunk, overlay in captions:
            if chunk["start"] <= t < chunk["end"]:
                frame.paste(overlay, (0, int(HEIGHT * 0.66) - overlay.height // 2), overlay)
                break
        return np.asarray(frame)

    VideoClip(make_frame, duration=duration).write_videofile(
        str(output),
        fps=FPS,
        codec="libx264",
        audio=str(mix_audio(voice, music, duration, work)),
        preset="veryfast",
        # The bitrate cap keeps the file below GitHub's 100 MB push limit.
        ffmpeg_params=["-crf", "23", "-maxrate", "6M", "-bufsize", "12M",
                       "-pix_fmt", "yuv420p", "-movflags", "+faststart"],
        logger=None,
    )


def main(stage: str = "all") -> None:
    job_id = os.getenv("JOB_ID", "").strip()
    topic = os.getenv("TOPIC", "").strip()[:1500]
    mode = os.getenv("MODE", "stok_video")
    voice = os.getenv("VOICE", VOICES[0])
    music = os.getenv("BACKGROUND_MUSIC", "true").strip().lower() == "true"
    if stage not in ("script", "media", "render", "all"):
        raise ValueError("stage must be script, media, render or all")
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,40}", job_id):
        raise ValueError("JOB_ID must contain only letters, digits, '-' or '_'.")
    if not topic:
        raise ValueError("TOPIC cannot be empty.")
    if mode not in MODES or voice not in VOICES:
        raise ValueError(f"MODE must be one of {MODES} and VOICE one of {VOICES}.")

    work = OUTPUT_DIR / f"work_{job_id}"
    work.mkdir(parents=True, exist_ok=True)
    state_path = work / "state.json"
    state = {} if stage in ("script", "all") else json.loads(state_path.read_text(encoding="utf-8"))

    def save() -> None:
        state_path.write_text(json.dumps(state, ensure_ascii=False), encoding="utf-8")

    if stage in ("script", "all"):
        state["sentences"], state["keywords"] = make_script(topic)
        save()
    if stage in ("media", "all"):
        audio = work / "voice.mp3"
        state["audio"] = str(audio)
        state["timings"] = make_voice(state["sentences"], voice, audio)
        state["scenes"] = make_scenes(state["keywords"], mode, audio_duration(audio), work)
        save()
    if stage in ("render", "all"):
        output = OUTPUT_DIR / f"shorts_{job_id}.mp4"
        render(state, music, work, output)
        shutil.rmtree(work)
        print(f"Video created: {output}")


if __name__ == "__main__":
    main(*sys.argv[1:2])
