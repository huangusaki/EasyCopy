import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:reader/services/debug_trace.dart';

class NetworkClient {
  NetworkClient._();

  static final Expando<bool> _timedOutRequests = Expando<bool>(
    'easy_copy_timed_out_request',
  );

  /// 供传输层判断某次请求中止是否源自业务超时（而非用户主动取消）。
  static bool isRequestTimedOut(http.BaseRequest request) =>
      _timedOutRequests[request] == true;

  static const Duration apiTimeout = Duration(seconds: 10);
  static const Duration htmlTimeout = Duration(seconds: 12);
  static const Duration imageTimeout = Duration(seconds: 18);
  static const Duration _retryDelay = Duration(milliseconds: 320);
  static const Duration _slowRequestThreshold = Duration(milliseconds: 2500);

  static Future<http.Response> head(
    http.Client client,
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
  }) {
    return _send(
      client,
      'HEAD',
      uri,
      headers: headers,
      timeout: timeout,
      followRedirects: false,
    );
  }

  static Future<http.Response> get(
    http.Client client,
    Uri uri, {
    Map<String, String>? headers,
    Duration timeout = apiTimeout,
    int maxRetries = 1,
    bool followRedirects = true,
    String label = 'get',
  }) {
    return _withRetry(
      label: label,
      uri: uri,
      maxRetries: maxRetries,
      operation: () => _send(
        client,
        'GET',
        uri,
        headers: headers,
        timeout: timeout,
        followRedirects: followRedirects,
      ),
    );
  }

  static Future<http.Response> post(
    http.Client client,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    Duration timeout = apiTimeout,
    int maxRetries = 0,
    String label = 'post',
  }) {
    return _withRetry(
      label: label,
      uri: uri,
      maxRetries: maxRetries,
      operation: () => _send(
        client,
        'POST',
        uri,
        headers: headers,
        body: body,
        timeout: timeout,
      ),
    );
  }

  static Future<http.Response> _send(
    http.Client client,
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    required Duration timeout,
    bool followRedirects = true,
  }) {
    final abort = Completer<void>();
    final request = http.AbortableRequest(
      method,
      uri,
      abortTrigger: abort.future,
    )..followRedirects = followRedirects;
    if (headers != null) request.headers.addAll(headers);
    if (body is String) {
      request.body = body;
    } else if (body is List<int>) {
      request.bodyBytes = body;
    } else if (body is Map) {
      request.bodyFields = body.cast<String, String>();
    } else if (body != null) {
      throw ArgumentError.value(body, 'body');
    }
    return client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(
          timeout,
          onTimeout: () {
            _timedOutRequests[request] = true;
            if (!abort.isCompleted) {
              abort.complete();
            }
            throw TimeoutException('Request timed out: $uri', timeout);
          },
        );
  }

  static Future<http.Response> _withRetry({
    required String label,
    required Uri uri,
    required int maxRetries,
    required Future<http.Response> Function() operation,
  }) async {
    for (int attempt = 0; ; attempt++) {
      final Stopwatch stopwatch = Stopwatch()..start();
      try {
        final result = await operation();
        _logSlowRequest(
          label: label,
          uri: uri,
          elapsedMs: stopwatch.elapsedMilliseconds,
          statusCode: result.statusCode,
          attempt: attempt,
        );
        if (attempt >= maxRetries || !_isRetryableStatus(result.statusCode)) {
          return result;
        }
      } catch (error) {
        _logSlowRequest(
          label: label,
          uri: uri,
          elapsedMs: stopwatch.elapsedMilliseconds,
          statusCode: null,
          attempt: attempt,
          error: error,
        );
        if (attempt >= maxRetries || !_isRetryableError(error)) rethrow;
      }
      await _delayBeforeRetry(attempt);
    }
  }

  static bool _isRetryableStatus(int statusCode) {
    return statusCode == 408 ||
        statusCode == 429 ||
        statusCode == 500 ||
        statusCode == 502 ||
        statusCode == 503 ||
        statusCode == 504;
  }

  static bool _isRetryableError(Object error) {
    return error is TimeoutException ||
        error is SocketException ||
        error is HandshakeException ||
        error is http.ClientException;
  }

  static Future<void> _delayBeforeRetry(int attempt) {
    return Future<void>.delayed(
      Duration(milliseconds: _retryDelay.inMilliseconds * (attempt + 1)),
    );
  }

  static void _logSlowRequest({
    required String label,
    required Uri uri,
    required int elapsedMs,
    required int? statusCode,
    required int attempt,
    Object? error,
  }) {
    if (elapsedMs < _slowRequestThreshold.inMilliseconds && error == null) {
      return;
    }
    DebugTrace.log('net.request', <String, Object?>{
      'label': label,
      'uri': '${uri.scheme}://${uri.host}${uri.path}',
      'statusCode': statusCode,
      'elapsedMs': elapsedMs,
      'attempt': attempt + 1,
      if (error != null) 'error': error.toString(),
    });
  }
}
