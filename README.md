# Shorts Studio AI

Türkçe Shorts ve çizgi film içerikleri için Flutter mobil stüdyosu ve GitHub Actions üzerinde çalışan Python/FFmpeg üretim motoru. Motor, API anahtarları olmadan da kullanıcı metnini, yerel örnek görselleri ve yerel TTS yedeğini kullanır; Gemini/Groq, Pexels ve Edge TTS isteğe bağlıdır.

## Proje yapısı

- `app/`: Flutter Android uygulaması (dark tema, kredi/ödüllü reklam, abonelik ekranı, üretim takibi ve MP4 önizleme)
- `engine/`: senaryo, Türkçe seslendirme, dinamik altyazı ve 9:16 MP4 üretimi
- `.github/workflows/generate_shorts.yml`: manuel/API tetiklemeli video üretimi ve artifact
- `.github/workflows/build_apk.yml`: Android release APK derlemesi ve artifact

## Video üretimi

`Generate Shorts` workflow'unu Actions sekmesinden çalıştırın. `konu_basligi`, `video_modu` (`stok_video` / `yerel_gorseller`), `ses_secimi` (`emel` / `ahmet`), müzik, PRO durumu ve benzersiz `job_id` alanlarını girin. Sonuç, `shorts-<job_id>` adlı yedi günlük workflow artifact'inde `shorts_final.mp4` olarak bulunur.

Yerel çalıştırma (Python 3.11 ve FFmpeg gerektirir):

```bash
python -m pip install -r engine/requirements.txt
KONU_BASLIGI="Kutup ışıklarının gizemi" VIDEO_MODU=yerel_gorseller SES_SECIMI=emel \
  ARKA_PLAN_MUZIGI=true IS_PRO=false python engine/generator.py
```

Motor ilk çalıştırmada örnek dikey görselleri üretir; FFmpeg mevcutsa düşük sesli ambient müziği de üretir. `edge-tts` çevrim içi kullanılamazsa sistemde kurulu `espeak-ng` Türkçe ses yedeğine geçer. İki TTS yöntemi de yoksa üretim açıklayıcı bir hatayla durur. Çıktı `engine/output/shorts_final.mp4` konumundadır. Stok video için `PEXELS_API_KEY`, senaryo üretimi için tercihen `GROQ_API_KEY` veya `GEMINI_API_KEY` GitHub Actions repository secret'ı olarak eklenebilir. Bu anahtarlar olmadan metin ve yerel görsel yedeği kullanılır.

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

Uygulama, derleme zamanı `--dart-define` ayarları yoksa güvenli demo modunda açılır. Gerçek GitHub Actions entegrasyonu için `GITHUB_REPOSITORY=owner/repo` ile birlikte Actions `workflow_dispatch`, workflow-run okuma ve artifact indirme izinleri olan bir GitHub token gerekir. **GitHub token'ını mobil APK'ya gömmek güvenli değildir; APK'dan çıkarılabilir.** Yayın ortamında istekleri doğrulayan ve GitHub App kimlik bilgilerini sunucu tarafında saklayan küçük bir backend/proxy kullanın; uzun ömürlü PAT'i istemciye koymayın. Yalnızca özel, kısa ömürlü test derlemelerinde token'ı dışarıdan verin:

```bash
flutter build apk --release --no-shrink \
  --dart-define=GITHUB_REPOSITORY=owner/repo \
  --dart-define=GITHUB_TOKEN=TEST_TOKEN
```

PRO planlarının gerçek Google Play satın alımına dönüşmesi için RevenueCat projesi, `pro` entitlement'ı, `monthly`/`annual` package'leri ve Google Play ürünleri yapılandırılmalı; sonra `REVENUECAT_API_KEY` dart-define'ı sağlanmalıdır. Anahtar yokken paywall yerel demo PRO özelliğini açar; bu gerçek abonelik değildir. AdMob anahtarı yokken Google'ın test rewarded-ad birimi kullanılır; üretim sürümünde AdMob test birimini uygulama biriminizle değiştirin. Demo kredi/PRO değerleri yerel cihazda tutulur; güvenilir ödeme veya abuse koruması sağlamaz.

## Yapılandırma

| Ortam değişkeni | Gereklilik | Kullanım |
| --- | --- | --- |
| `GEMINI_API_KEY` | İsteğe bağlı | Türkçe senaryo ve sahne önerileri |
| `GROQ_API_KEY` | İsteğe bağlı | Gemini alternatifi (tanımlıysa öncelikli) |
| `PEXELS_API_KEY` | İsteğe bağlı | Dikey stok video arka planı |
| `KONU_BASLIGI` | Yerel kullanımda isteğe bağlı | Kullanıcı konusu; varsayılan örnek kullanılır |
| `VIDEO_MODU` | İsteğe bağlı | `stok_video` veya `yerel_gorseller` |
| `SES_SECIMI` | İsteğe bağlı | `emel` veya `ahmet` |
| `IS_PRO` | İsteğe bağlı | `true` ise filigran eklenmez |

İsteğe bağlı servis hesapları ve anahtar sayfaları: [Google AI Studio](https://aistudio.google.com/app/apikey), [Groq Console](https://console.groq.com/keys), [Pexels API](https://www.pexels.com/api/), [AdMob](https://admob.google.com/) ve [RevenueCat](https://app.revenuecat.com/). Ücretsiz kullanım limitleri ve uygunluk servis sağlayıcıya göre değişebilir; güncel koşulları sağlayıcıdan kontrol edin.

Kullanılan örnek görseller ve sentetik ambient ses bu projede üretilir; dışarıdan telifli medya indirilmez. Pexels içeriğini kullanmadan önce Pexels lisansını ve hesabınızın koşullarını inceleyin.