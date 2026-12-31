import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../lib/github_actions.dart';

class FakeTransport implements GitHubTransport {
  final List<ApiResponse> responses = [];
  final List<({String method, Uri uri, String? token, Object? body})> calls =
      [];

  @override
  Future<ApiResponse> request(String method, Uri uri,
      {String? token, Object? body, int maxBytes = 1024 * 1024}) async {
    calls.add((method: method, uri: uri, token: token, body: body));
    return responses.removeAt(0);
  }
}

ApiResponse jsonResponse(Object body, [int status = 200]) =>
    ApiResponse(status, Uint8List.fromList(utf8.encode(jsonEncode(body))), {});

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

void main() {
  test('dispatch, run discovery and artifact download contract', () async {
    final transport = FakeTransport();
    final actions = GitHubActions(
        const StudioConfig(
            owner: 'owner',
            repo: 'repo',
            workflow: 'shorts.yml',
            ref: 'main',
            token: 'test-token'),
        transport: transport);
    final inputs = StudioInputs(
        topic: 'Ocean', mode: 'yerel_gorseller', voice: 'Ahmet', music: false);
    transport.responses.add(jsonResponse({}, 204));
    await actions.dispatch(inputs, 'job123');
    final dispatch = transport.calls.single;
    final payload = dispatch.body as Map<String, Object>;
    final workflowInputs = payload['inputs'] as Map<String, String>;
    check(
        dispatch.uri.path ==
            '/repos/owner/repo/actions/workflows/shorts.yml/dispatches',
        'dispatch path');
    check(dispatch.token == 'test-token' && payload['ref'] == 'main',
        'dispatch authentication and ref');
    check(
        jsonEncode(workflowInputs) ==
            jsonEncode({
              'konu_basligi': 'Ocean',
              'video_modu': 'yerel_gorseller',
              'ses_secimi': 'Ahmet',
              'arka_plan_muzigi': 'false',
              'is_pro': 'false',
              'job_id': 'job123',
            }),
        'workflow input contract');

    transport.responses.add(jsonResponse({
      'workflow_runs': [
        {
          'id': 1,
          'display_title': 'Shorts other',
          'status': 'completed',
          'conclusion': 'success'
        },
        {
          'id': 42,
          'display_title': 'Shorts job123',
          'status': 'in_progress',
          'conclusion': null
        },
      ]
    }));
    final run = await actions.findRun('job123');
    check(run?.id == 42 && run?.status == 'in_progress',
        'match only the requested job');
    transport.responses.add(jsonResponse({'workflow_runs': []}));
    check(await actions.findRun('missing') == null,
        'missing job remains pending');

    transport.responses.add(jsonResponse({
      'artifacts': [
        {'name': 'shorts-video', 'id': 8, 'expired': true},
        {'name': 'other', 'id': 9, 'expired': false},
        {'name': 'shorts-video', 'id': 10, 'expired': false},
      ]
    }));
    transport.responses
        .add(ApiResponse(200, Uint8List.fromList([1, 2, 3]), {}));
    final bytes = await actions.downloadArtifact(42);
    check(
        bytes.length == 3 &&
            transport.calls.last.uri.path.endsWith('/artifacts/10/zip'),
        'download the unexpired named artifact');

    transport.responses.add(jsonResponse({
      'artifacts': [
        {'name': 'shorts-video', 'id': 8, 'expired': true},
      ]
    }));
    try {
      await actions.downloadArtifact(42);
      throw StateError('expired artifact was accepted');
    } on FormatException catch (_) {}

    transport.responses.add(jsonResponse({}, 403));
    try {
      await actions.findRun('job123');
      throw StateError('API error was accepted');
    } on Exception catch (e) {
      check(e.toString().contains('403'), 'surface API failure status');
    }
    check(actions.newJobId() != actions.newJobId(), 'unique job identifiers');
  });
}
