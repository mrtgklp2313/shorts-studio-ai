# Shorts Studio AI

Türkçe Shorts ve çizgi film içerikleri için Flutter mobil stüdyosu ve GitHub Actions üzerinde çalışan Python/FFmpeg üretim motoru. Motor, API anahtarları olmadan da kullanıcı metnini, yerel örnek görselleri ve yerel TTS yedeğini kullanır; Gemini/Groq, Pexels ve Edge TTS isteğe bağlıdır.

## Proje yapısı

- `app/`: Flutter Android uygulaması (kredi/ödüllü reklam, abonelik ekranı, üretim takibi, MP4 önizleme ve paylaşma)
- `engine/generate_video.py`: senaryo, Türkçe seslendirme, sahneler, altyazı, müzik ve 9:16 MP4 üretimi
- `.github/workflows/generate_shorts.yml`: uygulamanın tetiklediği video üretimi
- `.github/workflows/build_apk.yml`: Android release APK derlemesi ve artifact

## Video üretimi

`Generate Shorts` workflow'u `job_id`, `topic`, `mode` (`stok_video` / `cizgi_film`), `voice` (`tr-TR-EmelNeural` / `tr-TR-AhmetNeural`) ve `background_music` (`true` / `false`) girdilerini alır. MP4 hem `shorts-<job_id>` artifact'i (7 gün) olarak yüklenir hem de `renders` dalına gönderilir:
`https://raw.githubusercontent.com/<owner>/<repo>/renders/renders/<job_id>.mp4`

**Dikkat:** Depo herkese açıksa `renders` dalındaki videolar da herkese açıktır. Dosyalar otomatik silinmez; depo büyüdükçe eski videoları veya dalı temizleyin.

Repository secret'ları (hepsi isteğe bağlı):

| Secret | Kullanım | Yoksa |
| --- | --- | --- |
| `GEMINI_API_KEY` | Senaryo ve görsel ifadeleri | Konu cümlelere bölünür |
| `PIXABAY_API_KEY` | Stok video | Animasyonlu koyu gradyan |
| `GH_PAT` | Yayın adımına ortam değişkeni olarak aktarılır (gönderim `GITHUB_TOKEN` ile yapılır) | — |

Çizgi film kareleri Pollinations.ai'den alınır (erişilemezse renkli gradyan). Seslendirme `edge-tts` ile yapılır; erişilemezse `espeak-ng` yedeği kullanılır.

Yerel çalıştırma (Python 3.11 ve FFmpeg gerektirir):

```bash
python -m pip install -r engine/requirements.txt
JOB_ID=deneme TOPIC="Kutup ışıklarının gizemi" MODE=cizgi_film VOICE=tr-TR-EmelNeural \
  BACKGROUND_MUSIC=true python engine/generate_video.py
```

Çıktı `output/shorts_deneme.mp4` konumundadır.

## Flutter uygulaması ve APK

Flutter 3.50.4 ve Android SDK ile (Android 7.0 / API 24 veya üzeri):

```bash
cd app
flutter pub get
flutter analyze
flutter build apk --release --no-shrink
```

`Build Android APK` workflow'u da bu adımları çalıştırır, imzayı ve paket adını (`com.mgtechnology.shortsstudioai`) doğrulayıp APK'yı artifact olarak yükler. Android projesi `app/android/` altındadır.

APK, debug anahtarıyla imzalanır (Google Play'e yayınlamadan önce release anahtarı ayarlayın). CI her çalışmada yeni bir debug anahtarı üretebilir; bu durumda yeni APK eskisinin üzerine kurulamaz, önce eski sürümü kaldırın. Kalıcı imza için `keytool -genkeypair -keystore debug.keystore -alias androiddebugkey -storepass android -keypass android -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Android Debug"` ile bir anahtar üretip `base64 -w0 debug.keystore` çıktısını `DEBUG_KEYSTORE_BASE64` adlı repository secret'ı olarak ekleyin; anahtarı repoya koymayın.

Uygulama ikonları `python tools/generate_icon.py` (Pillow ve DejaVu/Liberation Bold yazı tipi gerekir) ile yeniden üretilir.

### GitHub bağlantısı

Uygulamada sağ üstteki dişli simgesinden GitHub Personal Access Token girin (varsayılan depo `mrtgklp2313/shorts-studio-ai`). Yalnızca bu depoya erişen, **Actions: read and write** izinli, kısa ömürlü bir fine-grained token önerilir. Token cihazda `shared_preferences` içinde şifrelenmeden saklanır; uygulamayı başkalarına dağıtacaksanız token'ı sunucuda tutan bir backend kullanın. Workflow `main` dalında çalıştırılır.

### Kredi ve PRO

+1 video kredisi için kullanıcı iki ayrı dokunuşla iki ödüllü reklam izler. Başarısız üretimde kredi iade edilir. PRO planları (99 TL/ay, 499 TL/yıl) için RevenueCat projesi, `pro` entitlement'ı, `monthly`/`annual` package'leri ve Google Play ürünleri yapılandırılıp `--dart-define=REVENUECAT_API_KEY=...` verilmelidir; anahtar yokken PRO satın alınamaz. AdMob için Google'ın test reklam birimi ve uygulama kimliği kullanılır; yayından önce kendi kimliklerinizle değiştirin. Krediler yalnızca cihazda tutulur ve abuse koruması sağlamaz.
