# Shorts Studio AI

Türkçe dikey kısa video üretimi için Flutter istemcisi ve GitHub Actions üzerinde
çalışan Python/FFmpeg motoru.

## Gereksinimler

- Flutter 3.24.5 ve Android SDK; yerel APK derlemesi için JDK 17.
- Motoru yerelde çalıştırmak için Python 3.11, FFmpeg, çevrimdışı ses yedeği
  için `espeak-ng` ve Türkçe karakter içeren DejaVu veya Liberation yazı tipleri.
- Actions özellikleri etkinleştirilmiş bir GitHub deposu. Hosted runner
  kullanımı, hesabınızın Actions kotasına tabidir.

## Üretim

GitHub deposunda **Actions → Generate Shorts → Run workflow** üzerinden konuyu,
video ve ses seçeneklerini girin. Başarılı çalışmanın `shorts-video` artifact'i
`shorts_final.mp4` dosyasını içerir. Artifact indirme ve saklama süresi GitHub
izinlerine ve ayarlarına bağlıdır.

Yerel kullanım:

```bash
python3.11 -m venv .venv
source .venv/bin/activate
pip install -r engine/requirements.txt
KONU_BASLIGI="Kısa bir hikaye" VIDEO_MODU=stok_video SES_SECIMI=Emel \
  ARKA_PLAN_MUZIGI=true IS_PRO=false python engine/generator.py
```

Çıktı `output/shorts_final.mp4` konumuna yazılır. Alternatif mod
`VIDEO_MODU=yerel_gorseller`, alternatif ses `SES_SECIMI=Ahmet` değeridir.
`engine/assets/images/` ve `engine/assets/music/` altına kendi kullanım hakkına
sahip olduğunuz görselleri ve müziği koyabilirsiniz.

### İsteğe bağlı API anahtarları

Actions için repository **Settings → Secrets and variables → Actions**
sayfasında aşağıdaki secrets'ları ekleyin; yerel kullanımda ortam değişkeni
olarak sağlayın. Anahtarları uygulamaya veya Git'e gömmeyin.

| Secret | Amaç | Başvuru |
| --- | --- | --- |
| `GEMINI_API_KEY` | Senaryo | [Google AI Studio](https://aistudio.google.com/) |
| `GROQ_API_KEY` | Alternatif senaryo | [Groq Console](https://console.groq.com/) |
| `PEXELS_API_KEY` | Stok video | [Pexels API](https://www.pexels.com/api/) |

Sağlayıcıların ücretsiz kotaları ve kullanım koşulları değişebilir. Senaryo
anahtarı bulunmazsa girilen metin kullanılır; Pexels olmadan yerleşik arka plan
kullanılır. Çevrimiçi seslendirme kullanılamadığında `espeak-ng` yedektir;
ikisi de yoksa sessiz çıktı üretilir. Sağlayıcı hesaplarınızı ve seçilen
içeriklerin kullanım haklarını kendiniz yönetin.

## Android

```bash
cd app
flutter pub get
flutter analyze
flutter test
flutter build apk --release --no-shrink
```

Uygulamadaki GitHub bağlantısına depo sahibi, depo adı, varsayılan daldaki
`generate_shorts.yml` iş akışı, dal ve Actions için okuma/yazma yetkili bir
erişim belirteci girin. Belirteç yalnızca uygulamanın açık oturumunda tutulur.
İş kimliğiyle durum sorgulanır ve tamamlanan artifact indirilip önizlenir.

Ödüllü reklam ve RevenueCat isteğe bağlıdır. Android için `ADMOB_APP_ID` Gradle
özelliğini, `ADMOB_REWARDED_UNIT_ID`, `REVENUECAT_GOOGLE_API_KEY` ve
`REVENUECAT_ENTITLEMENT` değerlerini Flutter `--dart-define` ile yapılandırın.
Anahtarlar olmadan reklam ve abonelik arayüzü yalnızca demodur; gerçek ödül veya
PRO yetkisi verilmez. RevenueCat paketleri ve gerçek fiyatlar mağazada ayrıca
yapılandırılmalıdır. Yayına çıkmadan önce reklam rızası, sunucu doğrulaması ve
imzalama yapılandırmasını tamamlayın.

**Build Android APK** iş akışı da APK'yı artifact olarak yükler. Google Play'e
yayınlamak için kendi uygulama kimliğinizi, imzalama anahtarınızı, mağaza
bilgilerinizi ve Play'in güncel yayın gereksinimlerini yapılandırmanız gerekir;
bir CI artifact'i tek başına mağaza yayını değildir.

## Güvenlik ve üretim sınırlamaları

`workflow_dispatch` erişimi olan herkes `is_pro` değerini kendisi seçebilir.
Bu değer ödeme veya abonelik kanıtı değildir; istemcideki kredi, reklam ve
abonelik durumuna güvenilerek gerçek bir ticari hizmet işletilmemelidir. Gerçek
ödemeler, reklam ödülleri, kotalar, öncelik ve filigran kararı için sunucu
tarafında kimlik doğrulama, mağazadan doğrulanmış entitlement/ödül ve yetkili
bir iş kuyruğu gerekir. Mevcut uygulama, satın almayı istemcide görse bile
sunucu doğrulaması olmadığı için işleri PRO olarak göndermez; yerel reklam
sayacı üretimi sınırlayan veya yetkilendiren bir kota değildir.

GitHub erişim belirteçleri iş akışlarını çalıştırma ve artifact'leri okuma
yetkisi verebilir. Yalnızca güvendiğiniz, sınırlı yetkili bir depo ve belirteç
kullanın; bunları dağıtılan uygulamaya, kaynak koda veya loglara koymayın.
Konu ve üretilen içerik üçüncü taraf servislere gönderilebilir; hassas bilgi
girmeyin.
