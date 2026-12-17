import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:reader/models/network_preferences.dart';
import 'package:reader/services/debug_trace.dart';
import 'package:reader/services/doh_dns_resolver.dart';
import 'package:reader/services/network_client.dart';
import 'package:reader/services/system_proxy_resolver.dart';
import 'package:rhttp/rhttp.dart';

/// 实际传输协议（直连 H3 或 TCP H2/H1.1）。
enum TransportProtocol { http3, tcp }

String transportProtocolLabel(TransportProtocol protocol) {
  return switch (protocol) {
    TransportProtocol.http3 => 'HTTP/3 (QUIC)',
    TransportProtocol.tcp => 'TCP (HTTP/2 / 1.1)',
  };
}

@immutable
class PreparedTransportRequest {
  const PreparedTransportRequest({
    required this.source,
    required this.method,
    required this.url,
    required this.headers,
    required this.bodyBytes,
    required this.followRedirects,
    required this.maxRedirects,
  });

  final http.BaseRequest source;
  final String method;
  final Uri url;
  final Map<String, String> headers;
  final Uint8List bodyBytes;
  final bool followRedirects;
  final int maxRedirects;

  bool get isIdempotent => method == 'GET' || method == 'HEAD';

  /// 当前请求是否由外层 `NetworkClient` 因超时触发中止（而非用户主动取消）。
  bool get isTimedOutByCaller => NetworkClient.isRequestTimedOut(source);
}

/// 底层单次传输执行器（用于将自适应调度与 rhttp FFI 解耦，便于单元测试）。
typedef TransportAttemptExecutor =
    Future<http.StreamedResponse> Function({
      required PreparedTransportRequest request,
      required TransportProtocol protocol,
      required String? proxyUrl,
      required Future<void>? abortTrigger,
    });

class _HostProtocolEntry {
  const _HostProtocolEntry({required this.protocol, required this.updatedAt});

  final TransportProtocol protocol;
  final DateTime updatedAt;
}

class _ProtocolCooldownEntry {
  const _ProtocolCooldownEntry({
    required this.protocol,
    required this.failedAt,
  });

  final TransportProtocol protocol;
  final DateTime failedAt;
}

class _PoolSlotKey {
  const _PoolSlotKey({
    required this.protocol,
    required this.followRedirects,
    required this.proxyUrl,
    required this.configKey,
  });

  final TransportProtocol protocol;
  final bool followRedirects;
  final String? proxyUrl;
  final String configKey;

  @override
  bool operator ==(Object other) {
    return other is _PoolSlotKey &&
        other.protocol == protocol &&
        other.followRedirects == followRedirects &&
        other.proxyUrl == proxyUrl &&
        other.configKey == configKey;
  }

  @override
  int get hashCode =>
      Object.hash(protocol, followRedirects, proxyUrl, configKey);
}

class AppHttpClientFactory {
  AppHttpClientFactory._();

  static http.Client create({NetworkTransportManager? transportManager}) {
    return AdaptiveHttpClient(
      transportManager: transportManager ?? NetworkTransportManager.instance,
    );
  }
}

/// 跨平台统一网络传输核心（基于 Rust `rhttp`）：
/// - 支持 Android / Windows / iOS 统一 HTTP/3 (QUIC)、HTTP/2、流式传输与请求取消；
/// - 智能自适应模式：有系统代理时走代理，直连时按域名自动 QUIC / TCP 竞速与无缝回退；
/// - 支持应用内自定义 HTTP / SOCKS5 代理、DoH 与 Host → IP 映射；
/// - 单元测试或原生动态库不可用时自动降级到 `dart:io` `http.Client`（严禁静默绕过自定义代理）。
class NetworkTransportManager extends ChangeNotifier {
  NetworkTransportManager({
    NetworkPreferences initialPreferences = const NetworkPreferences(),
    SystemProxyResolver? systemProxyResolver,
    AppDnsResolver? dnsResolver,
    TransportAttemptExecutor? attemptExecutor,
    http.Client? fallbackClient,
    Duration hostProtocolTtl = const Duration(minutes: 20),
    Duration raceStaggerDelay = const Duration(milliseconds: 350),
    Duration cachedFallbackDelay = const Duration(milliseconds: 1500),
    Duration failedProtocolCooldown = const Duration(seconds: 30),
    Duration responseHeaderTimeout = const Duration(seconds: 15),
    Duration bodyIdleTimeout = const Duration(seconds: 12),
    DateTime Function()? now,
  }) : _preferences = initialPreferences,
       _systemProxyResolver =
           systemProxyResolver ?? SystemProxyResolver.instance,
       _attemptExecutor = attemptExecutor,
       _fallbackClient = fallbackClient,
       _hostProtocolTtl = hostProtocolTtl,
       _raceStaggerDelay = raceStaggerDelay,
       _cachedFallbackDelay = cachedFallbackDelay,
       _failedProtocolCooldown = failedProtocolCooldown,
       _responseHeaderTimeout = responseHeaderTimeout,
       _bodyIdleTimeout = bodyIdleTimeout,
       _now = now ?? DateTime.now {
    _dnsResolver =
        dnsResolver ??
        AppDnsResolver(
          preferencesProvider: () => _preferences,
          dohFetcher: _fetchDohPacket,
        );
  }

  static final NetworkTransportManager instance = NetworkTransportManager();

  static const Duration _defaultConnectTimeout = Duration(seconds: 6);
  static const int _defaultMaxRedirects = 10;

  final SystemProxyResolver _systemProxyResolver;
  late final AppDnsResolver _dnsResolver;
  final TransportAttemptExecutor? _attemptExecutor;
  final http.Client? _fallbackClient;
  final Duration _hostProtocolTtl;
  final Duration _raceStaggerDelay;
  final Duration _cachedFallbackDelay;
  final Duration _failedProtocolCooldown;
  final Duration _responseHeaderTimeout;
  final Duration _bodyIdleTimeout;
  final DateTime Function() _now;

  NetworkPreferences _preferences;
  int _configGeneration = 0;
  bool _nativeInitialized = false;
  bool _nativeUnavailable = false;
  Future<bool>? _nativeInitFuture;

  final Map<String, _HostProtocolEntry> _hostProtocols =
      <String, _HostProtocolEntry>{};
  final Map<String, _ProtocolCooldownEntry> _failedProtocols =
      <String, _ProtocolCooldownEntry>{};
  final Map<_PoolSlotKey, Future<RhttpClient>> _clientPool =
      <_PoolSlotKey, Future<RhttpClient>>{};
  final Map<String, Future<RhttpClient>> _dohClients =
      <String, Future<RhttpClient>>{};
  http.Client? _ownedFallbackClient;
  String? _ownedFallbackProxyUrl;

  NetworkPreferences get preferences => _preferences;

  AppDnsResolver get dnsResolver => _dnsResolver;

  SystemProxyConfig get lastKnownSystemProxy => _systemProxyResolver.lastKnown;

  bool get isNativeReady => _nativeInitialized && !_nativeUnavailable;

  /// 当前是否强制要求走用户指定的自定义代理（用于禁止 WebView 等旁路静默绕过）。
  bool get enforcesCustomProxy =>
      _preferences.mode == NetworkConnectionMode.customProxy;

  /// 返回某域名当前命中的直连协议（仅在直连自适应协商后有效）。
  TransportProtocol? protocolForHost(String host) {
    final String normalized = host.trim().toLowerCase();
    final _HostProtocolEntry? entry = _hostProtocols[normalized];
    if (entry == null) {
      return null;
    }
    if (_now().difference(entry.updatedAt) >= _hostProtocolTtl) {
      _hostProtocols.remove(normalized);
      return null;
    }
    return entry.protocol;
  }

  TransportProtocol? _recentlyFailedProtocol(String host) {
    final _ProtocolCooldownEntry? entry = _failedProtocols[host];
    if (entry == null) {
      return null;
    }
    if (_now().difference(entry.failedAt) >= _failedProtocolCooldown) {
      _failedProtocols.remove(host);
      return null;
    }
    return entry.protocol;
  }

  Future<bool> ensureInitialized() {
    if (_attemptExecutor != null) {
      return Future<bool>.value(true);
    }
    if (_nativeInitialized) {
      return Future<bool>.value(true);
    }
    if (_nativeUnavailable) {
      return Future<bool>.value(false);
    }
    return _nativeInitFuture ??= _initNative().whenComplete(() {
      _nativeInitFuture = null;
    });
  }

  Future<bool> _initNative() async {
    try {
      await Rhttp.init();
      _nativeInitialized = true;
      return true;
    } catch (error) {
      _nativeUnavailable = true;
      DebugTrace.log('net.rhttp_unavailable', <String, Object?>{
        'reason': error.toString(),
      });
      return false;
    }
  }

  /// 更新网络偏好设置；若发生实质变更，立即切换连接池并重置协议缓存。
  void applyPreferences(NetworkPreferences next) {
    if (_preferences == next) {
      return;
    }
    _preferences = next;
    _configGeneration += 1;
    _hostProtocols.clear();
    _failedProtocols.clear();
    _dnsResolver.updatePreferences(next);
    _systemProxyResolver.invalidate();
    _disposePool(_clientPool);
    _disposePool(_dohClients);
    notifyListeners();
  }

  /// 刷新系统代理检测并清空各域名协议协商缓存（例如切换 Wi-Fi / 蜂窝网络或手动重置）。
  Future<SystemProxyConfig> refreshNetworkEnvironment() async {
    _hostProtocols.clear();
    _failedProtocols.clear();
    _dnsResolver.clearCache();
    final SystemProxyConfig config = await _systemProxyResolver.resolve(
      forceRefresh: true,
    );
    notifyListeners();
    return config;
  }

  void clearProtocolCache() {
    if (_hostProtocols.isEmpty && _failedProtocols.isEmpty) {
      return;
    }
    _hostProtocols.clear();
    _failedProtocols.clear();
    notifyListeners();
  }

  /// 供 `HostManager` 等外部组件查询 IP 列表，保持与 Host 覆盖和 DoH 一致。
  Future<List<String>> lookupAddresses(String host) {
    return _dnsResolver.resolve(host);
  }

  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final Uint8List bodyBytes = await request.finalize().toBytes();
    final Future<void>? abortTrigger = request is http.Abortable
        ? request.abortTrigger
        : null;
    final PreparedTransportRequest prepared = PreparedTransportRequest(
      source: request,
      method: request.method.toUpperCase(),
      url: request.url,
      headers: Map<String, String>.of(request.headers),
      bodyBytes: bodyBytes,
      followRedirects: request.followRedirects,
      maxRedirects: request.maxRedirects,
    );

    final NetworkPreferences prefs = _preferences;
    switch (prefs.mode) {
      case NetworkConnectionMode.customProxy:
        final String? proxyUrl = NetworkPreferences.normalizeProxyUrl(
          prefs.customProxyUrl,
        );
        if (proxyUrl == null) {
          throw http.ClientException('未配置有效的自定义代理地址。', prepared.url);
        }
        return _sendSingleManagedAttempt(
          request: prepared,
          protocol: TransportProtocol.tcp,
          proxyUrl: proxyUrl,
          abortTrigger: abortTrigger,
        );
      case NetworkConnectionMode.systemProxy:
        final SystemProxyConfig sysProxy = await _systemProxyResolver.resolve();
        final String? proxyUrl = sysProxy.proxyForUri(prepared.url);
        return _sendSingleManagedAttempt(
          request: prepared,
          protocol: TransportProtocol.tcp,
          proxyUrl: proxyUrl,
          abortTrigger: abortTrigger,
        );
      case NetworkConnectionMode.quicOnly:
        return _sendSingleManagedAttempt(
          request: prepared,
          protocol: TransportProtocol.http3,
          proxyUrl: null,
          abortTrigger: abortTrigger,
        );
      case NetworkConnectionMode.tcpOnly:
        return _sendSingleManagedAttempt(
          request: prepared,
          protocol: TransportProtocol.tcp,
          proxyUrl: null,
          abortTrigger: abortTrigger,
        );
      case NetworkConnectionMode.auto:
        final SystemProxyConfig sysProxy = await _systemProxyResolver.resolve();
        final String? proxyUrl = sysProxy.proxyForUri(prepared.url);
        if (proxyUrl != null) {
          return _sendSingleManagedAttempt(
            request: prepared,
            protocol: TransportProtocol.tcp,
            proxyUrl: proxyUrl,
            abortTrigger: abortTrigger,
          );
        }
        return _sendDirectAdaptive(prepared, abortTrigger: abortTrigger);
    }
  }

  /// 对单路非自适应请求同样施加统一的响应头超时和正文空闲超时，覆盖 HttpFileService 等未走 NetworkClient 的调用链。
  Future<http.StreamedResponse> _sendSingleManagedAttempt({
    required PreparedTransportRequest request,
    required TransportProtocol protocol,
    required String? proxyUrl,
    required Future<void>? abortTrigger,
    String? adaptiveDirectHost,
  }) {
    final Completer<http.StreamedResponse> result =
        Completer<http.StreamedResponse>();
    final Completer<void> attemptCancel = Completer<void>();
    void cancelAttempt() {
      if (!attemptCancel.isCompleted) {
        attemptCancel.complete();
      }
    }

    bool outerAborted = false;
    final Timer headerTimer = Timer(_responseHeaderTimeout, () {
      if (result.isCompleted) {
        return;
      }
      cancelAttempt();
      if (adaptiveDirectHost != null) {
        _evictFailedProtocol(adaptiveDirectHost, protocol);
      }
      result.completeError(
        TimeoutException(
          'Response header timeout: ${request.url}',
          _responseHeaderTimeout,
        ),
      );
    });

    if (abortTrigger != null) {
      unawaited(
        abortTrigger.then((_) {
          outerAborted = true;
          headerTimer.cancel();
          cancelAttempt();
          if (!result.isCompleted) {
            if (adaptiveDirectHost != null && request.isTimedOutByCaller) {
              _evictFailedProtocol(adaptiveDirectHost, protocol);
            }
            result.completeError(http.RequestAbortedException(request.url));
          }
        }),
      );
    }

    unawaited(
      _executeAttempt(
        request: request,
        protocol: protocol,
        proxyUrl: proxyUrl,
        abortTrigger: attemptCancel.future,
      ).then(
        (http.StreamedResponse response) {
          headerTimer.cancel();
          if (result.isCompleted || outerAborted) {
            _drainResponseStream(response);
            return;
          }
          result.complete(
            _wrapBodyStream(
              response,
              request: request,
              outerAbortTrigger: abortTrigger,
              onCancelAttempt: cancelAttempt,
              adaptiveDirectHost: adaptiveDirectHost,
              adaptiveDirectProtocol: adaptiveDirectHost == null
                  ? null
                  : protocol,
            ),
          );
        },
        onError: (Object error, StackTrace stackTrace) {
          headerTimer.cancel();
          if (result.isCompleted) {
            return;
          }
          result.completeError(error, stackTrace);
        },
      ),
    );

    return result.future;
  }

  Future<http.StreamedResponse> _sendDirectAdaptive(
    PreparedTransportRequest request, {
    required Future<void>? abortTrigger,
  }) async {
    // 非 HTTPS 请求或原生 rhttp 不可用时跳过 QUIC 竞速，直接走单路受保护请求。
    if (request.url.scheme.toLowerCase() != 'https' ||
        (_attemptExecutor == null && !await ensureInitialized())) {
      return _sendSingleManagedAttempt(
        request: request,
        protocol: TransportProtocol.tcp,
        proxyUrl: null,
        abortTrigger: abortTrigger,
      );
    }

    final String host = request.url.host.toLowerCase();
    final TransportProtocol? cached = protocolForHost(host);

    if (request.isIdempotent) {
      if (cached != null) {
        // 已缓存协议：优先单发；若超过 _cachedFallbackDelay 仍未响应头或提前连接失败，
        // 自动拉起备用协议接管，避免 UDP 黑洞导致持续超时。
        return _raceDirectProtocols(
          request,
          host: host,
          primary: cached,
          staggerDelay: _cachedFallbackDelay,
          abortTrigger: abortTrigger,
        );
      }
      // 冷域名（或刚因超时驱逐缓存）：若某协议刚在冷却期内失败，则优先启动另一协议。
      final TransportProtocol? recentlyFailed = _recentlyFailedProtocol(host);
      final TransportProtocol primary =
          recentlyFailed == TransportProtocol.http3
          ? TransportProtocol.tcp
          : TransportProtocol.http3;
      return _raceDirectProtocols(
        request,
        host: host,
        primary: primary,
        staggerDelay: _raceStaggerDelay,
        abortTrigger: abortTrigger,
      );
    }

    // 非幂等请求（POST / PUT / DELETE / PATCH）：
    // 1) 若已有已验证协议，直接走该协议；失败时仅失效缓存并抛错，绝不盲目重放。
    if (cached != null) {
      try {
        return await _sendSingleManagedAttempt(
          request: request,
          protocol: cached,
          proxyUrl: null,
          abortTrigger: abortTrigger,
          adaptiveDirectHost: host,
        );
      } catch (error) {
        if (_shouldInvalidateProtocolOnError(error, request)) {
          _evictFailedProtocol(host, cached);
        }
        rethrow;
      }
    }

    // 2) 尚无已验证协议：优先使用 TCP，避免依赖 Rust 对 QUIC 错误的不可靠映射；
    //    仅当 TCP 在握手/建连阶段（请求未发出）明确失败时，才尝试一次 QUIC。
    try {
      final http.StreamedResponse response = await _sendSingleManagedAttempt(
        request: request,
        protocol: TransportProtocol.tcp,
        proxyUrl: null,
        abortTrigger: abortTrigger,
        adaptiveDirectHost: host,
      );
      _rememberProtocol(host, TransportProtocol.tcp);
      return response;
    } catch (error) {
      if (!_isUnambiguousPreSendTcpConnectError(error, request)) {
        if (_shouldInvalidateProtocolOnError(error, request)) {
          _evictFailedProtocol(host, TransportProtocol.tcp);
        }
        rethrow;
      }
      DebugTrace.log('net.post_tcp_fallback_quic', <String, Object?>{
        'host': host,
        'error': error.toString(),
      });
      final http.StreamedResponse response = await _sendSingleManagedAttempt(
        request: request,
        protocol: TransportProtocol.http3,
        proxyUrl: null,
        abortTrigger: abortTrigger,
        adaptiveDirectHost: host,
      );
      _rememberProtocol(host, TransportProtocol.http3);
      return response;
    }
  }

  /// 阶梯竞速：立即启动 [primary]；若在 [staggerDelay] 内未返回响应头（或提前失败），
  /// 立即并发启动另一协议；先返回者胜出，立即取消落后者并排空多余流防止资源泄漏。
  /// 若因外层超时中止，则驱逐 [primary] 缓存并置入短暂冷却，确保重试自动切换另一协议。
  Future<http.StreamedResponse> _raceDirectProtocols(
    PreparedTransportRequest request, {
    required String host,
    required TransportProtocol primary,
    required Duration staggerDelay,
    required Future<void>? abortTrigger,
  }) {
    final TransportProtocol secondary = primary == TransportProtocol.http3
        ? TransportProtocol.tcp
        : TransportProtocol.http3;
    final Completer<http.StreamedResponse> winner =
        Completer<http.StreamedResponse>();
    final Completer<void> primaryCancel = Completer<void>();
    final Completer<void> secondaryCancel = Completer<void>();

    void cancelSafely(Completer<void> completer) {
      if (!completer.isCompleted) {
        completer.complete();
      }
    }

    bool outerAborted = false;
    bool secondaryStarted = false;
    bool primaryFailed = false;
    Timer? staggerTimer;
    Timer? headerTimer;

    headerTimer = Timer(_responseHeaderTimeout, () {
      if (winner.isCompleted) {
        return;
      }
      staggerTimer?.cancel();
      if (!primaryFailed) {
        _evictFailedProtocol(host, primary);
      } else if (secondaryStarted) {
        _evictFailedProtocol(host, secondary);
      }
      cancelSafely(primaryCancel);
      cancelSafely(secondaryCancel);
      winner.completeError(
        TimeoutException(
          'Response header timeout: ${request.url}',
          _responseHeaderTimeout,
        ),
      );
    });

    if (abortTrigger != null) {
      unawaited(
        abortTrigger.then((_) {
          outerAborted = true;
          staggerTimer?.cancel();
          headerTimer?.cancel();
          // 响应头阶段超时中止在此驱逐缓存；响应头已返回后的正文阶段中止由 _wrapBodyStream 统一处理。
          if (!winner.isCompleted && request.isTimedOutByCaller) {
            _evictFailedProtocol(host, primary);
          }
          cancelSafely(primaryCancel);
          cancelSafely(secondaryCancel);
          if (!winner.isCompleted) {
            winner.completeError(http.RequestAbortedException(request.url));
          }
        }),
      );
    }

    int remainingFailures = 2;
    Object? firstError;
    StackTrace? firstStackTrace;

    void handleWin(TransportProtocol protocol, http.StreamedResponse response) {
      staggerTimer?.cancel();
      headerTimer?.cancel();
      if (winner.isCompleted || outerAborted) {
        _drainResponseStream(response);
        return;
      }
      final Completer<void> winningCancel = protocol == primary
          ? primaryCancel
          : secondaryCancel;
      cancelSafely(protocol == primary ? secondaryCancel : primaryCancel);
      _rememberProtocol(host, protocol);
      final http.StreamedResponse observed = _wrapBodyStream(
        response,
        request: request,
        outerAbortTrigger: abortTrigger,
        onCancelAttempt: () => cancelSafely(winningCancel),
        adaptiveDirectHost: host,
        adaptiveDirectProtocol: protocol,
      );
      winner.complete(observed);
    }

    void handleError(
      TransportProtocol protocol,
      Object error,
      StackTrace stackTrace,
    ) {
      if (protocol == primary) {
        primaryFailed = true;
      }
      if (winner.isCompleted) {
        return;
      }
      if (outerAborted || error is http.RequestAbortedException) {
        staggerTimer?.cancel();
        headerTimer?.cancel();
        if (request.isTimedOutByCaller) {
          _evictFailedProtocol(host, primary);
        }
        cancelSafely(primaryCancel);
        cancelSafely(secondaryCancel);
        winner.completeError(
          error is http.RequestAbortedException
              ? error
              : http.RequestAbortedException(request.url),
          stackTrace,
        );
        return;
      }
      if (_shouldInvalidateProtocolOnError(error, request)) {
        _evictFailedProtocol(host, protocol);
      }
      firstError ??= error;
      firstStackTrace ??= stackTrace;
      remainingFailures -= 1;
      if (remainingFailures <= 0) {
        staggerTimer?.cancel();
        headerTimer?.cancel();
        winner.completeError(firstError!, firstStackTrace!);
      }
    }

    void startSecondary() {
      if (secondaryStarted || winner.isCompleted || outerAborted) {
        return;
      }
      secondaryStarted = true;
      staggerTimer?.cancel();
      unawaited(
        _executeAttempt(
          request: request,
          protocol: secondary,
          proxyUrl: null,
          abortTrigger: secondaryCancel.future,
        ).then(
          (http.StreamedResponse response) => handleWin(secondary, response),
          onError: (Object error, StackTrace stackTrace) =>
              handleError(secondary, error, stackTrace),
        ),
      );
    }

    staggerTimer = Timer(staggerDelay, startSecondary);

    unawaited(
      _executeAttempt(
        request: request,
        protocol: primary,
        proxyUrl: null,
        abortTrigger: primaryCancel.future,
      ).then(
        (http.StreamedResponse response) => handleWin(primary, response),
        onError: (Object error, StackTrace stackTrace) {
          if (!secondaryStarted &&
              !outerAborted &&
              !winner.isCompleted &&
              _isFallbackEligibleError(error, request)) {
            DebugTrace.log('net.protocol_fallback', <String, Object?>{
              'host': host,
              'from': primary.name,
              'to': secondary.name,
              'error': error.toString(),
            });
            startSecondary();
          } else if (!secondaryStarted &&
              !outerAborted &&
              !winner.isCompleted) {
            // 证书错误等不可通过切换协议修复的错误直接透出，不盲目启动备用协议。
            staggerTimer?.cancel();
            remainingFailures = 1;
          }
          handleError(primary, error, stackTrace);
        },
      ),
    );

    return winner.future;
  }

  void _drainResponseStream(http.StreamedResponse response) {
    final StreamSubscription<List<int>> sub = response.stream.listen(
      (_) {},
      onError: (Object _) {},
    );
    unawaited(sub.cancel().catchError((Object _) {}));
  }

  /// 统一包装响应正文流：
  /// 1) 无论上层是否设置超时（包括 CachedNetworkImage / HttpFileService），只要正文连续
  ///    [_bodyIdleTimeout] 无数据到达即自动中止底层连接、驱逐直连协议缓存并抛出 TimeoutException；
  /// 2) 收到每个数据块重置空闲计时器，确保大图正常传输不会误超时；
  /// 3) 捕获外层超时中止与流中断异常，统一驱逐失效直连协议缓存并立即回收底层流与计时器。
  http.StreamedResponse _wrapBodyStream(
    http.StreamedResponse response, {
    required PreparedTransportRequest request,
    required Future<void>? outerAbortTrigger,
    required VoidCallback onCancelAttempt,
    String? adaptiveDirectHost,
    TransportProtocol? adaptiveDirectProtocol,
  }) {
    bool finished = false;
    Timer? idleTimer;
    StreamSubscription<List<int>>? subscription;
    late final StreamController<List<int>> controller;

    void markFinished() {
      idleTimer?.cancel();
      idleTimer = null;
      finished = true;
    }

    void cancelSubscriptionSafely() {
      final Future<void>? cancelFuture = subscription?.cancel();
      if (cancelFuture != null) {
        unawaited(cancelFuture.catchError((Object _) {}));
      }
    }

    void evictIfAdaptive() {
      if (adaptiveDirectHost != null && adaptiveDirectProtocol != null) {
        _evictFailedProtocol(adaptiveDirectHost, adaptiveDirectProtocol);
      }
    }

    void abortBody(Object error) {
      if (finished) {
        return;
      }
      markFinished();
      onCancelAttempt();
      cancelSubscriptionSafely();
      if (!controller.isClosed) {
        controller.addError(error);
        unawaited(controller.close());
      }
    }

    void resetIdleTimer() {
      idleTimer?.cancel();
      if (finished) {
        return;
      }
      idleTimer = Timer(_bodyIdleTimeout, () {
        if (finished) {
          return;
        }
        evictIfAdaptive();
        abortBody(
          TimeoutException(
            'Response body idle timeout: ${request.url}',
            _bodyIdleTimeout,
          ),
        );
      });
    }

    if (outerAbortTrigger != null) {
      unawaited(
        outerAbortTrigger.then((_) {
          if (finished) {
            return;
          }
          if (request.isTimedOutByCaller) {
            evictIfAdaptive();
          }
          abortBody(http.RequestAbortedException(request.url));
        }),
      );
    }

    controller = StreamController<List<int>>(
      onListen: () {
        if (finished) {
          return;
        }
        resetIdleTimer();
        subscription = response.stream.listen(
          (List<int> chunk) {
            if (finished) {
              return;
            }
            resetIdleTimer();
            controller.add(chunk);
          },
          onError: (Object error, StackTrace stackTrace) {
            if (finished) {
              return;
            }
            markFinished();
            if (_shouldInvalidateProtocolOnError(error, request)) {
              evictIfAdaptive();
            }
            if (!controller.isClosed) {
              controller.addError(error, stackTrace);
            }
          },
          onDone: () {
            markFinished();
            if (!controller.isClosed) {
              unawaited(controller.close());
            }
          },
          cancelOnError: false,
        );
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () {
        final bool wasFinished = finished;
        markFinished();
        if (!wasFinished) {
          onCancelAttempt();
        }
        return subscription?.cancel();
      },
    );

    return http.StreamedResponse(
      controller.stream,
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  void _rememberProtocol(String host, TransportProtocol protocol) {
    final _HostProtocolEntry? previous = _hostProtocols[host];
    _hostProtocols[host] = _HostProtocolEntry(
      protocol: protocol,
      updatedAt: _now(),
    );
    if (_failedProtocols[host]?.protocol == protocol) {
      _failedProtocols.remove(host);
    }
    if (previous?.protocol != protocol) {
      DebugTrace.log('net.protocol_selected', <String, Object?>{
        'host': host,
        'protocol': protocol.name,
      });
      notifyListeners();
    }
  }

  void _evictFailedProtocol(String host, TransportProtocol protocol) {
    final bool removedCache = _hostProtocols[host]?.protocol == protocol;
    if (removedCache) {
      _hostProtocols.remove(host);
    }
    _failedProtocols[host] = _ProtocolCooldownEntry(
      protocol: protocol,
      failedAt: _now(),
    );
    if (removedCache) {
      DebugTrace.log('net.protocol_evicted', <String, Object?>{
        'host': host,
        'protocol': protocol.name,
      });
      notifyListeners();
    }
  }

  bool _isFallbackEligibleError(
    Object error,
    PreparedTransportRequest request,
  ) {
    if (error is http.RequestAbortedException) {
      return false;
    }
    if (error is RhttpWrappedClientException) {
      final RhttpException inner = error.rhttpException;
      if (inner is RhttpCancelException ||
          inner is RhttpInvalidCertificateException) {
        return false;
      }
      return true;
    }
    return error is SocketException ||
        error is HandshakeException ||
        error is TimeoutException ||
        error is http.ClientException;
  }

  bool _shouldInvalidateProtocolOnError(
    Object error,
    PreparedTransportRequest request,
  ) {
    if (error is http.RequestAbortedException) {
      return request.isTimedOutByCaller;
    }
    if (error is RhttpWrappedClientException) {
      final RhttpException inner = error.rhttpException;
      if (inner is RhttpCancelException) {
        return request.isTimedOutByCaller;
      }
      return inner is! RhttpInvalidCertificateException;
    }
    return error is TimeoutException ||
        error is SocketException ||
        error is HandshakeException ||
        error is http.ClientException;
  }

  /// 仅在 TCP 明确于握手/建连阶段（请求未发往对端）失败时返回 true；
  /// 通用 SocketException 可能发生在收到响应正文途中，不视为建连前失败。
  bool _isUnambiguousPreSendTcpConnectError(
    Object error,
    PreparedTransportRequest request,
  ) {
    if (error is http.RequestAbortedException || request.isTimedOutByCaller) {
      return false;
    }
    if (error is RhttpWrappedClientException) {
      return error.rhttpException is RhttpConnectionException;
    }
    return error is HandshakeException;
  }

  Future<http.StreamedResponse> _executeAttempt({
    required PreparedTransportRequest request,
    required TransportProtocol protocol,
    required String? proxyUrl,
    required Future<void>? abortTrigger,
  }) async {
    final TransportAttemptExecutor? injected = _attemptExecutor;
    if (injected != null) {
      return injected(
        request: request,
        protocol: protocol,
        proxyUrl: proxyUrl,
        abortTrigger: abortTrigger,
      );
    }

    final bool nativeReady = await ensureInitialized();
    if (!nativeReady) {
      return _sendWithDartFallback(
        request,
        proxyUrl: proxyUrl,
        abortTrigger: abortTrigger,
      );
    }

    final RhttpClient rhttpClient = await _getOrCreateRhttpClient(
      protocol: protocol,
      followRedirects: request.followRedirects,
      proxyUrl: proxyUrl,
    );

    final CancelToken? cancelToken = abortTrigger == null
        ? null
        : CancelToken();
    if (abortTrigger != null && cancelToken != null) {
      unawaited(abortTrigger.then((_) => cancelToken.cancel()));
    }

    try {
      final HttpStreamResponse response = await rhttpClient.requestStream(
        method: HttpMethod(request.method),
        url: request.url.toString(),
        headers: HttpHeaders.rawMap(request.headers),
        body: request.bodyBytes.isEmpty
            ? null
            : HttpBody.bytes(request.bodyBytes),
        cancelToken: cancelToken,
      );
      final Map<String, String> responseHeaders = <String, String>{};
      for (final MapEntry<String, List<String>> entry
          in response.headerMapList.entries) {
        responseHeaders[entry.key.toLowerCase()] = entry.value.join(', ');
      }
      final int? contentLength = int.tryParse(
        responseHeaders['content-length'] ?? '',
      );
      final int statusCode = response.statusCode;

      if (kDebugMode && response.version == HttpVersion.http3) {
        DebugTrace.log('net.rhttp_http3', <String, Object?>{
          'uri':
              '${request.url.scheme}://${request.url.host}${request.url.path}',
        });
      }

      return http.StreamedResponse(
        response.body.handleError((Object error, StackTrace stackTrace) {
          Error.throwWithStackTrace(
            _wrapRhttpError(error, request.url),
            stackTrace,
          );
        }),
        statusCode,
        contentLength: contentLength,
        request: request.source,
        headers: responseHeaders,
        isRedirect: statusCode >= 300 && statusCode < 400,
        persistentConnection: true,
      );
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
        _wrapRhttpError(error, request.url),
        stackTrace,
      );
    }
  }

  Object _wrapRhttpError(Object error, Uri url) {
    if (error is RhttpCancelException) {
      return http.RequestAbortedException(url);
    }
    if (error is RhttpTimeoutException) {
      return TimeoutException(error.toString());
    }
    if (error is RhttpException) {
      return RhttpWrappedClientException(error.toString(), url, error);
    }
    if (error is http.ClientException ||
        error is TimeoutException ||
        error is IOException) {
      return error;
    }
    return http.ClientException(error.toString(), url);
  }

  Future<RhttpClient> _getOrCreateRhttpClient({
    required TransportProtocol protocol,
    required bool followRedirects,
    required String? proxyUrl,
  }) {
    final String configKey = '$_configGeneration';
    final _PoolSlotKey key = _PoolSlotKey(
      protocol: protocol,
      followRedirects: followRedirects,
      proxyUrl: proxyUrl,
      configKey: configKey,
    );
    return _clientPool[key] ??=
        _createRhttpClient(
          protocol: protocol,
          followRedirects: followRedirects,
          proxyUrl: proxyUrl,
        ).catchError((Object error, StackTrace stackTrace) {
          _clientPool.remove(key);
          Error.throwWithStackTrace(error, stackTrace);
        });
  }

  Future<RhttpClient> _createRhttpClient({
    required TransportProtocol protocol,
    required bool followRedirects,
    required String? proxyUrl,
  }) {
    final NetworkPreferences prefs = _preferences;
    final ProxySettings proxySettings =
        proxyUrl != null && proxyUrl.trim().isNotEmpty
        ? ProxySettings.proxy(proxyUrl)
        : const ProxySettings.noProxy();

    DnsSettings? dnsSettings;
    if (proxyUrl == null) {
      if (prefs.dohEnabled || prefs.hasWildcardHostOverrides) {
        dnsSettings = DnsSettings.dynamic(
          resolver: (String host) => _dnsResolver.resolve(host),
        );
      } else if (prefs.hostIpOverrides.isNotEmpty) {
        dnsSettings = DnsSettings.static(overrides: prefs.hostIpOverrides);
      }
    }

    final ClientSettings settings = ClientSettings(
      httpVersionPref: protocol == TransportProtocol.http3 && proxyUrl == null
          ? HttpVersionPref.http3
          : HttpVersionPref.all,
      timeoutSettings: const TimeoutSettings(
        connectTimeout: _defaultConnectTimeout,
      ),
      throwOnStatusCode: false,
      proxySettings: proxySettings,
      redirectSettings: followRedirects
          ? const RedirectSettings.limited(_defaultMaxRedirects)
          : const RedirectSettings.none(),
      dnsSettings: dnsSettings,
    );
    return RhttpClient.create(settings: settings);
  }

  /// 专用 DoH 客户端：使用静态引导 IP 避免解析 DoH 服务器自身时循环回调。
  Future<Uint8List> _fetchDohPacket(Uri dohUri, Uint8List queryPacket) async {
    String? proxyUrl;
    if (_preferences.mode == NetworkConnectionMode.customProxy) {
      proxyUrl = NetworkPreferences.normalizeProxyUrl(
        _preferences.customProxyUrl,
      );
      if (proxyUrl == null) {
        throw http.ClientException('未配置有效的自定义代理地址。', dohUri);
      }
    } else if (_preferences.mode == NetworkConnectionMode.auto ||
        _preferences.mode == NetworkConnectionMode.systemProxy) {
      final SystemProxyConfig sysProxy = await _systemProxyResolver.resolve();
      proxyUrl = sysProxy.proxyForUri(dohUri);
    }

    final bool nativeReady = await ensureInitialized();
    if (!nativeReady) {
      final http.Client client = _resolveDartFallbackClient(proxyUrl, dohUri);
      final http.Response response = await client.post(
        dohUri,
        headers: const <String, String>{
          'Content-Type': 'application/dns-message',
          'Accept': 'application/dns-message',
        },
        body: queryPacket,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'DoH query failed: HTTP ${response.statusCode}',
          uri: dohUri,
        );
      }
      return response.bodyBytes;
    }

    final String key = '$_configGeneration::${proxyUrl ?? ''}';
    final RhttpClient dohClient = await (_dohClients[key] ??=
        RhttpClient.create(
          settings: ClientSettings(
            httpVersionPref: HttpVersionPref.all,
            timeoutSettings: const TimeoutSettings(
              timeout: Duration(seconds: 4),
              connectTimeout: Duration(seconds: 3),
            ),
            throwOnStatusCode: false,
            proxySettings: proxyUrl != null
                ? ProxySettings.proxy(proxyUrl)
                : const ProxySettings.noProxy(),
            dnsSettings: proxyUrl == null
                ? const DnsSettings.static(
                    overrides: AppDnsResolver.bootstrapDohHosts,
                  )
                : null,
          ),
        ).catchError((Object error, StackTrace stackTrace) {
          _dohClients.remove(key);
          Error.throwWithStackTrace(error, stackTrace);
        }));

    final HttpBytesResponse response = await dohClient.requestBytes(
      method: HttpMethod.post,
      url: dohUri.toString(),
      headers: const HttpHeaders.rawMap(<String, String>{
        'Content-Type': 'application/dns-message',
        'Accept': 'application/dns-message',
      }),
      body: HttpBody.bytes(queryPacket),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(
        'DoH query failed: HTTP ${response.statusCode}',
        uri: dohUri,
      );
    }
    return response.body;
  }

  Future<http.StreamedResponse> _sendWithDartFallback(
    PreparedTransportRequest request, {
    required String? proxyUrl,
    required Future<void>? abortTrigger,
  }) async {
    final http.Client client = _resolveDartFallbackClient(
      proxyUrl,
      request.url,
    );
    final http.AbortableRequest fallbackRequest =
        http.AbortableRequest(
            request.method,
            request.url,
            abortTrigger: abortTrigger,
          )
          ..headers.addAll(request.headers)
          ..followRedirects = request.followRedirects
          ..maxRedirects = request.maxRedirects
          ..bodyBytes = request.bodyBytes;
    return client.send(fallbackRequest);
  }

  /// 兼容降级客户端：仅支持纯 HTTP 代理。
  /// `dart:io` 的 `PROXY host:port` 不会为 `https://` 代理建立 TLS 隧道（会明文发送 CONNECT 与认证头），
  /// 且不支持 `socks5` / `socks5h`；遇到这些协议时直接报错，绝不降级明文或静默直连。
  http.Client _resolveDartFallbackClient(String? proxyUrl, Uri requestUrl) {
    final http.Client? injected = _fallbackClient;
    if (proxyUrl != null && proxyUrl.trim().isNotEmpty) {
      final Uri? proxyUri = Uri.tryParse(proxyUrl);
      final String scheme = proxyUri?.scheme.toLowerCase() ?? '';
      if (proxyUri == null || scheme != 'http' || proxyUri.host.isEmpty) {
        throw http.ClientException(
          '当前兼容传输层不支持代理协议 ${scheme.isEmpty ? proxyUrl : scheme}，已阻止降级明文或静默直连。',
          requestUrl,
        );
      }
      if (injected != null) {
        return injected;
      }
      if (_ownedFallbackClient != null && _ownedFallbackProxyUrl == proxyUrl) {
        return _ownedFallbackClient!;
      }
      _ownedFallbackClient?.close();
      _ownedFallbackProxyUrl = proxyUrl;
      final int port = proxyUri.hasPort ? proxyUri.port : 80;
      final HttpClient ioHttpClient = HttpClient()
        ..findProxy = (_) => 'PROXY ${proxyUri.host}:$port';
      final ProxyCredentials? creds =
          NetworkPreferences.extractProxyCredentials(proxyUrl);
      if (creds != null && !creds.isEmpty) {
        ioHttpClient.addProxyCredentials(
          proxyUri.host,
          port,
          '',
          HttpClientBasicCredentials(creds.username, creds.password),
        );
      }
      _ownedFallbackClient = IOClient(ioHttpClient);
      return _ownedFallbackClient!;
    }

    if (injected != null) {
      return injected;
    }
    if (_ownedFallbackClient != null && _ownedFallbackProxyUrl == null) {
      return _ownedFallbackClient!;
    }
    _ownedFallbackClient?.close();
    _ownedFallbackProxyUrl = null;
    _ownedFallbackClient = http.Client();
    return _ownedFallbackClient!;
  }

  void _disposePool<K>(Map<K, Future<RhttpClient>> pool) {
    final List<Future<RhttpClient>> pending = pool.values.toList(
      growable: false,
    );
    pool.clear();
    for (final Future<RhttpClient> future in pending) {
      unawaited(
        future.then(
          (RhttpClient client) => client.dispose(cancelRunningRequests: false),
          onError: (_) {},
        ),
      );
    }
  }

  @override
  void dispose() {
    _disposePool(_clientPool);
    _disposePool(_dohClients);
    _ownedFallbackClient?.close();
    _ownedFallbackClient = null;
    super.dispose();
  }
}

/// 面向全应用业务层的轻量 `http.Client` 适配器，代理到共享的 [NetworkTransportManager]。
class AdaptiveHttpClient extends http.BaseClient {
  AdaptiveHttpClient({NetworkTransportManager? transportManager})
    : _transportManager = transportManager ?? NetworkTransportManager.instance;

  final NetworkTransportManager _transportManager;
  bool _closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (_closed) {
      throw http.ClientException('HTTP client has been closed.', request.url);
    }
    return _transportManager.send(request);
  }

  @override
  void close() {
    _closed = true;
    super.close();
  }
}
