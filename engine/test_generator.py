import asyncio
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

import generator


class GeneratorTests(unittest.TestCase):
    def test_title_and_script_are_safe_for_subtitles(self):
        script = generator.create_script("test\n{\\an8}<b>merhaba</b>")
        self.assertNotIn("\n", script)
        self.assertNotIn("{", script)
        self.assertNotIn("<", script)
        self.assertIn("merhaba", script)

    def test_subtitles_span_narration(self):
        with tempfile.TemporaryDirectory(dir=Path(__file__).parent) as directory:
            path = Path(directory) / "captions.srt"
            generator.make_subtitles(generator.create_script("İstanbul"), 12.5, path)
            content = path.read_text(encoding="utf-8")
            self.assertIn("00:00:00,000 -->", content)
            self.assertIn("--> 00:00:12,500", content)
            self.assertIn("İstanbul", content)

    def test_media_rejects_symlinks_and_wrong_extensions(self):
        with tempfile.TemporaryDirectory(dir=Path(__file__).parent) as directory:
            root = Path(directory)
            images = root / "images"
            images.mkdir()
            (images / "safe.jpg").write_bytes(b"image")
            (images / "invalid.txt").write_text("no")
            (images / "link.jpg").symlink_to(images / "safe.jpg")
            with mock.patch.object(generator, "ASSETS", root):
                self.assertEqual(generator.local_media(images, {".jpg"}), [(images / "safe.jpg").resolve()])

    def test_offline_fallback_and_silence_are_explicit(self):
        with tempfile.TemporaryDirectory(dir=Path(__file__).parent) as directory:
            with mock.patch.object(generator, "edge_tts", object()), \
                 mock.patch.object(generator.shutil, "which", return_value=None), \
                 mock.patch.object(generator, "edge_speech", new=mock.AsyncMock(side_effect=OSError)), \
                 mock.patch("sys.stderr") as stderr:
                speech, seconds, boundaries = generator.narration("Bir test metni", "Ahmet", Path(directory))
            self.assertIsNone(speech)
            self.assertGreater(seconds, 0)
            self.assertEqual(boundaries, [])
            self.assertIn("silent narration", "".join(str(call) for call in stderr.write.call_args_list))

    def test_word_boundaries_control_subtitle_timing(self):
        with tempfile.TemporaryDirectory(dir=Path(__file__).parent) as directory:
            path = Path(directory) / "captions.srt"
            generator.make_subtitles("Merhaba dünya", 2, path,
                                     [(0.2, 0.6, "Merhaba"), (0.8, 1.4, "dünya")])
            content = path.read_text(encoding="utf-8")
            self.assertIn("00:00:00,200 --> 00:00:00,600\nMerhaba", content)
            self.assertIn("00:00:00,800 --> 00:00:01,400\ndünya", content)

    def test_edge_speech_collects_word_boundaries(self):
        class FakeCommunicate:
            def __init__(self, text, voice, **kwargs):
                self.options = kwargs

            async def stream(self):
                self_test.assertEqual(self.options["boundary"], "WordBoundary")
                yield {"type": "audio", "data": b"audio"}
                yield {"type": "WordBoundary", "offset": 2_000_000,
                       "duration": 4_000_000, "text": "Merhaba"}
        self_test = self
        with tempfile.TemporaryDirectory(dir=Path(__file__).parent) as directory, \
             mock.patch.object(generator, "edge_tts", mock.Mock(Communicate=FakeCommunicate)):
            path = Path(directory) / "speech.mp3"
            words = asyncio.run(generator.edge_speech("Merhaba", "tr-TR-EmelNeural", path))
            self.assertEqual(words, [(0.2, 0.6000000000000001, "Merhaba")])
            self.assertEqual(path.read_bytes(), b"audio")

    def test_script_provider_fallback_and_direct_user_text(self):
        with mock.patch.dict(os.environ, {"GEMINI_API_KEY": "test-key", "GROQ_API_KEY": "test-key"}, clear=True):
            groq_response = self.response({"choices": [{"message": {"content": "Üretilen metin."}}]})
            with mock.patch.object(generator.requests, "post",
                                   side_effect=[generator.requests.ConnectionError(), groq_response]) as post:
                self.assertEqual(generator.create_script("Benim konum"), "Üretilen metin.")
                self.assertEqual(post.call_count, 2)
                self.assertFalse(post.call_args.kwargs["allow_redirects"])
        with mock.patch.dict(os.environ, {}, clear=True):
            self.assertEqual(generator.create_script("Kendi metnim."), "Kendi metnim.")
            story = "Hikaye " * 90
            self.assertEqual(generator.create_script(story), story.strip())
            self.assertEqual(len(generator.create_script("a" * 1500)), 1000)

    @staticmethod
    def response(data, content_type="application/json"):
        response = mock.MagicMock()
        response.__enter__.return_value = response
        response.status_code = 200
        response.headers = {"Content-Type": content_type}
        payload = json.dumps(data).encode() if content_type == "application/json" else data
        response.iter_content.return_value = iter([payload])
        return response

    def test_pexels_only_downloads_fixed_https_host(self):
        video = {"videos": [{"video_files": [
            {"link": "https://evil.example/secret", "file_type": "video/mp4", "height": 1920},
            {"link": "https://videos.pexels.com/video.mp4", "file_type": "video/mp4", "height": 1080},
        ]}]}
        with tempfile.TemporaryDirectory(dir=Path(__file__).parent) as directory, \
             mock.patch.dict(os.environ, {"PEXELS_API_KEY": "test-key"}, clear=True), \
             mock.patch.object(generator.requests, "get", side_effect=[
                 self.response(video), self.response(b"video", "video/mp4"),
             ]) as get:
            path = generator.pexels_video("istanbul", Path(directory))
            self.assertEqual(path.read_bytes(), b"video")
            self.assertEqual(get.call_args_list[1].args[0], "https://videos.pexels.com/video.mp4")
            self.assertFalse(get.call_args_list[1].kwargs["allow_redirects"])

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "FFmpeg required")
    def test_render_multiple_local_images_with_audio_and_subtitles(self):
        with tempfile.TemporaryDirectory(dir=Path(__file__).parent) as directory:
            root = Path(directory)
            images = root / "images"
            images.mkdir()
            # PPM image data is decoded by content, despite the supported file suffix.
            for i, pixel in enumerate((b"\xff\x00\x00", b"\x00\x00\xff")):
                (images / f"{i}.jpg").write_bytes(b"P6\n2 2\n255\n" + pixel * 4)
            generator.make_subtitles("Merhaba dünya", 2, root / "captions.srt")
            with mock.patch.object(generator, "ASSETS", root), \
                 mock.patch.object(generator, "WIDTH", 180), \
                 mock.patch.object(generator, "HEIGHT", 320), \
                 mock.patch.object(generator, "FPS", 12):
                generator.render(root, root / "result.mp4", "yerel_gorseller", False, True, None, 2)
            streams = subprocess.check_output(
                ["ffprobe", "-v", "error", "-show_entries", "stream=codec_type,width,height",
                 "-of", "csv=p=0", str(root / "result.mp4")], text=True,
            )
            self.assertIn("video,180,320", streams)
            self.assertIn("audio", streams)

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "FFmpeg required")
    def test_bad_stock_video_falls_back_to_image(self):
        with tempfile.TemporaryDirectory(dir=Path(__file__).parent) as directory:
            root = Path(directory)
            (root / "videos").mkdir()
            (root / "images").mkdir()
            (root / "videos" / "broken.mp4").write_bytes(b"not a video")
            (root / "images" / "good.png").write_bytes(b"P6\n2 2\n255\n" + b"\x00\xff\x00" * 4)
            generator.make_subtitles("Merhaba", 1, root / "captions.srt")
            with mock.patch.object(generator, "ASSETS", root), \
                 mock.patch.object(generator, "WIDTH", 180), \
                 mock.patch.object(generator, "HEIGHT", 320), \
                 mock.patch.object(generator, "FPS", 12):
                generator.render(root, root / "result.mp4", "stok_video", True, False, None, 1)
            self.assertGreater((root / "result.mp4").stat().st_size, 0)

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "FFmpeg required")
    def test_narration_and_background_music_are_mixed(self):
        with tempfile.TemporaryDirectory(dir=Path(__file__).parent) as directory:
            root = Path(directory)
            (root / "music").mkdir()
            for name, frequency in (("speech.wav", 400), ("music/track.wav", 600)):
                subprocess.run(
                    ["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
                     f"sine=frequency={frequency}:duration=1", str(root / name)],
                    check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
                )
            generator.make_subtitles("Merhaba", 1, root / "captions.srt")
            with mock.patch.object(generator, "ASSETS", root), \
                 mock.patch.object(generator, "WIDTH", 180), \
                 mock.patch.object(generator, "HEIGHT", 320), \
                 mock.patch.object(generator, "FPS", 12):
                generator.render(root, root / "result.mp4", "yerel_gorseller",
                                 True, True, root / "speech.wav", 1)
            audio = subprocess.check_output(
                ["ffmpeg", "-v", "error", "-i", str(root / "result.mp4"),
                 "-map", "0:a", "-f", "s16le", "-"],
            )
            self.assertTrue(any(audio))

    def test_rejects_invalid_modes_before_rendering(self):
        with mock.patch.dict(os.environ, {"VIDEO_MODU": "https://example.com"}, clear=True), \
             mock.patch.object(generator.shutil, "which", return_value="/usr/bin/ffmpeg"):
            self.assertEqual(generator.main(), 1)


if __name__ == "__main__":
    unittest.main()
