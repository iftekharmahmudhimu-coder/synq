import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

/// Talks to the server. Swap it out in tests or for a custom backend.
abstract class SyncTransport {
  Future<PushResponse> push(List<OutgoingChange> changes);

  Future<PullPage> pull({required int cursor, required int limit});
}

/// Talks to the Synq Laravel package over HTTP.
class HttpSyncTransport implements SyncTransport {
  HttpSyncTransport({
    required this.baseUrl,
    this.headers,
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client();

  /// For example `https://api.example.com/api/synq`.
  final String baseUrl;

  /// Called before every request, so tokens can be refreshed.
  final Future<Map<String, String>> Function()? headers;

  final Duration timeout;
  final http.Client _client;

  Future<Map<String, String>> _headers() async => {
        'Accept': 'application/json',
        'Content-Type': 'application/json',
        ...?(await headers?.call()),
      };

  @override
  Future<PushResponse> push(List<OutgoingChange> changes) async {
    final response = await _client
        .post(
          Uri.parse('$baseUrl/push'),
          headers: await _headers(),
          body: jsonEncode({'changes': changes.map((c) => c.toJson()).toList()}),
        )
        .timeout(timeout);

    final body = _decode(response);
    final tables = {for (final c in changes) c.changeId: c.table};

    final results = (body['results'] as List).map((r) {
      final map = (r as Map).cast<String, Object?>();
      return PushResult.fromJson(map, tables[map['change_id']] ?? '');
    }).toList();

    return PushResponse(results, serverTime: (body['server_time'] as num?)?.toInt());
  }

  @override
  Future<PullPage> pull({required int cursor, required int limit}) async {
    final uri = Uri.parse('$baseUrl/pull').replace(queryParameters: {
      'cursor': '$cursor',
      'limit': '$limit',
    });

    final response = await _client.get(uri, headers: await _headers()).timeout(timeout);
    final body = _decode(response);

    return PullPage(
      changes: (body['changes'] as List)
          .map((c) => RemoteRecord.fromJson((c as Map).cast<String, Object?>()))
          .toList(),
      cursor: (body['cursor'] as num).toInt(),
      hasMore: body['has_more'] == true,
      serverTime: (body['server_time'] as num?)?.toInt(),
    );
  }

  Map<String, Object?> _decode(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw SyncException(response.body, statusCode: response.statusCode);
    }
    return (jsonDecode(response.body) as Map).cast<String, Object?>();
  }

  void close() => _client.close();
}
