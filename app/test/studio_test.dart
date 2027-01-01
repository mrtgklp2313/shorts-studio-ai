import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shorts_studio_ai/main.dart';

GitHubActionsService service(Future<http.Response> Function(http.Request) handler) =>
    GitHubActionsService(
      const GitHubSettings(token: 'test'),
      client: MockClient(handler),
      pollInterval: Duration.zero,
      timeout: const Duration(seconds: 1),
    );

http.Response jsonResponse(Object body) => http.Response(jsonEncode(body), 200);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('two rewarded ads add exactly one credit', () async {
    expect(await CreditStore.recordRewardedAd(), isFalse);
    expect(await CreditStore.adProgress(), 1);
    expect(await CreditStore.credits(), 1);
    expect(await CreditStore.recordRewardedAd(), isTrue);
    expect(await CreditStore.adProgress(), 0);
    expect(await CreditStore.credits(), 2);
  });

  test('a failed job is refunded only once', () async {
    await CreditStore.startJob('1', charge: true);
    expect(await CreditStore.credits(), 0);
    expect(await CreditStore.pendingJob(), '1');
    await CreditStore.finishJob(success: false);
    await CreditStore.finishJob(success: false);
    expect(await CreditStore.credits(), 1);
    expect(await CreditStore.pendingJob(), isNull);
  });

  test('dispatch sends the workflow inputs', () async {
    late http.Request sent;
    await service((request) async {
      sent = request;
      return http.Response('', 204);
    }).dispatch(jobId: '7', topic: 'Konu', mode: 'cizgi_film', voice: 'tr-TR-AhmetNeural', music: false);
    expect(sent.headers['Authorization'], endsWith(' test'));
    expect(sent.headers['Authorization'], startsWith('Bear'));
    expect(sent.url.path,
        '/repos/mrtgklp2313/shorts-studio-ai/actions/workflows/generate_shorts.yml/dispatches');
    expect((jsonDecode(sent.body) as Map)['inputs'], {
      'job_id': '7',
      'topic': 'Konu',
      'mode': 'cizgi_film',
      'voice': 'tr-TR-AhmetNeural',
      'background_music': 'false',
    });
  });

  for (final conclusion in ['success', 'failure']) {
    test('polling reports a $conclusion run', () async {
      final actions = service((request) async => jsonResponse({
            'workflow_runs': [
              {'id': 1, 'display_title': 'Generate Shorts 7', 'status': 'completed', 'conclusion': conclusion},
            ],
          }));
      expect(await actions.waitForCompletion('7', onStage: (_) {}), conclusion == 'success');
    });
  }

  test('polling reports the current workflow step', () async {
    var polls = 0;
    final stages = <int>[];
    final actions = service((request) async {
      if (request.url.path.endsWith('/jobs')) {
        return jsonResponse({
          'jobs': [
            {
              'steps': [
                {'name': '1. Script', 'status': 'completed'},
                {'name': '2. Voice and scenes', 'status': 'in_progress'},
                {'name': '3. Render', 'status': 'pending'},
              ],
            },
          ],
        });
      }
      final run = {
        'id': 1,
        'display_title': 'Generate Shorts 7',
        'status': polls++ == 0 ? 'in_progress' : 'completed',
        'conclusion': 'success',
      };
      return request.url.path.endsWith('/runs') ? jsonResponse({'workflow_runs': [run]}) : jsonResponse(run);
    });
    expect(await actions.waitForCompletion('7', onStage: stages.add), isTrue);
    expect(stages, [2]);
  });

  test('a rejected token stops polling without deciding the job', () async {
    final actions = service((_) async => http.Response('', 401));
    await expectLater(actions.waitForCompletion('7', onStage: (_) {}), throwsA(isA<GitHubException>()));
  });

  testWidgets('second ad step is restored and a token is required', (tester) async {
    SharedPreferences.setMockInitialValues({'adProgress': 1});
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const ShortsStudioApp());
    await tester.pumpAndSettle();
    expect(find.text('2. Reklamı İzle & +1 Kredi Kazan (2/2)'), findsOneWidget);
    expect(find.text('Harika! +1 Kredi için son 1 reklam kaldı (1/2)'), findsOneWidget);

    await tester.enterText(find.byType(EditableText), 'Konu');
    await tester.tap(find.text('Videoyu Oluştur'));
    // The create button spins while the dialog is open, so pumpAndSettle would not settle.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('GitHub Bağlantı Ayarları'), findsOneWidget);
    await tester.tap(find.text('Vazgeç'));
    await tester.pumpAndSettle();
    expect(await CreditStore.credits(), 1);
  });
}
