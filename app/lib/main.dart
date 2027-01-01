import 'dart:async';
import 'dart:convert';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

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
  static bool get configured => revenueCatKey.isNotEmpty;

  static Future<void> initialize() async {
    if (!configured) return;
    await Purchases.configure(PurchasesConfiguration(revenueCatKey));
  }

  static Future<bool> isPro() async {
    if (!configured) return false;
    final info = await Purchases.getCustomerInfo();
    return info.entitlements.active.containsKey(proEntitlement);
  }

  static Future<void> restore() async {
    if (configured) {
      await Purchases.restorePurchases();
    }
  }

  static Future<void> purchase(PackageType type) async {
    if (!configured) {
      throw StateError('Abonelik satışı bu sürümde henüz yapılandırılmadı.');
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

/// Video credits and the two-step "2 rewarded ads = +1 credit" progress.
class CreditStore {
  static const _creditsKey = 'credits';
  static const _adProgressKey = 'adProgress';
  static const _pendingKey = 'pendingJob';

  static Future<int> credits() async =>
      (await SharedPreferences.getInstance()).getInt(_creditsKey) ?? 1;

  static Future<int> adProgress() async =>
      (await SharedPreferences.getInstance()).getInt(_adProgressKey) ?? 0;

  /// Call once per earned reward. Returns true when a credit was added.
  static Future<bool> recordRewardedAd() async {
    final prefs = await SharedPreferences.getInstance();
    if ((prefs.getInt(_adProgressKey) ?? 0) == 0) {
      await prefs.setInt(_adProgressKey, 1);
      return false;
    }
    await prefs.setInt(_adProgressKey, 0);
    await prefs.setInt(_creditsKey, (prefs.getInt(_creditsKey) ?? 1) + 1);
    return true;
  }

  static Future<String?> pendingJob() async =>
      (await SharedPreferences.getInstance()).getString(_pendingKey)?.split(':').first;

  /// Remembers the job (so it survives an app restart) and charges non-PRO users.
  static Future<void> startJob(String jobId, {required bool charge}) async {
    final prefs = await SharedPreferences.getInstance();
    if (charge) {
      await prefs.setInt(_creditsKey, (prefs.getInt(_creditsKey) ?? 1) - 1);
    }
    await prefs.setString(_pendingKey, '$jobId:${charge ? 1 : 0}');
  }

  /// Closes the pending job, refunding its credit on failure. Safe to call twice.
  static Future<void> finishJob({required bool success}) async {
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getString(_pendingKey);
    if (pending == null) return;
    await prefs.remove(_pendingKey);
    if (!success && pending.endsWith(':1')) {
      await prefs.setInt(_creditsKey, (prefs.getInt(_creditsKey) ?? 1) + 1);
    }
  }
}

class GitHubSettings {
  const GitHubSettings({this.token = '', this.owner = defaultOwner, this.repo = defaultRepo});
  static const defaultOwner = 'mrtgklp2313';
  static const defaultRepo = 'shorts-studio-ai';
  final String token;
  final String owner;
  final String repo;

  static Future<GitHubSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return GitHubSettings(
      token: prefs.getString('github_token') ?? '',
      owner: prefs.getString('github_owner') ?? defaultOwner,
      repo: prefs.getString('github_repo') ?? defaultRepo,
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('github_token', token);
    await prefs.setString('github_owner', owner);
    await prefs.setString('github_repo', repo);
  }
}

class GitHubException implements Exception {
  const GitHubException(this.message);
  final String message;

  @override
  String toString() => message;
}

class GitHubActionsService {
  GitHubActionsService(
    this.settings, {
    http.Client? client,
    this.pollInterval = const Duration(seconds: 10),
    this.timeout = const Duration(minutes: 45),
  }) : _client = client ?? http.Client();

  final GitHubSettings settings;
  final http.Client _client;
  final Duration pollInterval;
  final Duration timeout;

  Map<String, String> get _headers => {
        'Accept': 'application/vnd.github+json',
        'Authorization': 'Bearer ${settings.token}',
        'X-GitHub-Api-Version': '2022-11-28',
      };

  Uri _api(String path, [Map<String, String>? query]) => Uri.https(
        'api.github.com',
        '/repos/${settings.owner}/${settings.repo}/actions/$path',
        query,
      );

  Uri videoUrl(String jobId) => Uri.https(
        'raw.githubusercontent.com',
        '/${settings.owner}/${settings.repo}/renders/renders/$jobId.mp4',
      );

  Future<void> dispatch({
    required String jobId,
    required String topic,
    required String mode,
    required String voice,
    required bool music,
  }) async {
    final response = await _client
        .post(
          _api('workflows/generate_shorts.yml/dispatches'),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: jsonEncode({
            'ref': 'main',
            'inputs': {
              'job_id': jobId,
              'topic': topic,
              'mode': mode,
              'voice': voice,
              'background_music': music.toString(),
            },
          }),
        )
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 204 && response.statusCode != 200) {
      throw GitHubException(
        'Üretim başlatılamadı (${response.statusCode}). Token yetkilerini ve depo ayarlarını kontrol et.',
      );
    }
  }

  /// Returns null on temporary problems so that polling simply continues.
  Future<Map<String, dynamic>?> _get(Uri uri) async {
    final http.Response response;
    try {
      response = await _client.get(uri, headers: _headers).timeout(const Duration(seconds: 30));
    } on Exception {
      return null;
    }
    if (response.statusCode == 401 || response.statusCode == 404) {
      throw GitHubException(
        'GitHub erişimi reddedildi (${response.statusCode}). Bağlantı ayarlarını kontrol et.',
      );
    }
    if (response.statusCode != 200) return null;
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// The highest workflow step ("1.", "2." or "3.") that has started.
  Future<int> _stage(int runId) async {
    final data = await _get(_api('runs/$runId/jobs'));
    var stage = 1;
    for (final job in (data?['jobs'] as List<dynamic>? ?? [])) {
      for (final step in (job['steps'] as List<dynamic>? ?? [])) {
        final number = RegExp(r'^([123])\.').firstMatch(step['name'] as String)?.group(1);
        final started = step['status'] == 'in_progress' || step['status'] == 'completed';
        if (number != null && started && int.parse(number) > stage) stage = int.parse(number);
      }
    }
    return stage;
  }

  Future<bool> _videoExists(String jobId) async {
    try {
      final response = await _client.head(videoUrl(jobId)).timeout(const Duration(seconds: 30));
      return response.statusCode == 200;
    } on Exception {
      return false;
    }
  }

  /// Polls until the run for [jobId] ends. Returns true only if it succeeded.
  Future<bool> waitForCompletion(String jobId, {required void Function(int stage) onStage}) async {
    final deadline = DateTime.now().add(timeout);
    int? runId;
    var misses = 0;
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(pollInterval);
      Map<String, dynamic>? run;
      if (runId == null) {
        final data = await _get(_api('runs', {'event': 'workflow_dispatch', 'per_page': '5'}));
        for (final item in (data?['workflow_runs'] as List<dynamic>? ?? [])) {
          if (item['display_title'] == 'Generate Shorts $jobId') {
            run = item as Map<String, dynamic>;
            runId = run['id'] as int;
          }
        }
        // A resumed job may have dropped out of the latest runs. Wait before probing,
        // because the raw file CDN can cache "not found" for a few minutes.
        if (data != null && run == null && ++misses % 12 == 0 && await _videoExists(jobId)) {
          return true;
        }
      } else {
        run = await _get(_api('runs/$runId'));
      }
      if (run == null) continue;
      if (run['status'] == 'completed') return run['conclusion'] == 'success';
      if (run['status'] == 'in_progress') onStage(await _stage(runId!));
    }
    return false;
  }
}

class StudioScreen extends StatefulWidget {
  const StudioScreen({super.key});

  @override
  State<StudioScreen> createState() => _StudioScreenState();
}

class _StudioScreenState extends State<StudioScreen> {
  final _topicController = TextEditingController();
  String _mode = 'stok_video';
  String _voice = 'tr-TR-EmelNeural';
  int _credits = 1;
  int _adProgress = 0;
  String? _adBanner;
  bool _adBusy = false;
  bool _music = true;
  bool _busy = false;
  bool _pro = false;
  int? _stage;
  String? _error;
  String? _pendingJob;
  String? _videoJob;
  Uri? _videoUrl;

  static const _ideas = [
    'Ahtapotların üç kalbi olmasının şaşırtıcı nedeni',
    'Ay’da bir gün neden iki hafta sürüyor?',
    'Bir günlüğüne görünmez olsaydın ne olurdu?',
  ];

  static const _stages = [
    '1. Senaryo hazırlanıyor...',
    '2. Seslendirme ve sahneler oluşturuluyor...',
    '3. Video birleştiriliyor...',
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    await _loadAccount();
    // Resume a generation that was still running when the app was closed.
    final jobId = await CreditStore.pendingJob();
    final settings = await GitHubSettings.load();
    if (jobId == null || !mounted || _busy) return;
    await _monitor(GitHubActionsService(settings), jobId);
  }

  Future<void> _loadAccount() async {
    var pro = false;
    try {
      pro = await SubscriptionService.isPro();
    } catch (e) {
      debugPrint('PRO status unavailable: $e');
    }
    final credits = await CreditStore.credits();
    final adProgress = await CreditStore.adProgress();
    if (!mounted) return;
    setState(() {
      _credits = credits;
      _adProgress = adProgress;
      _pro = pro;
    });
  }

  /// Shows exactly one ad per tap; the second ad always needs another tap.
  Future<void> _watchAd() async {
    if (_adBusy) return;
    setState(() => _adBusy = true);
    try {
      if (!await RewardedAdService.show()) {
        _message('Reklam tamamlanamadı. İnternet bağlantını kontrol edip tekrar dene.');
        return;
      }
      final awarded = await CreditStore.recordRewardedAd();
      await _loadAccount();
      if (mounted) {
        setState(() => _adBanner = awarded ? 'Tebrikler! +1 Video Kredisi eklendi' : null);
      }
    } finally {
      if (mounted) setState(() => _adBusy = false);
    }
  }

  Future<GitHubSettings?> _openSettings() async {
    final current = await GitHubSettings.load();
    if (!mounted) return null;
    final saved = await showDialog<GitHubSettings>(
      context: context,
      builder: (_) => GitHubSettingsDialog(initial: current),
    );
    await saved?.save();
    return saved;
  }

  Future<void> _createVideo() async {
    final topic = _topicController.text.trim();
    if (_busy) return;
    setState(() => _busy = true);
    try {
      var settings = await GitHubSettings.load();
      // Only one job at a time, otherwise its refund information would be lost.
      final pending = await CreditStore.pendingJob();
      if (pending != null) {
        await _monitor(GitHubActionsService(settings), pending);
        return;
      }
      if (topic.isEmpty) {
        _message('Önce konu veya hikâyeni yaz.');
        return;
      }
      if (!_pro && _credits < 1) {
        _message('Üretim kredin kalmadı. Reklam izleyebilir veya PRO’ya geçebilirsin.');
        return;
      }
      if (settings.token.isEmpty) {
        final saved = await _openSettings();
        if (saved == null || saved.token.isEmpty) return;
        settings = saved;
      }
      final service = GitHubActionsService(settings);
      final jobId = DateTime.now().millisecondsSinceEpoch.toString();
      await CreditStore.startJob(jobId, charge: !_pro);
      await _loadAccount();
      if (mounted) {
        setState(() {
          _error = null;
          _videoUrl = null;
          _stage = 1;
        });
      }
      try {
        await service.dispatch(jobId: jobId, topic: topic, mode: _mode, voice: _voice, music: _music);
      } catch (error) {
        await _fail(error is GitHubException ? error.message : 'GitHub’a bağlanılamadı.');
        return;
      }
      await _monitor(service, jobId);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _monitor(GitHubActionsService service, String jobId) async {
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _pendingJob = jobId;
      _stage ??= 1;
    });
    try {
      final success = await service.waitForCompletion(
        jobId,
        onStage: (stage) {
          if (mounted) setState(() => _stage = stage);
        },
      );
      if (!success) {
        await _fail('Video üretimi başarısız oldu. Tekrar deneyebilirsin.');
        return;
      }
      await CreditStore.finishJob(success: true);
      if (mounted) {
        setState(() {
          _pendingJob = null;
          _stage = null;
          _videoJob = jobId;
          _videoUrl = service.videoUrl(jobId);
        });
      }
    } on GitHubException catch (error) {
      // The run may still succeed, so keep the job pending instead of refunding.
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _fail(String message) async {
    await CreditStore.finishJob(success: false);
    await _loadAccount();
    if (!mounted) return;
    setState(() {
      _pendingJob = null;
      _stage = null;
      _error = _pro ? message : '$message Kredin iade edildi.';
    });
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
          Center(child: Text(_pro ? 'Sınırsız' : '$_credits kredi')),
          IconButton(
            tooltip: 'PRO abonelik',
            onPressed: _openPaywall,
            icon: Badge(
              isLabelVisible: _pro,
              label: const Text('PRO'),
              child: const Icon(Icons.workspace_premium, color: Color(0xFFF4C95D)),
            ),
          ),
          IconButton(
            tooltip: 'GitHub Bağlantı Ayarları',
            onPressed: _openSettings,
            icon: const Icon(Icons.settings),
          ),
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
                ButtonSegment(value: 'cizgi_film', label: Text('Çizgi film'), icon: Icon(Icons.auto_awesome)),
              ],
              selected: {_mode},
              onSelectionChanged: (value) => setState(() => _mode = value.first),
            ),
            const SizedBox(height: 22),
            _sectionTitle('Seslendirmen'),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'tr-TR-EmelNeural', label: Text('Emel · Hikâye')),
                ButtonSegment(value: 'tr-TR-AhmetNeural', label: Text('Ahmet · Bilgi')),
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
              label: Text(_busy ? 'Video hazırlanıyor...' : 'Videoyu Oluştur'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54)),
            ),
            if (!_pro) ...[
              const SizedBox(height: 10),
              if (_adProgress == 1 || _adBanner != null)
                Card(
                  color: Theme.of(context).colorScheme.primaryContainer,
                  child: ListTile(
                    leading: const Icon(Icons.celebration),
                    title: Text(_adProgress == 1 ? 'Harika! +1 Kredi için son 1 reklam kaldı (1/2)' : _adBanner!),
                  ),
                ),
              FilledButton.tonalIcon(
                onPressed: _busy || _adBusy ? null : _watchAd,
                icon: const Icon(Icons.ondemand_video),
                label: Text(_adProgress == 0
                    ? 'Reklam İzle (1/2) • +1 Kredi İçin'
                    : '2. Reklamı İzle & +1 Kredi Kazan (2/2)'),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54)),
              ),
            ],
            if (_stage != null) ...[
              const SizedBox(height: 20),
              _progressCard(),
            ],
            if (_error != null) ...[
              const SizedBox(height: 20),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.error_outline, color: Colors.redAccent),
                  title: Text(_error!),
                  trailing: TextButton(
                    onPressed: _busy ? null : _createVideo,
                    child: Text(_pendingJob == null ? 'Tekrar dene' : 'Kontrol et'),
                  ),
                ),
              ),
            ],
            if (_videoUrl != null) ...[
              const SizedBox(height: 16),
              VideoPreview(url: _videoUrl!, jobId: _videoJob!, key: ValueKey(_videoJob)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _progressCard() => Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            children: [
              for (var step = 1; step <= _stages.length; step++)
                ListTile(
                  dense: true,
                  leading: step < _stage!
                      ? const Icon(Icons.check_circle, color: Colors.greenAccent)
                      : step == _stage && _busy
                          ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.radio_button_unchecked),
                  title: Text(_stages[step - 1]),
                ),
            ],
          ),
        ),
      );

  Widget _sectionTitle(String title) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      );
}

class GitHubSettingsDialog extends StatefulWidget {
  const GitHubSettingsDialog({required this.initial, super.key});
  final GitHubSettings initial;

  @override
  State<GitHubSettingsDialog> createState() => _GitHubSettingsDialogState();
}

class _GitHubSettingsDialogState extends State<GitHubSettingsDialog> {
  late final _token = TextEditingController(text: widget.initial.token);
  late final _owner = TextEditingController(text: widget.initial.owner);
  late final _repo = TextEditingController(text: widget.initial.repo);

  @override
  void dispose() {
    _token.dispose();
    _owner.dispose();
    _repo.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('GitHub Bağlantı Ayarları'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _token,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'Personal Access Token',
                  hintText: 'ghp_...',
                  helperText: 'Yalnızca bu cihazda saklanır.',
                ),
              ),
              const SizedBox(height: 10),
              TextField(controller: _owner, decoration: const InputDecoration(labelText: 'Depo sahibi')),
              const SizedBox(height: 10),
              TextField(controller: _repo, decoration: const InputDecoration(labelText: 'Depo adı')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Vazgeç')),
          FilledButton(
            onPressed: () => Navigator.pop(
              context,
              GitHubSettings(
                token: _token.text.trim(),
                owner: _owner.text.trim().isEmpty ? GitHubSettings.defaultOwner : _owner.text.trim(),
                repo: _repo.text.trim().isEmpty ? GitHubSettings.defaultRepo : _repo.text.trim(),
              ),
            ),
            child: const Text('Kaydet'),
          ),
        ],
      );
}

class VideoPreview extends StatefulWidget {
  const VideoPreview({required this.url, required this.jobId, super.key});
  final Uri url;
  final String jobId;

  @override
  State<VideoPreview> createState() => _VideoPreviewState();
}

class _VideoPreviewState extends State<VideoPreview> {
  VideoPlayerController? _controller;
  bool _failed = false;
  bool _sharing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  /// A freshly pushed file can take a moment to appear, so retry a few times.
  Future<void> _initialize() async {
    if (_failed) setState(() => _failed = false);
    for (var attempt = 0; attempt < 6 && mounted; attempt++) {
      final controller = VideoPlayerController.networkUrl(widget.url);
      try {
        await controller.initialize();
        await controller.setLooping(true);
        if (!mounted) {
          await controller.dispose();
          return;
        }
        setState(() => _controller = controller);
        return;
      } catch (error) {
        await controller.dispose();
        await Future<void>.delayed(const Duration(seconds: 10));
      }
    }
    if (mounted) setState(() => _failed = true);
  }

  Future<void> _share() async {
    setState(() => _sharing = true);
    final client = http.Client();
    try {
      final response = await client.send(http.Request('GET', widget.url));
      if (response.statusCode != 200) {
        throw HttpException('Video indirilemedi (${response.statusCode}).');
      }
      final directory = await getApplicationDocumentsDirectory();
      final file = File('${directory.path}/shorts_${widget.jobId}.mp4');
      await response.stream.pipe(file.openWrite());
      await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: 'video/mp4')]));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Video paylaşılamadı: $error')));
      }
    } finally {
      client.close();
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Column(
      children: [
        if (controller != null) ...[
          AspectRatio(
            aspectRatio: controller.value.aspectRatio,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: VideoPlayer(controller),
            ),
          ),
          const SizedBox(height: 8),
          IconButton.filled(
            onPressed: () => setState(() {
              controller.value.isPlaying ? controller.pause() : controller.play();
            }),
            icon: Icon(controller.value.isPlaying ? Icons.pause : Icons.play_arrow),
          ),
        ] else if (_failed)
          TextButton.icon(
            onPressed: _initialize,
            icon: const Icon(Icons.refresh),
            label: const Text('Video yüklenemedi. Tekrar dene'),
          )
        else
          const AspectRatio(aspectRatio: 9 / 16, child: Center(child: CircularProgressIndicator())),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: _sharing ? null : _share,
          icon: const Icon(Icons.share),
          label: Text(_sharing ? 'İndiriliyor...' : 'Videoyu İndir / Paylaş'),
        ),
      ],
    );
  }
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
            const Text('Reklamsız ve sınırsız video üretimi.', textAlign: TextAlign.center),
            const SizedBox(height: 28),
            _plan('Aylık PRO', '99,00 TL / Ay', null, () => _buy(PackageType.monthly)),
            const SizedBox(height: 12),
            _plan('Yıllık PRO', '499,00 TL / Yıl', '%58 tasarruf · En popüler', () => _buy(PackageType.annual)),
            const SizedBox(height: 18),
            if (!SubscriptionService.configured)
              const Text('Abonelik satışı bu sürümde henüz yapılandırılmadı.', textAlign: TextAlign.center),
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
