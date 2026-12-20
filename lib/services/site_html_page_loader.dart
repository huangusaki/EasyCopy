import 'dart:convert';
import 'dart:isolate';

import 'package:http/http.dart' as http;
import 'package:reader/config/app_config.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/services/debug_trace.dart';
import 'package:reader/services/frame_jank_logger.dart';
import 'package:reader/services/host_manager.dart';
import 'package:reader/services/network_client.dart';
import 'package:reader/services/network_transport.dart';
import 'package:reader/services/site_html_page_parser.dart';
import 'package:reader/services/site_session.dart';

class SiteHtmlPageLoadException implements Exception {
  SiteHtmlPageLoadException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  /// 仅临时性网关或服务端拥塞允许静默重试，4xx 及业务结构错误视为永久失败。
  bool get isTransient =>
      statusCode == 408 ||
      statusCode == 500 ||
      statusCode == 502 ||
      statusCode == 503 ||
      statusCode == 504;

  @override
  String toString() => message;
}

class SiteHtmlPageLoader {
  SiteHtmlPageLoader({
    http.Client? client,
    SiteSession? session,
    HostManager? hostManager,
    SiteHtmlPageParser? parser,
    String? userAgent,
  }) : _client = client ?? AppHttpClientFactory.create(),
       _session = session ?? SiteSession.instance,
       _hostManager = hostManager ?? HostManager.instance,
       _parser = parser ?? SiteHtmlPageParser.instance,
       _userAgent = userAgent ?? AppConfig.desktopUserAgent;

  static final SiteHtmlPageLoader instance = SiteHtmlPageLoader();

  static const int _maxRedirects = 6;

  final http.Client _client;
  final SiteSession _session;
  final HostManager _hostManager;
  final SiteHtmlPageParser _parser;
  final String _userAgent;

  Future<SitePage> loadPage(Uri uri, {required String authScope}) async {
    await Future.wait([
      _hostManager.ensureInitialized(),
      _session.ensureInitialized(),
    ]);

    final _LoadedTextResponse response = await _getTextResponse(
      uri,
      headers: _defaultHeaders(
        accept:
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      ),
    );
    if (AppConfig.isDetailCatalogUri(response.uri)) {
      return _parser.parsePage(
        response.uri,
        response.body,
        loadDetailChapterResults: _loadDetailChapterResults,
      );
    }
    // 详情页外的 HTML 解析移到后台 isolate。
    final Uri responseUri = response.uri;
    final String responseBody = response.body;
    final SiteHtmlPageParser parser = _parser;
    final Stopwatch parseStopwatch = Stopwatch()..start();
    final SitePage page = await Isolate.run(() {
      return parser.parsePage(responseUri, responseBody);
    });
    perfLog(
      '[parse] off-main ${parseStopwatch.elapsedMilliseconds}ms '
      'type=${page.type.name} path=${responseUri.path}',
    );
    return page;
  }

  Future<String> _loadDetailChapterResults(DetailChapterRequest request) async {
    final _LoadedTextResponse response = await _getTextResponse(
      _hostManager.resolvePath('/comicdetail/${request.slug}/chapters'),
      headers: _defaultHeaders(
        accept: 'application/json, text/plain, */*',
        extra: <String, String>{
          'Referer': request.pageUri.toString(),
          'dnts': request.dnt,
        },
      ),
    );
    final Object? payload = jsonDecode(response.body);
    if (payload is! Map) {
      throw SiteHtmlPageLoadException('详情页章节接口返回格式异常：${request.pageUri.path}');
    }
    final int code = (payload['code'] as num?)?.toInt() ?? 0;
    final String results = (payload['results'] as String?)?.trim() ?? '';
    if (code != 200 || results.isEmpty) {
      throw SiteHtmlPageLoadException(
        (payload['message'] as String?) ?? '详情页章节接口请求失败：$code',
      );
    }
    return results;
  }

  Future<_LoadedTextResponse> _getTextResponse(
    Uri uri, {
    required Map<String, String> headers,
  }) async {
    Uri currentUri = _hostManager.rewriteToCurrentHost(uri);
    final siteOrigin = _hostManager.baseUri.origin;
    final cookie = _session.cookieHeader;
    for (
      int redirectCount = 0;
      redirectCount <= _maxRedirects;
      redirectCount += 1
    ) {
      final Stopwatch stopwatch = Stopwatch()..start();
      final response = await NetworkClient.get(
        _client,
        currentUri,
        timeout: NetworkClient.htmlTimeout,
        followRedirects: false,
        headers: cookie.isNotEmpty && currentUri.origin == siteOrigin
            ? {...headers, 'Cookie': cookie}
            : headers,
        label: 'html.get',
      );
      if (currentUri.path.toLowerCase().contains('/chapter/')) {
        DebugTrace.log('reader.html_request_complete', <String, Object?>{
          'uri': currentUri.toString(),
          'statusCode': response.statusCode,
          'elapsedMs': stopwatch.elapsedMilliseconds,
          'byteCount': response.bodyBytes.length,
        });
      }

      if (_isRedirectStatus(response.statusCode)) {
        final location = response.headers.entries
            .where((header) => header.key.toLowerCase() == 'location')
            .firstOrNull
            ?.value
            .trim();
        if (location == null || location.isEmpty) {
          throw SiteHtmlPageLoadException('页面重定向缺少跳转地址：${currentUri.path}');
        }
        currentUri = _hostManager.rewriteToCurrentHost(
          currentUri.resolve(location),
        );
        continue;
      }

      if (response.statusCode >= 400) {
        throw SiteHtmlPageLoadException(
          '页面请求失败：${response.statusCode} ${currentUri.path}',
          statusCode: response.statusCode,
        );
      }

      return _LoadedTextResponse(
        uri: currentUri,
        body: utf8.decode(response.bodyBytes, allowMalformed: true),
      );
    }

    throw SiteHtmlPageLoadException('页面重定向次数过多：${uri.path}');
  }

  Map<String, String> _defaultHeaders({
    required String accept,
    Map<String, String> extra = const <String, String>{},
  }) {
    return <String, String>{
      'User-Agent': _userAgent,
      'Accept': accept,
      ...extra,
    };
  }

  bool _isRedirectStatus(int statusCode) {
    return statusCode == 301 ||
        statusCode == 302 ||
        statusCode == 303 ||
        statusCode == 307 ||
        statusCode == 308;
  }
}

class _LoadedTextResponse {
  const _LoadedTextResponse({required this.uri, required this.body});

  final Uri uri;
  final String body;
}
