import 'package:path_provider/path_provider.dart';
import 'package:reader/services/debug_trace.dart';
import 'package:reader/services/native_engine.dart';
import 'package:reader/services/persistence/atomic_json_file.dart';

class SearchEndpointUnavailable implements Exception {
  const SearchEndpointUnavailable();
}

/// Reads the site's search path and saves it only after a valid API response.
class SearchEndpointResolver {
  SearchEndpointResolver({JsonDirectoryProvider? directoryProvider})
    : _file = AtomicJsonFile<Map<String, String>>(
        directoryProvider: directoryProvider ?? getApplicationSupportDirectory,
        relativePath: 'search_endpoints.json',
        decode: (Object? json) =>
            Map<String, String>.from(json as Map)
              ..removeWhere((_, path) => !_apiPath.hasMatch(path)),
        encode: (value) => value,
      );

  static final SearchEndpointResolver instance = SearchEndpointResolver();
  static final _apiPath = RegExp(r'^/api/[\w-]+(?:[./][\w-]+)*/?$');

  final AtomicJsonFile<Map<String, String>> _file;
  final Map<String, Future<String>> _refreshes = <String, Future<String>>{};
  final Map<String, String> _paths = <String, String>{};
  Map<String, String> _persisted = <String, String>{};
  Future<void>? _initialization;

  Future<void> _initialize() async {
    try {
      _persisted = await _file.read() ?? <String, String>{};
      _paths.addAll(_persisted);
    } catch (_) {
      // The endpoint can still be discovered if local storage is unavailable.
    }
  }

  Future<String?> pathFor(String host) async {
    await (_initialization ??= _initialize());
    return _paths[host];
  }

  Future<void> confirm(String host, String path) async {
    // A slow successful response must not overwrite a newer discovery.
    if (await pathFor(host) != path) return;
    if (_persisted[host] == path) return;
    try {
      await _file.update(
        (current) => <String, String>{...?current, host: path},
      );
      _persisted[host] = path;
    } catch (error) {
      DebugTrace.log('search.endpoint_persist_failed', <String, Object?>{
        'host': host,
        'error': error.toString(),
      });
    }
  }

  Future<String> refresh({
    required String host,
    required String? previousPath,
    required Future<String> Function() loadPage,
  }) async {
    final String? current = await pathFor(host);
    final Future<String>? pending = _refreshes[host];
    if (pending != null) return pending;
    // Another search may have already replaced the endpoint that just failed.
    if (current != null && current != previousPath) return current;

    final Future<String> refresh = _readEndpoint(host, loadPage);
    _refreshes[host] = refresh;
    try {
      return await refresh;
    } finally {
      _refreshes.removeWhere((key, _) => key == host);
    }
  }

  Future<String> _readEndpoint(
    String host,
    Future<String> Function() loadPage,
  ) async {
    final path = await NativeEngine.searchEndpoint(await loadPage());
    if (path == null || !_apiPath.hasMatch(path)) {
      throw const SearchEndpointUnavailable();
    }
    _paths[host] = path;
    return path;
  }
}
