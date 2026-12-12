import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:reader/config/app_config.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/services/navigation_request_guard.dart';
import 'package:reader/services/page_cache_store.dart';
import 'package:reader/services/site_page_source.dart';

@immutable
class PageQueryKey {
  const PageQueryKey({required this.routeKey, required this.authScope});

  factory PageQueryKey.forUri(Uri uri, {required String authScope}) {
    return PageQueryKey(
      routeKey: AppConfig.routeKeyForUri(uri),
      authScope: authScope,
    );
  }

  final String routeKey;
  final String authScope;

  @override
  bool operator ==(Object other) {
    return other is PageQueryKey &&
        other.routeKey == routeKey &&
        other.authScope == authScope;
  }

  @override
  int get hashCode => Object.hash(routeKey, authScope);
}

@immutable
class CachedPageHit {
  const CachedPageHit({
    required this.key,
    required this.page,
    required this.envelope,
    this.fromMemory = false,
  });

  final PageQueryKey key;
  final SitePage page;
  final CachedPageEnvelope envelope;
  final bool fromMemory;

  CachedPageHit copyWith({
    PageQueryKey? key,
    SitePage? page,
    CachedPageEnvelope? envelope,
    bool? fromMemory,
  }) {
    return CachedPageHit(
      key: key ?? this.key,
      page: page ?? this.page,
      envelope: envelope ?? this.envelope,
      fromMemory: fromMemory ?? this.fromMemory,
    );
  }
}

class PageRepository {
  PageRepository({
    PageCacheStore? cacheStore,
    required SitePageSource source,
    this.memoryCapacity = 48,
  }) : _cacheStore = cacheStore ?? PageCacheStore.instance,
       _source = source,
       assert(memoryCapacity >= 0);

  final PageCacheStore _cacheStore;
  final SitePageSource _source;
  final int memoryCapacity;

  final LinkedHashMap<PageQueryKey, CachedPageHit> _memoryCache =
      LinkedHashMap<PageQueryKey, CachedPageHit>();
  final Map<PageQueryKey, Future<SitePage>> _inFlightLoads =
      <PageQueryKey, Future<SitePage>>{};
  final Map<PageQueryKey, Future<SitePage?>> _inFlightRevalidations =
      <PageQueryKey, Future<SitePage?>>{};
  int _authenticatedGeneration = 0;
  int _networkGeneration = 0;

  Future<CachedPageHit?> readCached(PageQueryKey key) async {
    final int generation = _generationFor(key.authScope);
    final CachedPageHit? inMemory = _memoryCache.remove(key);
    if (inMemory != null &&
        _isSupportedCache(inMemory.envelope) &&
        !inMemory.envelope.isHardExpired(DateTime.now())) {
      return _memoryCache[key] = inMemory.copyWith(fromMemory: true);
    }

    final CachedPageEnvelope? envelope = await _cacheStore.read(
      key.routeKey,
      authScope: key.authScope,
    );
    if (envelope == null ||
        generation != _generationFor(key.authScope) ||
        !_isSupportedCache(envelope)) {
      return null;
    }

    final CachedPageHit hit = CachedPageHit(
      key: key,
      page: PageCacheStore.restorePage(envelope),
      envelope: envelope,
    );
    _putMemory(hit);
    return hit;
  }

  Future<SitePage> loadFresh(
    Uri uri, {
    required String authScope,
    NavigationRequestContext? requestContext,
  }) {
    final Uri targetUri = AppConfig.rewriteToCurrentHost(uri);
    final PageQueryKey requestedKey = PageQueryKey.forUri(
      targetUri,
      authScope: authScope,
    );
    return _shareRequest(
      _inFlightLoads,
      requestedKey,
      () => _loadFreshInternal(
        targetUri,
        requestedKey: requestedKey,
        generation: _generationFor(authScope),
        requestContext: requestContext,
      ),
    );
  }

  Future<SitePage?> revalidate(
    Uri uri, {
    required PageQueryKey key,
    required CachedPageEnvelope envelope,
    NavigationRequestContext? requestContext,
  }) {
    return _shareRequest(
      _inFlightRevalidations,
      key,
      () => _revalidateInternal(
        uri,
        key: key,
        envelope: envelope,
        generation: _generationFor(key.authScope),
        requestContext: requestContext,
      ),
    );
  }

  Future<Result> _shareRequest<Result>(
    Map<PageQueryKey, Future<Result>> pending,
    PageQueryKey key,
    Future<Result> Function() load,
  ) async {
    final existing = pending[key];
    if (existing != null) return existing;
    final future = load();
    pending[key] = future;
    try {
      return await future;
    } finally {
      if (identical(pending[key], future)) unawaited(pending.remove(key));
    }
  }

  Future<void> removeAuthenticatedEntries() async {
    _authenticatedGeneration += 1;
    _invalidateWhere((PageQueryKey key) => key.authScope != 'guest');
    await _cacheStore.removeAuthenticatedEntries();
  }

  void discardPendingLoads() {
    _networkGeneration++;
    _inFlightLoads.clear();
    _inFlightRevalidations.clear();
  }

  Future<void> writeCachedPage(SitePage page, {required String authScope}) =>
      _storePage(page, authScope, _generationFor(authScope));

  int _generationFor(String authScope) =>
      _networkGeneration +
      (authScope == 'guest' ? 0 : _authenticatedGeneration);

  void _invalidateWhere(bool Function(PageQueryKey key) matches) {
    _memoryCache.removeWhere((key, _) => matches(key));
    _inFlightLoads.removeWhere((key, _) => matches(key));
    _inFlightRevalidations.removeWhere((key, _) => matches(key));
  }

  Future<SitePage> _loadFreshInternal(
    Uri uri, {
    required PageQueryKey requestedKey,
    required int generation,
    NavigationRequestContext? requestContext,
  }) async {
    final SitePage page = await _source.load(
      uri,
      authScope: requestedKey.authScope,
      requestContext: requestContext,
    );
    if (generation != _generationFor(requestedKey.authScope)) {
      return page;
    }

    await _storePage(
      page,
      requestedKey.authScope,
      generation,
      requestedKey: requestedKey,
    );
    return page;
  }

  Future<void> _storePage(
    SitePage page,
    String authScope,
    int generation, {
    PageQueryKey? requestedKey,
  }) async {
    final finalKey = PageQueryKey.forUri(
      Uri.parse(page.uri),
      authScope: _authScopeForPage(page, authScope),
    );
    final CachedPageEnvelope envelope = PageCacheStore.buildEnvelope(
      routeKey: finalKey.routeKey,
      page: page,
      authScope: finalKey.authScope,
    );
    await _cacheStore.writeEnvelope(envelope);
    if (generation != _generationFor(authScope)) {
      return;
    }

    final CachedPageHit hit = CachedPageHit(
      key: finalKey,
      page: page,
      envelope: envelope,
    );
    _putMemory(hit);
    if (requestedKey != null && finalKey != requestedKey) {
      _memoryCache.remove(requestedKey);
    }
  }

  Future<SitePage?> _revalidateInternal(
    Uri uri, {
    required PageQueryKey key,
    required CachedPageEnvelope envelope,
    required int generation,
    NavigationRequestContext? requestContext,
  }) async {
    if (renewsWithoutFetch(uri, envelope)) {
      await _cacheStore.refreshValidation(
        key.routeKey,
        authScope: key.authScope,
      );
      if (generation == _generationFor(key.authScope)) {
        _refreshMemoryValidation(key);
      }
      return null;
    }

    // Use a single fresh request instead of probe + follow-up fetch.
    final SitePage page = await loadFresh(
      uri,
      authScope: key.authScope,
      requestContext: requestContext,
    );
    if (generation != _generationFor(key.authScope)) {
      return null;
    }
    return page;
  }

  bool renewsWithoutFetch(Uri uri, CachedPageEnvelope envelope) {
    // Reader content is effectively immutable after publish; avoid reloading
    // large chapter payloads on soft-expiry and just refresh local validation.
    return envelope.pageType == SitePageType.reader &&
        SitePageRoute.forUri(uri) == SitePageRoute.reader;
  }

  void _refreshMemoryValidation(PageQueryKey key) {
    final CachedPageHit? currentHit = _memoryCache[key];
    if (currentHit == null) {
      return;
    }
    final DateTime now = DateTime.now();
    _putMemory(
      currentHit.copyWith(
        envelope: currentHit.envelope.copyWith(
          fetchedAt: now,
          validatedAt: now,
          lastAccessedAt: now,
        ),
      ),
    );
  }

  void _putMemory(CachedPageHit hit) {
    _memoryCache.remove(hit.key);
    _memoryCache[hit.key] = hit;
    while (_memoryCache.length > memoryCapacity) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
  }

  String _authScopeForPage(SitePage page, String requestedAuthScope) {
    if (page is ProfilePageData && !page.isLoggedIn) {
      return 'guest';
    }
    return requestedAuthScope;
  }

  bool _isSupportedCache(CachedPageEnvelope envelope) {
    return envelope.pageType != SitePageType.reader ||
        envelope.readerCacheVersion == PageCacheStore.readerCacheVersion;
  }
}
