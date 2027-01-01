part of '../system_proxy_resolver.dart';

typedef _Handle = ffi.Pointer<ffi.Void>;
typedef _WideString = ffi.Pointer<Utf16>;

final class _IeSettings extends ffi.Struct {
  @ffi.Int32()
  external int autoDetect;
  external _WideString script;
  external _WideString proxy;
  external _WideString bypass;
}

final class _ProxyOptions extends ffi.Struct {
  @ffi.Uint32()
  external int flags;
  @ffi.Uint32()
  external int detectFlags;
  external _WideString script;
  external _Handle reserved;
  @ffi.Uint32()
  external int reservedFlags;
  @ffi.Int32()
  external int autoLogon;
}

final class _ProxyInfo extends ffi.Struct {
  @ffi.Uint32()
  external int accessType;
  external _WideString proxy;
  external _WideString bypass;
}

// Keep PAC downloads and evaluation off the UI isolate. The worker owns the
// native handles, including when a caller stops waiting for a slow script.
final class _WindowsProxy {
  _WindowsProxy({Future<SendPort> Function()? starter})
    : _starter = starter ?? _start;

  static const _timeout = Duration(seconds: 3);
  static const failed = SystemProxyConfig(error: '系统代理脚本解析失败，请检查配置或改用手动代理。');
  final Future<SendPort> Function() _starter;
  Future<SendPort>? _worker;
  Timer? _idle;

  static SystemProxyConfig settings() =>
      using((arena) => _WinHttp(arena).settings());

  Future<SendPort> _ensureWorker() {
    final existing = _worker;
    if (existing != null) return existing;
    late final Future<SendPort> starting;
    starting = _starter().catchError((Object error, StackTrace stack) {
      if (identical(_worker, starting)) _worker = null;
      Error.throwWithStackTrace(error, stack);
    });
    return _worker = starting;
  }

  Future<SendPort> _acquirePort(DateTime deadline) async {
    while (true) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) throw TimeoutException('system-proxy');
      final worker = _ensureWorker();
      final candidate = await worker.timeout(remaining);
      if (identical(_worker, worker)) return candidate;
    }
  }

  Future<SystemProxyConfig> resolveScript(String script, Uri target) async {
    final deadline = DateTime.now().add(_timeout);
    final reply = ReceivePort();
    try {
      final port = await _acquirePort(deadline);
      _idle?.cancel();
      _idle = Timer(const Duration(seconds: 30), close);
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) throw TimeoutException('system-proxy');
      port.send((script, target, reply.sendPort, deadline));
      return await reply.first.timeout(remaining) as SystemProxyConfig;
    } on TimeoutException {
      return const SystemProxyConfig(error: '系统代理解析超时，请检查网络设置。');
    } catch (_) {
      return failed;
    } finally {
      reply.close();
    }
  }

  void close() {
    _idle?.cancel();
    _idle = null;
    final worker = _worker;
    _worker = null;
    if (worker != null) {
      unawaited(worker.then((port) => port.send(null), onError: (_) {}));
    }
  }

  static Future<SendPort> _start() async {
    final ready = ReceivePort();
    try {
      await Isolate.spawn(_serve, ready.sendPort, debugName: 'system-proxy');
      return await ready.first as SendPort;
    } finally {
      ready.close();
    }
  }

  static Future<void> _serve(SendPort ready) => using((arena) async {
    final requests = ReceivePort();
    final api = _WinHttp(arena);
    ready.send(requests.sendPort);
    await for (final request in requests) {
      if (request == null) break;
      final (script, target, reply, deadline) =
          request as (String, Uri, SendPort, DateTime);
      if (DateTime.now().isAfter(deadline)) continue;
      try {
        reply.send(api.resolve(script, target));
      } catch (_) {
        reply.send(failed);
      }
    }
  });
}

final class _WinHttp {
  _WinHttp(this._arena);

  static const _direct = 1; // WINHTTP_ACCESS_TYPE_NO_PROXY
  static const _named = 3; // WINHTTP_ACCESS_TYPE_NAMED_PROXY
  static const _configUrl = 2; // WINHTTP_AUTOPROXY_CONFIG_URL
  // WinHTTP otherwise caches the first path's result for the entire HTTP host.
  static const _noCache =
      0x00080000 | 0x00100000; // NO_CACHE_CLIENT | NO_CACHE_SVC

  final Arena _arena;
  late final _winhttp = _library('winhttp.dll');
  late final _kernel = _library('kernel32.dll');
  late final _free = _kernel
      .lookupFunction<_Handle Function(_Handle), _Handle Function(_Handle)>(
        'GlobalFree',
      );
  late final _lastError = _kernel
      .lookupFunction<ffi.Uint32 Function(), int Function()>('GetLastError');
  late final _read = _winhttp
      .lookupFunction<
        ffi.Int32 Function(ffi.Pointer<_IeSettings>),
        int Function(ffi.Pointer<_IeSettings>)
      >('WinHttpGetIEProxyConfigForCurrentUser');
  late final _lookup = _winhttp
      .lookupFunction<
        ffi.Int32 Function(
          _Handle,
          _WideString,
          ffi.Pointer<_ProxyOptions>,
          ffi.Pointer<_ProxyInfo>,
        ),
        int Function(
          _Handle,
          _WideString,
          ffi.Pointer<_ProxyOptions>,
          ffi.Pointer<_ProxyInfo>,
        )
      >('WinHttpGetProxyForUrl');
  late final _session = _openSession();

  ffi.DynamicLibrary _library(String name) =>
      _arena.using(ffi.DynamicLibrary.open(name), (lib) => lib.close());

  _Handle _openSession() {
    final open = _winhttp
        .lookupFunction<
          _Handle Function(
            _WideString,
            ffi.Uint32,
            _WideString,
            _WideString,
            ffi.Uint32,
          ),
          _Handle Function(_WideString, int, _WideString, _WideString, int)
        >('WinHttpOpen');
    final close = _winhttp
        .lookupFunction<ffi.Int32 Function(_Handle), int Function(_Handle)>(
          'WinHttpCloseHandle',
        );
    final timeouts = _winhttp
        .lookupFunction<
          ffi.Int32 Function(
            _Handle,
            ffi.Int32,
            ffi.Int32,
            ffi.Int32,
            ffi.Int32,
          ),
          int Function(_Handle, int, int, int, int)
        >('WinHttpSetTimeouts');
    final session = open(ffi.nullptr, _direct, ffi.nullptr, ffi.nullptr, 0);
    if (session != ffi.nullptr) {
      _arena.using(session, close);
      timeouts(session, 2000, 2000, 2000, 2000);
    }
    return session;
  }

  String _take(Arena arena, _WideString ptr) {
    if (ptr == ffi.nullptr) return '';
    arena.using(ptr, (p) => _free(p.cast()));
    return ptr.toDartString();
  }

  SystemProxyConfig settings() => using((arena) {
    final config = arena<_IeSettings>();
    final lastError = _lastError;
    if (_read(config) == 0) {
      // ERROR_FILE_NOT_FOUND means the user has no saved proxy configuration.
      if (lastError() == 2) return SystemProxyConfig.none;
      return const SystemProxyConfig(error: '无法读取系统代理，请检查网络设置。');
    }
    final data = config.ref;
    return SystemProxyResolver.parseWindowsProxyString(
      _take(arena, data.proxy),
      rawBypass: _take(arena, data.bypass),
      autoConfigUrl: _take(arena, data.script),
    );
  });

  SystemProxyConfig resolve(String script, Uri target) => using((arena) {
    if (_session == ffi.nullptr) return _WindowsProxy.failed;
    final options = arena<_ProxyOptions>();
    options.ref
      ..flags = target.scheme == 'http' ? _configUrl | _noCache : _configUrl
      ..script = script.toNativeUtf16(allocator: arena);
    final result = arena<_ProxyInfo>();
    if (_lookup(
          _session,
          target.toString().toNativeUtf16(allocator: arena),
          options,
          result,
        ) ==
        0) {
      return _WindowsProxy.failed;
    }
    final info = result.ref;
    final proxy = _take(arena, info.proxy);
    final bypass = _take(arena, info.bypass);
    if (info.accessType == _direct) return SystemProxyConfig.none;
    if (info.accessType != _named) return _WindowsProxy.failed;
    final resolved = SystemProxyResolver.parseWindowsProxyString(
      proxy,
      rawBypass: bypass,
    );
    return resolved.hasProxy ? resolved : _WindowsProxy.failed;
  });
}
