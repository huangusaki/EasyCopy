import 'dart:async';
import 'dart:collection';

import 'package:reader/config/app_config.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/services/debug_trace.dart';
import 'package:reader/services/local_library_store.dart';
import 'package:reader/services/page_repository.dart';
import 'package:reader/services/uri_keys.dart';

class CollectionUpdateChecker {
  CollectionUpdateChecker(this._store, this._repository, this._onChanged);

  final LocalLibraryStore _store;
  final PageRepository _repository;
  final void Function(Set<String>) _onChanged;
  final _pending = Queue<Future<void> Function()>();
  int _running = 0;
  int _generation = 0;

  void cancel() {
    _generation++;
    _pending.clear();
  }

  Future<void> check(
    List<ProfileLibraryItem> items, {
    required String scope,
    required bool online,
    required bool force,
  }) async {
    cancel();
    if (items.isEmpty) return;
    final generation = _generation;
    final guest = scope == LocalLibraryStore.guestScope;
    final updates = <String>{};
    try {
      final viewed = await _store.viewedChaptersForCollections(scope, items);
      if (generation != _generation) return;
      for (final item in items) {
        final snapshot = viewed[item.href];
        if (snapshot == null || snapshot.chapterIds.isEmpty) continue;
        final id = guest ? snapshot.guestChapterId : item.latestChapterId;
        if (id.isNotEmpty && !snapshot.chapterIds.contains(id)) {
          updates.add(item.href);
        }
        if (guest && online) {
          _pending.add(
            () => _checkGuest(
              item.href,
              snapshot,
              updates,
              generation,
              force: force,
            ),
          );
        }
      }
      _onChanged(Set.unmodifiable(updates));
      _drain();
    } catch (error) {
      DebugTrace.log('collection.read_failed', {'error': error.toString()});
    }
  }

  void _drain() {
    while (_running < 2 && _pending.isNotEmpty) {
      _running++;
      unawaited(
        _pending.removeFirst()().whenComplete(() {
          _running--;
          _drain();
        }),
      );
    }
  }

  Future<void> _checkGuest(
    String href,
    ViewedCatalog snapshot,
    Set<String> updates,
    int generation, {
    required bool force,
  }) async {
    try {
      final uri = AppConfig.resolveNavigationUri(href);
      const scope = LocalLibraryStore.guestScope;
      Set<String>? ids;
      if (!force) {
        final cached = await _repository.readCached(
          PageQueryKey.forUri(uri, authScope: scope),
        );
        if (generation != _generation) return;
        if (cached != null && !cached.envelope.isSoftExpired(DateTime.now())) {
          ids = _catalogIds(cached.page, uri);
        }
      }
      if (ids == null) {
        final fresh = await _repository.loadFresh(uri, authScope: scope);
        if (generation != _generation) return;
        ids = _catalogIds(fresh, uri);
      }
      if (ids == null) return;
      final additions = ids.difference(snapshot.chapterIds);
      final id = additions.contains(snapshot.guestChapterId)
          ? snapshot.guestChapterId
          : additions.firstOrNull ?? '';
      if (id == snapshot.guestChapterId) return;
      final changed = id.isEmpty ? updates.remove(href) : updates.add(href);
      if (changed) _onChanged(Set.unmodifiable(updates));
      await _store.rememberGuestUpdate(href, id);
    } catch (error) {
      DebugTrace.log('collection.check_failed', {'error': error.toString()});
    }
  }

  Set<String>? _catalogIds(SitePage page, Uri uri) {
    if (page is! DetailPageData ||
        UriKeys.catalogPath(page.uri) != UriKeys.catalogPath(uri.toString())) {
      return null;
    }
    final ids = page.siteChapterIds;
    return ids.isEmpty ? null : ids;
  }
}
