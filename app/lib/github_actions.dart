import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

class StudioConfig {
  const StudioConfig({
    required this.owner,
    required this.repo,
    required this.workflow,
    required this.ref,
    required this.token,
  });

  final String owner, repo, workflow, ref, token;

  void validate() {
    final identifier = RegExp(r'^[A-Za-z0-9_.-]+$');
    if (!identifier.hasMatch(owner) ||
        !identifier.hasMatch(repo) ||
        !identifier.hasMatch(workflow) ||
        ref.trim().isEmpty ||
        token.trim().isEmpty) {
      throw const FormatException(
          'Owner, repo, workflow, ref and token are required.');
    }
  }
}

class StudioInputs {
  const StudioInputs({
    required this.topic,
    required this.mode,
    required this.voice,
    required this.music,
  });

  final String topic, mode, voice;
  final bool music;

  Map<String, String> toWorkflowInputs(String jobId) => {
        'konu_basligi': topic,
        'video_modu': mode,
        'ses_secimi': voice,
        'arka_plan_muzigi': music.toString(),
        // A client-side demo is never evidence of a paid entitlement.
        'is_pro': 'false',
        'job_id': jobId,
      };
}

class ApiResponse {
  const ApiResponse(this.status, this.body, this.headers);
  final int status;
  final Uint8List body;
  final Map<String, String> headers;
}

abstract class GitHubTransport {
  Future<ApiResponse> request(String method, Uri uri,
      {String? token, Object? body, int maxBytes = 1024 * 1024});
}

class IoGitHubTransport implements GitHubTransport {
  IoGitHubTransport([HttpClient? client]) : _client = client ?? HttpClient();
  final HttpClient _client;

  @override
  Future<ApiResponse> request(String method, Uri uri,
      {String? token, Object? body, int maxBytes = 1024 * 1024}) async {
    var current = uri;
    for (var redirects = 0; redirects <= 5; redirects++) {
      if (current.scheme != 'https') {
        throw const FormatException('Only HTTPS URLs are allowed.');
      }
      final request = await _client.openUrl(method, current);
      request.followRedirects = false;
      request.headers.set('Accept', 'application/vnd.github+json');
      request.headers.set('X-GitHub-Api-Version', '2022-11-28');
      // Never send the credential to an artifact storage redirect.
      if (token != null && current.host == 'api.github.com') {
        request.headers
            .set(HttpHeaders.authorizationHeader, ['Bearer', token].join(' '));
      }
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close();
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final location = response.headers.value('location');
        await response.drain<void>();
        if (location == null || redirects == 5 || method != 'GET') {
          throw const HttpException('Invalid GitHub redirect.');
        }
        current = current.resolve(location);
        continue;
      }
      final bytes = BytesBuilder(copy: false);
      var length = 0;
      await for (final chunk in response) {
        length += chunk.length;
        if (length > maxBytes) {
          throw const HttpException('Response is too large.');
        }
        bytes.add(chunk);
      }
      return ApiResponse(response.statusCode, bytes.takeBytes(), {
        for (final name in ['location', 'content-type'])
          if (response.headers.value(name) case final value?) name: value,
      });
    }
    throw const HttpException('Too many redirects.');
  }
}

class WorkflowRun {
  const WorkflowRun(this.id, this.status, this.conclusion, this.url);
  final int id;
  final String status;
  final String? conclusion;
  final String url;
}

class GitHubActions {
  GitHubActions(this.config, {GitHubTransport? transport})
      : transport = transport ?? IoGitHubTransport() {
    config.validate();
  }
  final StudioConfig config;
  final GitHubTransport transport;

  Uri _uri(String path, [Map<String, String>? query]) => Uri.https(
      'api.github.com',
      '/repos/${config.owner}/${config.repo}/actions/$path',
      query);

  String newJobId() {
    final random = Random.secure();
    return List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
  }

  Future<ApiResponse> _request(String method, Uri uri,
      {Object? body, int maxBytes = 1024 * 1024}) async {
    final result = await transport.request(method, uri,
        token: config.token, body: body, maxBytes: maxBytes);
    if (result.status < 200 || result.status >= 300) {
      throw HttpException('GitHub API request failed (${result.status}).');
    }
    return result;
  }

  Future<void> dispatch(StudioInputs inputs, String jobId) async {
    if (inputs.topic.trim().isEmpty) {
      throw const FormatException('Enter a topic.');
    }
    await _request('POST', _uri('workflows/${config.workflow}/dispatches'),
        body: {'ref': config.ref, 'inputs': inputs.toWorkflowInputs(jobId)});
  }

  Future<WorkflowRun?> findRun(String jobId) async {
    // Limit discovery to recent manual runs on the chosen workflow. The unique
    // run name is necessary because dispatch does not return a run ID.
    for (var page = 1; page <= 5; page++) {
      final response = await _request(
          'GET',
          _uri('workflows/${config.workflow}/runs', {
            'event': 'workflow_dispatch',
            'per_page': '100',
            'page': '$page'
          }));
      final data =
          jsonDecode(utf8.decode(response.body)) as Map<String, dynamic>;
      final runs = data['workflow_runs'] as List<dynamic>;
      for (final item in runs) {
        final run = item as Map<String, dynamic>;
        if (run['display_title'] == 'Shorts $jobId') {
          return WorkflowRun(run['id'] as int, run['status'] as String,
              run['conclusion'] as String?, run['html_url'] as String? ?? '');
        }
      }
      if (runs.length < 100) break;
    }
    return null;
  }

  Future<Uint8List> downloadArtifact(int runId) async {
    int? artifactId;
    for (var page = 1; page <= 5 && artifactId == null; page++) {
      final response = await _request('GET',
          _uri('runs/$runId/artifacts', {'per_page': '100', 'page': '$page'}));
      final data =
          jsonDecode(utf8.decode(response.body)) as Map<String, dynamic>;
      final artifacts = data['artifacts'] as List<dynamic>;
      for (final item in artifacts) {
        final artifact = item as Map<String, dynamic>;
        if (artifact['name'] == 'shorts-video' && artifact['expired'] != true) {
          artifactId = artifact['id'] as int;
          break;
        }
      }
      if (artifacts.length < 100) break;
    }
    if (artifactId == null) {
      throw const FormatException('No unexpired shorts-video artifact found.');
    }
    final response = await _request('GET', _uri('artifacts/$artifactId/zip'),
        maxBytes: 100 * 1024 * 1024);
    return response.body;
  }
}
