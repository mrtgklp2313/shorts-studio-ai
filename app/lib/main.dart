import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:purchases_flutter/purchases_flutter.dart';

import 'commerce.dart';
import 'github_actions.dart';

void main() => runApp(const StudioApp());

class StudioApp extends StatelessWidget {
  const StudioApp({super.key, this.actionsFactory, this.commerce});
  final GitHubActions Function(StudioConfig)? actionsFactory;
  final Commerce? commerce;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Shorts Studio',
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xff7254eb), brightness: Brightness.dark),
          useMaterial3: true,
        ),
        home: StudioScreen(actionsFactory: actionsFactory, commerce: commerce),
      );
}

class StudioScreen extends StatefulWidget {
  const StudioScreen({super.key, this.actionsFactory, this.commerce});
  final GitHubActions Function(StudioConfig)? actionsFactory;
  final Commerce? commerce;

  @override
  State<StudioScreen> createState() => _StudioScreenState();
}

class _StudioScreenState extends State<StudioScreen> {
  final _owner = TextEditingController();
  final _repo = TextEditingController();
  final _workflow = TextEditingController(text: 'generate_shorts.yml');
  final _ref = TextEditingController(text: 'main');
  final _token = TextEditingController();
  final _topic = TextEditingController();
  final _platform = const MethodChannel('shorts_studio/preview');
  String _mode = 'stok_video';
  String _voice = 'Emel';
  bool _music = true;
  bool _demoSubscription = false;
  bool _clientEntitlement = false;
  int _adRewards = 0;
  late final Commerce _commerce;
  bool _busy = false;
  bool _polling = false;
  String? _jobId;
  String? _message;
  WorkflowRun? _run;
  GitHubActions? _actions;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _commerce = widget.commerce ?? Commerce();
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final controller in [_owner, _repo, _workflow, _ref, _token, _topic]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _dispatch() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final config = StudioConfig(
        owner: _owner.text.trim(),
        repo: _repo.text.trim(),
        workflow: _workflow.text.trim(),
        ref: _ref.text.trim(),
        token: _token.text.trim(),
      );
      final actions =
          widget.actionsFactory?.call(config) ?? GitHubActions(config);
      final id = actions.newJobId();
      await actions.dispatch(
          StudioInputs(
              topic: _topic.text.trim(),
              mode: _mode,
              voice: _voice,
              music: _music),
          id);
      if (!mounted) return;
      _timer?.cancel();
      setState(() {
        _actions = actions;
        _jobId = id;
        _run = null;
        _message = 'İstek gönderildi; işin görünmesi biraz sürebilir.';
      });
      _timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => _message = 'Gönderilemedi: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() async {
    if (_polling || _actions == null || _jobId == null) return;
    _polling = true;
    final actions = _actions!;
    final jobId = _jobId!;
    try {
      final run = await actions.findRun(jobId);
      if (!mounted || jobId != _jobId) return;
      setState(() {
        _run = run;
        _message = run == null ? 'İş henüz bulunamadı. Tekrar deneyin.' : null;
      });
      if (run?.status == 'completed') _timer?.cancel();
    } catch (e) {
      if (mounted && jobId == _jobId) {
        setState(() => _message = 'Durum alınamadı: $e');
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _download({required bool save}) async {
    if (_actions == null || _run == null) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final Uint8List zip = await _actions!.downloadArtifact(_run!.id);
      if (save) {
        final status = await _platform.invokeMethod<String>('saveArchive', zip);
        if (status != 'saved' && status != 'cancelled') {
          throw StateError('Kaydetme sonucu alınamadı.');
        }
        if (mounted) {
          setState(() => _message = status == 'saved'
              ? 'Video seçtiğiniz konuma kaydedildi.'
              : 'Kaydetme iptal edildi.');
        }
      } else {
        await _platform.invokeMethod<void>('previewArchive', zip);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _message =
            save ? 'Video kaydedilemedi: $e' : 'Video açılamadı: $e');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _adDemo() => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Reklam demosu'),
          content: const Text(
              'Reklam ağı bağlı değil. Bu demo reklam göstermez ve ödül veya kredi vermez.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Tamam'))
          ],
        ),
      );

  Future<void> _showAd() async {
    if (!_commerce.adsConfigured) {
      _adDemo();
      return;
    }
    setState(() => _busy = true);
    try {
      final earned = await _commerce.showRewardedAd();
      if (mounted) {
        setState(() {
          if (earned) _adRewards++;
          _message = earned
              ? 'Reklam tamamlandı; yerel demo ödülü alındı.'
              : 'Ödül kazanılmadı.';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _message = 'Reklam gösterilemedi: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _purchase() async {
    setState(() => _busy = true);
    try {
      final packages = await _commerce.offerings();
      if (!mounted) return;
      if (packages.isEmpty)
        throw StateError('Satın alınabilir paket bulunamadı.');
      final selected = await showDialog<Package>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Abonelik seçin'),
          children: [
            for (final package in packages)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, package),
                child: Text(
                    '${package.storeProduct.title} — ${package.storeProduct.priceString}'),
              ),
          ],
        ),
      );
      if (selected == null) return;
      final active = await _commerce.purchase(selected);
      if (mounted)
        setState(() {
          _clientEntitlement = active;
          _message = active
              ? 'Abonelik istemcide etkin görünüyor; sunucu doğrulaması bağlı değil.'
              : 'Etkin abonelik bulunamadı.';
        });
    } catch (e) {
      if (mounted) setState(() => _message = 'Satın alma tamamlanamadı: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    setState(() => _busy = true);
    try {
      final active = await _commerce.restore();
      if (mounted)
        setState(() {
          _clientEntitlement = active;
          _message = active
              ? 'Abonelik istemcide etkin görünüyor; sunucu doğrulaması bağlı değil.'
              : 'Geri yüklenecek etkin abonelik yok.';
        });
    } catch (e) {
      if (mounted) setState(() => _message = 'Geri yüklenemedi: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Shorts Studio'),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Center(
              child: Text('Demo ödül: $_adRewards\nPRO: doğrulanmadı',
                  textAlign: TextAlign.end,
                  style: Theme.of(context).textTheme.labelSmall),
            ),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text('Fikrinden videoya',
                  style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 8),
              const Text('GitHub Actions iş akışınızla kısa video üretin.'),
              const SizedBox(height: 20),
              TextField(
                  controller: _topic,
                  decoration: const InputDecoration(
                      labelText: 'Konu başlığı', border: OutlineInputBorder())),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                for (final idea in [
                  'Uzayın gizemleri',
                  'Tarihten ilginç bilgiler',
                  'Okyanus canlıları',
                ])
                  ActionChip(
                    label: Text(idea),
                    onPressed: () {
                      _topic.text = idea;
                      _topic.selection =
                          TextSelection.collapsed(offset: idea.length);
                    },
                  ),
              ]),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                value: _mode,
                decoration: const InputDecoration(
                    labelText: 'Video modu', border: OutlineInputBorder()),
                items: const [
                  DropdownMenuItem(
                      value: 'stok_video', child: Text('Stok video')),
                  DropdownMenuItem(
                      value: 'yerel_gorseller', child: Text('Yerel görseller')),
                ],
                onChanged: (value) => setState(() => _mode = value!),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                value: _voice,
                decoration: const InputDecoration(
                    labelText: 'Ses', border: OutlineInputBorder()),
                items: const [
                  DropdownMenuItem(value: 'Emel', child: Text('Emel')),
                  DropdownMenuItem(value: 'Ahmet', child: Text('Ahmet')),
                ],
                onChanged: (value) => setState(() => _voice = value!),
              ),
              SwitchListTile(
                title: const Text('Arka plan müziği'),
                value: _music,
                onChanged: (value) => setState(() => _music = value),
              ),
              Card(
                child: Column(children: [
                  const ListTile(
                    title: Text('Örnek planlar: 99 TL/ay · 499 TL/yıl'),
                    subtitle: Text(
                        'Yıllık plan, 12 aylık 99 TL üzerinden yaklaşık %58 tasarruf örneğidir. '
                        'Gerçek fiyat ve koşullar satın alma ekranındaki mağaza bilgilerine bağlıdır.'),
                  ),
                  if (!_commerce.subscriptionsConfigured)
                    SwitchListTile(
                      title: const Text('Abonelik demosu'),
                      subtitle: const Text(
                          'Yalnızca arayüz demosu; PRO yetkisi veya satın alma sağlamaz.'),
                      value: _demoSubscription,
                      onChanged: (value) =>
                          setState(() => _demoSubscription = value),
                    )
                  else ...[
                    ListTile(
                      title: const Text('Abonelik'),
                      subtitle: Text(_clientEntitlement
                          ? 'İstemcide etkin görünüyor; PRO sunucuda doğrulanmadı.'
                          : 'PRO yetkisi sunucuda doğrulanmadı.'),
                    ),
                    Wrap(children: [
                      TextButton(
                          onPressed: _busy ? null : _purchase,
                          child: const Text('Abonelikleri gör')),
                      TextButton(
                          onPressed: _busy ? null : _restore,
                          child: const Text('Satın alımları geri yükle')),
                    ]),
                  ],
                  TextButton(
                    onPressed: _busy ? null : _showAd,
                    child: Text(_commerce.adsConfigured
                        ? 'Ödüllü reklam izle (yerel demo: $_adRewards)'
                        : 'Reklam demosunu gör'),
                  ),
                ]),
              ),
              const SizedBox(height: 12),
              ExpansionTile(
                initiallyExpanded: true,
                title: const Text('GitHub bağlantısı'),
                subtitle:
                    const Text('Token yalnızca bu oturumda bellekte tutulur.'),
                children: [
                  TextField(
                      controller: _owner,
                      decoration: const InputDecoration(labelText: 'Owner')),
                  TextField(
                      controller: _repo,
                      decoration:
                          const InputDecoration(labelText: 'Repository')),
                  TextField(
                      controller: _workflow,
                      decoration: const InputDecoration(
                          labelText: 'Workflow dosyası veya ID')),
                  TextField(
                      controller: _ref,
                      decoration:
                          const InputDecoration(labelText: 'Branch veya tag')),
                  TextField(
                      controller: _token,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration:
                          const InputDecoration(labelText: 'GitHub token')),
                  const SizedBox(height: 12),
                ],
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _busy ? null : _dispatch,
                icon: const Icon(Icons.movie_creation_outlined),
                label: const Text('Video oluştur'),
              ),
              if (_busy) const LinearProgressIndicator(),
              if (_jobId != null) ...[
                const SizedBox(height: 20),
                SelectableText('İş ID: $_jobId'),
                Text(_run == null
                    ? 'Durum: bekleniyor'
                    : 'Durum: ${_run!.status}${_run!.conclusion == null ? '' : ' / ${_run!.conclusion}'}'),
                TextButton.icon(
                    onPressed: _refresh,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Durumu yenile')),
                if (_run?.status == 'completed' &&
                    _run?.conclusion == 'success')
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _download(save: false),
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Videoyu indir ve önizle'),
                  ),
                if (_run?.status == 'completed' &&
                    _run?.conclusion == 'success')
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _download(save: true),
                    icon: const Icon(Icons.save_alt),
                    label: const Text('Videoyu kaydet'),
                  ),
              ],
              if (_message != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: SelectableText(_message!),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
