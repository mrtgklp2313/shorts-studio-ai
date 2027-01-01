import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

const githubRepository = String.fromEnvironment('GITHUB_REPOSITORY');
const githubToken = String.fromEnvironment('GITHUB_TOKEN');
const admobRewardedUnit = String.fromEnvironment(
  'ADMOB_REWARDED_UNIT',
  defaultValue: 'ca-app-pub-3940256099942544/5224354917',
);
const revenueCatKey = String.fromEnvironment('REVENUECAT_API_KEY');
const proEntitlement = String.fromEnvironment(
  'REVENUECAT_PRO_ENTITLEMENT',
  defaultValue: 'pro',
);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // A failing or slow SDK must not stop the app from opening.
  unawaited(MobileAds.instance.initialize().then<void>((_) {}, onError: (Object e) {
    debugPrint('AdMob init failed: $e');
  }));
  try {
    await SubscriptionService.initialize();
  } catch (e) {
    debugPrint('RevenueCat init failed: $e');
  }
  runApp(const ShortsStudioApp());
}

class ShortsStudioApp extends StatelessWidget {
  const ShortsStudioApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Shorts Studio AI',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.dark,
          scaffoldBackgroundColor: const Color(0xFF0D1017),
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFFAA74FF),
            brightness: Brightness.dark,
            surface: const Color(0xFF171B25),
          ),
          useMaterial3: true,
          inputDecorationTheme: InputDecorationTheme(
            filled: true,
            fillColor: const Color(0xFF171B25),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        home: const StudioScreen(),
      );
}

class SubscriptionService {
  static const _demoKey = 'demo_pro';
  static bool get configured => revenueCatKey.isNotEmpty;

  static Future<void> initialize() async {
    if (!configured) return;
    await Purchases.configure(PurchasesConfiguration(revenueCatKey));
  }

  static Future<bool> isPro() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_demoKey) ?? false) return true;
    if (!configured) return false;
    final info = await Purchases.getCustomerInfo();
    return info.entitlements.active.containsKey(proEntitlement);
  }

  static Future<void> enableDemoPro() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_demoKey, true);
  }

  static Future<void> restore() async {
    if (configured) {
      await Purchases.restorePurchases();
    }
  }

  static Future<void> purchase(PackageType type) async {
    if (!configured) {
      await enableDemoPro();
      return;
    }
    final offerings = await Purchases.getOfferings();
    final offering = offerings.current;
    if (offering == null) {
      throw StateError('RevenueCat hesabında etkin bir offering bulunamadı.');
    }
    final package = offering.availablePackages.firstWhere(
      (item) => item.packageType == type,
      orElse: () => throw StateError('Seçilen plan mağazada yapılandırılmamış.'),
    );
    await Purchases.purchasePackage(package);
  }
}

class RewardedAdService {
  static Future<bool> show() async {
    final completer = Completer<bool>();
    RewardedAd.load(
      adUnitId: admobRewardedUnit,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) {
          var earned = false;
          ad.fullScreenContentCallback = FullScreenContentCallback(
            onAdDismissedFullScreenContent: (ad) {
              ad.dispose();
              if (!completer.isCompleted) completer.complete(earned);
            },
            onAdFailedToShowFullScreenContent: (ad, error) {
              ad.dispose();
              if (!completer.isCompleted) completer.complete(false);
            },
          );
          ad.show(onUserEarnedReward: (_, __) => earned = true);
        },
        onAdFailedToLoad: (_) {
          if (!completer.isCompleted) completer.complete(false);
        },
      ),
    );
    return completer.future;
  }
}

class GitHubActionsService {
  GitHubActionsService({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;

  bool get configured => githubRepository.contains('/') && githubToken.isNotEmpty;
  Map<String, String> get _headers => {
        'Accept': 'application/vnd.github+json',
        'Authorization': 'Bearer $githubToken',
        'X-GitHub-Api-Version': '2022-11-28',
      };

  Future<String?> generate({
    required String jobId,
    required String topic,
    required String mode,
    required String voice,
    required bool music,
    required bool pro,
    required void Function(String) onStatus,
  }) async {
    if (!configured) {
      onStatus('Demo modu: üretim isteği hazırlandı');
      await Future<void>.delayed(const Duration(seconds: 1));
      onStatus('GitHub bağlantısı ayarlanınca gerçek üretim başlayacak');
      return null;
    }

    final base = 'https://api.github.com/repos/$githubRepository';
    final dispatch = await _client.post(
      Uri.parse('$base/actions/workflows/generate_shorts.yml/dispatches'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'ref': 'main',
        'inputs': {
          'konu_basligi': topic,
          'video_modu': mode,
          'ses_secimi': voice,
          'arka_plan_muzigi': music.toString(),
          'is_pro': pro.toString(),
          'job_id': jobId,
        },
      }),
    );
    if (dispatch.statusCode != 204) {
      throw HttpException('GitHub workflow tetiklenemedi (${dispatch.statusCode}).');
    }

    onStatus('Senaryo yazılıyor...');
    Map<String, dynamic>? workflowRun;
    final deadline = DateTime.now().add(const Duration(minutes: 35));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(seconds: 8));
      final response = await _client.get(
        Uri.parse('$base/actions/workflows/generate_shorts.yml/runs?event=workflow_dispatch&per_page=20'),
        headers: _headers,
      );
      if (response.statusCode != 200) {
        throw HttpException('GitHub iş durumu alınamadı (${response.statusCode}).');
      }
      final runs = (jsonDecode(response.body)['workflow_runs'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      workflowRun = runs.cast<Map<String, dynamic>?>().firstWhere(
            (run) => run?['display_title'] == 'Generate Shorts $jobId',
            orElse: () => null,
          );
      if (workflowRun == null) continue;

      final status = workflowRun['status'] as String?;
      if (status == 'completed') {
        if (workflowRun['conclusion'] != 'success') {
          throw StateError('Video üretim işi başarısız oldu.');
        }
        onStatus('Kurgu tamamlandı! Video indiriliyor...');
        return _downloadArtifact(base, workflowRun['id'] as int);
      }
      onStatus(status == 'queued' ? 'Üretim kuyruğunda...' : 'Seslendiriliyor ve kurgu yapılıyor...');
    }
    throw TimeoutException('Video üretimi zaman aşımına uğradı.');
  }

  Future<String> _downloadArtifact(String base, int runId) async {
    final response = await _client.get(
      Uri.parse('$base/actions/runs/$runId/artifacts'),
      headers: _headers,
    );
    if (response.statusCode != 200) {
      throw HttpException('Video dosyası bulunamadı (${response.statusCode}).');
    }
    final artifacts = (jsonDecode(response.body)['artifacts'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    if (artifacts.isEmpty) throw StateError('İş akışı MP4 artifact üretmedi.');
    final download = await _client.get(
      Uri.parse(artifacts.first['archive_download_url'] as String),
      headers: _headers,
    );
    if (download.statusCode != 200) {
      throw HttpException('Video indirilemedi (${download.statusCode}).');
    }
    final archive = ZipDecoder().decodeBytes(download.bodyBytes);
    final mp4 = archive.files.where((file) => file.name.endsWith('shorts_final.mp4')).firstOrNull;
    if (mp4 == null || !mp4.isFile) throw StateError('İndirilen artifact içinde MP4 bulunamadı.');
    final directory = await getApplicationDocumentsDirectory();
    final file = File('${directory.path}/shorts_final.mp4');
    await file.writeAsBytes(mp4.content as List<int>, flush: true);
    return file.path;
  }
}

class StudioScreen extends StatefulWidget {
  const StudioScreen({super.key});

  @override
  State<StudioScreen> createState() => _StudioScreenState();
}

class _StudioScreenState extends State<StudioScreen> {
  final _topicController = TextEditingController();
  final _actions = GitHubActionsService();
  String _mode = 'stok_video';
  String _voice = 'emel';
  String _status = 'Fikrini gir, Shorts videonu oluştur.';
  int _credits = 1;
  bool _music = true;
  bool _busy = false;
  bool _pro = false;
  String? _videoPath;

  static const _ideas = [
    'Ahtapotların üç kalbi olmasının şaşırtıcı nedeni',
    'Ay’da bir gün neden iki hafta sürüyor?',
    'Bir günlüğüne görünmez olsaydın ne olurdu?',
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_loadAccount());
  }

  Future<void> _loadAccount() async {
    final prefs = await SharedPreferences.getInstance();
    final pro = await SubscriptionService.isPro();
    if (!mounted) return;
    setState(() {
      _credits = prefs.getInt('credits') ?? 1;
      _pro = pro;
    });
  }

  Future<void> _rewardCredit() async {
    final watched = await RewardedAdService.show();
    if (!watched) {
      _message('Reklam yüklenemedi. İnternet bağlantını kontrol edip tekrar dene.');
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    final credits = _credits + 1;
    await prefs.setInt('credits', credits);
    if (mounted) setState(() => _credits = credits);
  }

  Future<void> _createVideo() async {
    final topic = _topicController.text.trim();
    if (topic.isEmpty) {
      _message('Önce konu veya hikâyeni yaz.');
      return;
    }
    if (!_pro && _credits < 1) {
      _message('Üretim kredin kalmadı. Reklam izleyebilir veya PRO’ya geçebilirsin.');
      return;
    }
    setState(() {
      _busy = true;
      _videoPath = null;
      _status = 'Üretim hazırlanıyor...';
    });
    final prefs = await SharedPreferences.getInstance();
    try {
      final path = await _actions.generate(
        jobId: DateTime.now().millisecondsSinceEpoch.toString(),
        topic: topic,
        mode: _mode,
        voice: _voice,
        music: _music,
        pro: _pro,
        onStatus: (status) {
          if (mounted) setState(() => _status = status);
        },
      );
      if (!_pro && _actions.configured) {
        final credits = _credits - 1;
        await prefs.setInt('credits', credits);
        if (mounted) setState(() => _credits = credits);
      }
      if (mounted) {
        setState(() {
          _videoPath = path;
          _status = path == null ? 'Demo tamamlandı. GitHub bağlantısı ekleyerek videonu üret.' : 'Videon hazır!';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Üretim tamamlanamadı.');
      _message(error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _message(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openPaywall() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PaywallScreen(
          onProChanged: () async {
            final pro = await SubscriptionService.isPro();
            if (mounted) setState(() => _pro = pro);
          },
        ),
      ),
    );
    await _loadAccount();
  }

  @override
  void dispose() {
    _topicController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Shorts Studio'),
        actions: [
          TextButton.icon(
            onPressed: _openPaywall,
            icon: Icon(_pro ? Icons.workspace_premium : Icons.bolt, color: const Color(0xFFF4C95D)),
            label: Text(_pro ? 'PRO' : '$_credits kredi'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          children: [
            Text('Fikrini videoya dönüştür', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text('Dikey videonu ve çizgi film sahnelerini yapay zekâyla hazırla.', style: TextStyle(color: Colors.white.withValues(alpha: 0.65))),
            const SizedBox(height: 22),
            TextField(
              controller: _topicController,
              minLines: 4,
              maxLines: 7,
              maxLength: 1000,
              decoration: const InputDecoration(
                hintText: 'Konu veya hikâyeni buraya yaz...',
                alignLabelWithHint: true,
                labelText: 'Video konusu',
              ),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _ideas.map((idea) => ActionChip(
                label: Text(idea, maxLines: 1, overflow: TextOverflow.ellipsis),
                onPressed: () => setState(() => _topicController.text = idea),
              )).toList(),
            ),
            const SizedBox(height: 22),
            _sectionTitle('Video modu'),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'stok_video', label: Text('Stok video'), icon: Icon(Icons.movie_outlined)),
                ButtonSegment(value: 'yerel_gorseller', label: Text('Çizgi film'), icon: Icon(Icons.auto_awesome)),
              ],
              selected: {_mode},
              onSelectionChanged: (value) => setState(() => _mode = value.first),
            ),
            const SizedBox(height: 22),
            _sectionTitle('Seslendirmen'),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'emel', label: Text('Emel · Hikâye')),
                ButtonSegment(value: 'ahmet', label: Text('Ahmet · Bilgi')),
              ],
              selected: {_voice},
              onSelectionChanged: (value) => setState(() => _voice = value.first),
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Arka plan müziği'),
              subtitle: const Text('Anlatımın altında düşük sesle çalar'),
              value: _music,
              onChanged: (value) => setState(() => _music = value),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _busy ? null : _createVideo,
              icon: _busy
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.play_arrow_rounded),
              label: Text(_busy ? 'Video hazırlanıyor...' : 'Videoyu oluştur'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54)),
            ),
            if (!_pro) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _busy ? null : _rewardCredit,
                icon: const Icon(Icons.ondemand_video),
                label: const Text('Reklam izle ve üret (+1 kredi)'),
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              ),
            ],
            const SizedBox(height: 20),
            Card(
              child: ListTile(
                leading: Icon(_busy ? Icons.hourglass_top : Icons.info_outline, color: const Color(0xFFB88CFF)),
                title: Text(_status),
                subtitle: Text(_actions.configured ? 'GitHub Actions bağlı' : 'Demo modu · API bağlantısı yapılandırılmadı'),
              ),
            ),
            if (_videoPath != null) ...[
              const SizedBox(height: 16),
              VideoPreview(path: _videoPath!),
            ],
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String title) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      );
}

class VideoPreview extends StatefulWidget {
  const VideoPreview({required this.path, super.key});
  final String path;

  @override
  State<VideoPreview> createState() => _VideoPreviewState();
}

class _VideoPreviewState extends State<VideoPreview> {
  late final VideoPlayerController _controller;

  @override
  void initState() {
    super.initState();
    _controller = VideoPlayerController.file(File(widget.path));
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    await _controller.initialize();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
        children: [
          if (_controller.value.isInitialized)
            AspectRatio(
              aspectRatio: _controller.value.aspectRatio,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: VideoPlayer(_controller),
              ),
            )
          else
            const AspectRatio(aspectRatio: 9 / 16, child: Center(child: CircularProgressIndicator())),
          const SizedBox(height: 8),
          IconButton.filled(
            onPressed: () => setState(() => _controller.value.isPlaying ? _controller.pause() : _controller.play()),
            icon: Icon(_controller.value.isPlaying ? Icons.pause : Icons.play_arrow),
          ),
        ],
      );
}

class PaywallScreen extends StatefulWidget {
  const PaywallScreen({required this.onProChanged, super.key});
  final Future<void> Function() onProChanged;

  @override
  State<PaywallScreen> createState() => _PaywallScreenState();
}

class _PaywallScreenState extends State<PaywallScreen> {
  bool _busy = false;

  Future<void> _buy(PackageType type) async {
    setState(() => _busy = true);
    try {
      await SubscriptionService.purchase(type);
      await widget.onProChanged();
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Shorts Studio PRO')),
        body: ListView(
          padding: const EdgeInsets.all(22),
          children: [
            const Icon(Icons.workspace_premium, size: 56, color: Color(0xFFF4C95D)),
            const SizedBox(height: 12),
            Text('Daha fazlasını üret', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            const Text('Reklamsız ve filigransız üretim. PRO üyeler öncelikli sıraya alınır.', textAlign: TextAlign.center),
            const SizedBox(height: 28),
            _plan('Aylık PRO', '99,00 TL / Ay', null, () => _buy(PackageType.monthly)),
            const SizedBox(height: 12),
            _plan('Yıllık PRO', '499,00 TL / Yıl', '%58 tasarruf · En popüler', () => _buy(PackageType.annual)),
            const SizedBox(height: 18),
            if (!SubscriptionService.configured)
              const Text('Demo modu: Planı seçerek PRO özelliklerini cihazında deneyebilirsin.', textAlign: TextAlign.center),
            TextButton(
              onPressed: _busy ? null : () async {
                try {
                  await SubscriptionService.restore();
                  if (!mounted) return;
                  await widget.onProChanged();
                } catch (error) {
                  if (!mounted) return;
                  ScaffoldMessenger.of(this.context).showSnackBar(SnackBar(content: Text(error.toString())));
                }
              },
              child: const Text('Satın alımları geri yükle'),
            ),
            if (_busy) const Center(child: CircularProgressIndicator()),
          ],
        ),
      );

  Widget _plan(String title, String price, String? badge, VoidCallback onTap) => Card(
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          title: Row(
            children: [
              Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.bold))),
              if (badge != null) Chip(label: Text(badge, style: const TextStyle(fontSize: 11))),
            ],
          ),
          subtitle: Text(price),
          trailing: const Icon(Icons.chevron_right),
          onTap: _busy ? null : onTap,
        ),
      );
}
