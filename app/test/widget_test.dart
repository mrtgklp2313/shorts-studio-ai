import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shorts_studio_ai/commerce.dart';
import 'package:shorts_studio_ai/github_actions.dart';
import 'package:shorts_studio_ai/main.dart';

class FakeCommerce extends Commerce {
  @override
  bool get adsConfigured => true;
  @override
  bool get subscriptionsConfigured => false;
  bool earned = false;
  @override
  Future<bool> showRewardedAd() async => earned;
}

class FakeSubscriptionCommerce extends Commerce {
  @override
  bool get adsConfigured => false;
  @override
  bool get subscriptionsConfigured => true;
  @override
  Future<bool> restore() async => true;
}

class CompletedActions extends GitHubActions {
  CompletedActions()
      : super(const StudioConfig(
            owner: 'owner',
            repo: 'repo',
            workflow: 'generate_shorts.yml',
            ref: 'main',
            token: 'test-token'));

  @override
  String newJobId() => 'job1';
  @override
  Future<void> dispatch(StudioInputs inputs, String jobId) async {}
  @override
  Future<WorkflowRun?> findRun(String jobId) async =>
      const WorkflowRun(1, 'completed', 'success', '');
  @override
  Future<Uint8List> downloadArtifact(int runId) async =>
      Uint8List.fromList([1, 2, 3]);
}

void main() {
  testWidgets('defaults to the generation workflow and sample ideas fill topic',
      (tester) async {
    await tester.pumpWidget(const StudioApp());
    await tester.tap(find.text('Uzayın gizemleri'));
    final topic = find.byWidgetPredicate((widget) =>
        widget is TextField && widget.decoration?.labelText == 'Konu başlığı');
    expect(
        tester.widget<TextField>(topic).controller!.text, 'Uzayın gizemleri');
    final workflow = find.byWidgetPredicate((widget) =>
        widget is TextField &&
        widget.decoration?.labelText == 'Workflow dosyası veya ID');
    await tester.scrollUntilVisible(workflow, 300);
    expect(tester.widget<TextField>(workflow).controller!.text,
        'generate_shorts.yml');
    expect(find.textContaining('PRO: doğrulanmadı'), findsOneWidget);
  });

  testWidgets('plan prices are examples, not promised store prices',
      (tester) async {
    await tester.pumpWidget(const StudioApp());
    await tester.scrollUntilVisible(find.textContaining('99 TL/ay'), 200);
    expect(find.textContaining('499 TL/yıl'), findsOneWidget);
    expect(find.textContaining('%58 tasarruf'), findsOneWidget);
    expect(find.textContaining('Gerçek fiyat'), findsOneWidget);
  });

  testWidgets('client-reported subscription does not show verified PRO',
      (tester) async {
    await tester.pumpWidget(StudioApp(commerce: FakeSubscriptionCommerce()));
    final restore = find.text('Satın alımları geri yükle');
    await tester.scrollUntilVisible(restore, 200);
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(find.textContaining('İstemcide etkin görünüyor'), findsOneWidget);
    expect(find.textContaining('PRO: doğrulanmadı'), findsOneWidget);
  });

  testWidgets('unconfigured ad and subscription demos grant no benefit',
      (tester) async {
    await tester.pumpWidget(const StudioApp());
    await tester.scrollUntilVisible(find.text('Abonelik demosu'), 200);
    await tester.tap(find.text('Abonelik demosu'));
    await tester.pump();
    expect(find.textContaining('PRO yetkisi veya satın alma sağlamaz'),
        findsOneWidget);
    await tester.tap(find.text('Reklam demosunu gör'));
    await tester.pumpAndSettle();
    expect(find.textContaining('ödül veya kredi vermez'), findsOneWidget);
  });

  testWidgets('only a completed rewarded ad increases the local counter',
      (tester) async {
    final commerce = FakeCommerce();
    await tester.pumpWidget(StudioApp(commerce: commerce));
    await tester.scrollUntilVisible(
        find.textContaining('Ödüllü reklam izle'), 200);
    await tester.tap(find.textContaining('Ödüllü reklam izle'));
    await tester.pumpAndSettle();
    expect(find.textContaining('yerel demo: 0'), findsOneWidget);
    commerce.earned = true;
    await tester.tap(find.textContaining('Ödüllü reklam izle'));
    await tester.pumpAndSettle();
    expect(find.textContaining('yerel demo: 1'), findsOneWidget);
    expect(find.textContaining('Demo ödül: 1'), findsOneWidget);
  });

  testWidgets('saving reports success, cancellation and errors',
      (tester) async {
    const channel = MethodChannel('shorts_studio/preview');
    Object? response = 'saved';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'saveArchive');
      if (response is PlatformException) throw response as PlatformException;
      return response;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    await tester
        .pumpWidget(StudioApp(actionsFactory: (_) => CompletedActions()));
    await tester.scrollUntilVisible(find.text('Video oluştur'), 300);
    await tester.tap(find.text('Video oluştur'));
    await tester.pumpAndSettle();
    final save = find.text('Videoyu kaydet');
    await tester.scrollUntilVisible(save, 200);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.textContaining('seçtiğiniz konuma kaydedildi'), findsOneWidget);
    response = 'cancelled';
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Kaydetme iptal edildi.'), findsOneWidget);
    response = PlatformException(code: 'SAVE_FAILED', message: 'Disk dolu');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.textContaining('Video kaydedilemedi'), findsOneWidget);
    response = null;
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.textContaining('Kaydetme sonucu alınamadı'), findsOneWidget);
  });
}
