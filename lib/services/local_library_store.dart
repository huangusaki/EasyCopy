import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:reader/config/app_config.dart';
import 'package:reader/models/blocked_content.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/services/uri_keys.dart';
import 'package:sqflite/sqflite.dart' as sqflite;

typedef LocalLibraryDirectoryProvider = Future<Directory> Function();
typedef LocalLibraryNowProvider = DateTime Function();
typedef ViewedCatalog = ({Set<String> chapterIds, String guestChapterId});

class LocalLibraryStore {
  LocalLibraryStore({
    LocalLibraryDirectoryProvider? directoryProvider,
    LocalLibraryNowProvider? now,
    sqflite.DatabaseFactory? databaseFactory,
  }) : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory,
       _now = now ?? DateTime.now,
       _databaseFactory = databaseFactory;

  static final LocalLibraryStore instance = LocalLibraryStore();

  static const String guestScope = 'guest';
  static const String continueReadingScope = 'continue';

  static const int maxHistoryEntries = 200;
  static const String _databaseName = 'library_state.db';
  static const String _collectionsTable = 'collections';
  static const String _historyTable = 'browse_history';
  static const String _blockedTable = 'blocked_content';
  static const String _viewedCatalogsTable = 'viewed_catalogs';
  static const String _createViewedCatalogs =
      '''
    CREATE TABLE $_viewedCatalogsTable (
      scope TEXT NOT NULL,
      comic_path_key TEXT NOT NULL,
      chapter_ids TEXT NOT NULL,
      guest_chapter_id TEXT NOT NULL DEFAULT '',
      PRIMARY KEY (scope, comic_path_key)
    )
  ''';

  final LocalLibraryDirectoryProvider _directoryProvider;
  final LocalLibraryNowProvider _now;
  final sqflite.DatabaseFactory? _databaseFactory;

  Future<void>? _initialization;
  sqflite.Database? _database;
  List<BlockedContentItem> _blockedItems = const <BlockedContentItem>[];
  final ValueNotifier<int> blockedRevisionNotifier = ValueNotifier<int>(0);

  List<BlockedContentItem> get blockedItems => _blockedItems;

  Future<void> ensureInitialized() {
    return _initialization ??= _initialize();
  }

  Future<void> close() async {
    final sqflite.Database? database = _database;
    _database = null;
    _initialization = null;
    _blockedItems = const <BlockedContentItem>[];
    if (database == null) {
      return;
    }
    try {
      await database.close();
    } catch (_) {
      // 清理失败不影响后续流程。
    }
  }

  Future<void> importHistory(
    String scope,
    Iterable<ProfileHistoryItem> items, {
    int maxEntries = maxHistoryEntries,
    int? baseVisitedAtMs,
  }) async {
    await ensureInitialized();
    final String normalizedScope = scope.trim();
    if (normalizedScope.isEmpty) {
      return;
    }
    final int effectiveMaxEntries = maxEntries < 1 ? 1 : maxEntries;
    final int baseMs = baseVisitedAtMs ?? _now().millisecondsSinceEpoch;
    final sqflite.Batch batch = _database!.batch();
    int index = 0;
    for (final ProfileHistoryItem item in items) {
      if (index >= effectiveMaxEntries) {
        break;
      }
      final String comicHref = item.comicHref.trim();
      final String comicPathKey = _pathKeyForHref(comicHref);
      if (comicPathKey.isEmpty) {
        continue;
      }
      final String id = _entryId(normalizedScope, comicPathKey);
      final int visitedAtMs =
          _parseTimestamp(item.visitedAt) ?? (baseMs - index);
      batch.insert(_historyTable, <String, Object?>{
        'id': id,
        'scope': normalizedScope,
        'comic_path_key': comicPathKey,
        'title': item.title.trim(),
        'cover_url': item.coverUrl.trim(),
        'comic_href': comicHref,
        'chapter_label': item.chapterLabel.trim(),
        'chapter_href': item.chapterHref.trim(),
        'visited_at_ms': visitedAtMs,
      }, conflictAlgorithm: sqflite.ConflictAlgorithm.replace);
      index += 1;
    }
    await batch.commit(noResult: true);
    await _trimHistory(normalizedScope);
  }

  Future<bool> isCollected(String scope, String comicHref) async {
    await ensureInitialized();
    final String normalizedScope = scope.trim();
    final String comicPathKey = _pathKeyForHref(comicHref);
    if (normalizedScope.isEmpty || comicPathKey.isEmpty) {
      return false;
    }
    final String id = _entryId(normalizedScope, comicPathKey);
    final List<Map<String, Object?>> rows = await _database!.query(
      _collectionsTable,
      columns: const <String>['id'],
      where: 'id = ?',
      whereArgs: <Object>[id],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<void> upsertCollection(String scope, ProfileLibraryItem item) async {
    await ensureInitialized();
    final String normalizedScope = scope.trim();
    final String href = item.href.trim();
    final String comicPathKey = _pathKeyForHref(href);
    if (normalizedScope.isEmpty || comicPathKey.isEmpty) {
      return;
    }
    final String id = _entryId(normalizedScope, comicPathKey);
    final DateTime now = _now();
    await _database!.insert(_collectionsTable, <String, Object?>{
      'id': id,
      'scope': normalizedScope,
      'comic_path_key': comicPathKey,
      'title': item.title.trim(),
      'cover_url': item.coverUrl.trim(),
      'href': href,
      'subtitle': item.subtitle.trim(),
      'secondary_text': item.secondaryText.trim(),
      'updated_at': item.updatedAt.trim(),
      'added_at_ms': now.millisecondsSinceEpoch,
    }, conflictAlgorithm: sqflite.ConflictAlgorithm.replace);
  }

  Future<void> removeCollection(String scope, String comicHref) =>
      _removeEntry(_collectionsTable, scope, comicHref);

  Future<void> removeHistory(String scope, String comicHref) =>
      _removeEntry(_historyTable, scope, comicHref);

  Future<void> _removeEntry(
    String table,
    String scope,
    String comicHref,
  ) async {
    await ensureInitialized();
    final String normalizedScope = scope.trim();
    final String comicPathKey = _pathKeyForHref(comicHref);
    if (normalizedScope.isEmpty || comicPathKey.isEmpty) {
      return;
    }
    await _database!.delete(
      table,
      where: 'id = ?',
      whereArgs: <Object>[_entryId(normalizedScope, comicPathKey)],
    );
  }

  Future<void> recordViewedCatalog(String scope, DetailPageData page) async {
    final comicPath = UriKeys.catalogPath(page.uri);
    final chapterIds = page.siteChapterIds;
    if (comicPath.isEmpty || chapterIds.isEmpty) return;
    final snapshot = jsonEncode(chapterIds.toList()..sort());
    await ensureInitialized();
    await _database!.execute(
      '''
      WITH previous AS (
        SELECT chapter_ids, guest_chapter_id FROM $_viewedCatalogsTable
        WHERE scope = ?1 AND comic_path_key = ?2
      )
      INSERT OR REPLACE INTO $_viewedCatalogsTable
        (scope, comic_path_key, chapter_ids, guest_chapter_id)
      SELECT ?1, ?2, ?3, COALESCE((SELECT guest_chapter_id FROM previous), '')
      WHERE (SELECT chapter_ids FROM previous) IS NOT ?3
    ''',
      [scope, comicPath, snapshot],
    );
  }

  Future<Map<String, ViewedCatalog>> viewedChaptersForCollections(
    String scope,
    List<ProfileLibraryItem> items,
  ) async {
    if (items.isEmpty) return const {};
    final comicPaths = {
      for (final item in items) item.href: UriKeys.catalogPath(item.href),
    };
    final paths = comicPaths.values.toSet();
    await ensureInitialized();
    final rows = await _database!.query(
      _viewedCatalogsTable,
      columns: ['comic_path_key', 'chapter_ids', 'guest_chapter_id'],
      where:
          'scope = ? AND comic_path_key IN (${List.filled(paths.length, '?').join(', ')})',
      whereArgs: [scope, ...paths],
    );
    final snapshots = <String, ViewedCatalog>{};
    for (final row in rows) {
      final path = row['comic_path_key']! as String;
      final ids = jsonDecode(row['chapter_ids']! as String) as List;
      snapshots[path] = (
        chapterIds: ids.cast<String>().toSet(),
        guestChapterId: row['guest_chapter_id']! as String,
      );
    }
    return {
      for (final entry in comicPaths.entries)
        if (snapshots[entry.value] case final snapshot?) entry.key: snapshot,
    };
  }

  Future<void> rememberGuestUpdate(String href, String chapterId) async {
    await ensureInitialized();
    await _database!.update(
      _viewedCatalogsTable,
      {'guest_chapter_id': chapterId},
      where: 'scope = ? AND comic_path_key = ? AND guest_chapter_id <> ?',
      whereArgs: [guestScope, UriKeys.catalogPath(href), chapterId],
    );
  }

  Future<void> upsertBlocked(BlockedContentItem item) async {
    await ensureInitialized();
    final String type = item.type.name;
    final String key = item.key.trim();
    if (key.isEmpty) {
      return;
    }
    await _database!.insert(_blockedTable, <String, Object?>{
      'id': '$type::$key',
      'type': type,
      'item_key': key,
      'label': item.label.trim(),
      'href': item.href.trim(),
      'added_at_ms': item.addedAtMs > 0
          ? item.addedAtMs
          : _now().millisecondsSinceEpoch,
    }, conflictAlgorithm: sqflite.ConflictAlgorithm.replace);
    await _reloadBlockedItems(notify: true);
  }

  Future<void> removeBlocked(BlockedContentType type, String key) async {
    await ensureInitialized();
    final String normalizedKey = key.trim();
    if (normalizedKey.isEmpty) {
      return;
    }
    await _database!.delete(
      _blockedTable,
      where: 'type = ? AND item_key = ?',
      whereArgs: <Object>[type.name, normalizedKey],
    );
    await _reloadBlockedItems(notify: true);
  }

  Future<({List<BlockedContentItem> items, int total, int page})>
  readBlockedPage({required int page, int pageSize = 20}) async {
    await ensureInitialized();
    final int effectivePageSize = pageSize.clamp(1, 100);
    final int total = _blockedItems.length;
    final int totalPages = total == 0
        ? 1
        : (total + effectivePageSize - 1) ~/ effectivePageSize;
    final int effectivePage = page.clamp(1, totalPages);
    return (
      items: _blockedItems
          .skip((effectivePage - 1) * effectivePageSize)
          .take(effectivePageSize)
          .toList(growable: false),
      total: total,
      page: effectivePage,
    );
  }

  Future<(List<ProfileLibraryItem> items, int total)> readCollectionsPage(
    String scope, {
    required int page,
    int pageSize = 20,
    ProfileCollectionSort sort = AppConfig.defaultProfileCollectionSort,
  }) async {
    await ensureInitialized();
    final String normalizedScope = scope.trim();
    if (normalizedScope.isEmpty) {
      return (const <ProfileLibraryItem>[], 0);
    }
    final int normalizedPage = page < 1 ? 1 : page;
    final int normalizedPageSize = pageSize.clamp(1, 100);
    final int offset = (normalizedPage - 1) * normalizedPageSize;

    final int total =
        sqflite.Sqflite.firstIntValue(
          await _database!.rawQuery(
            'SELECT COUNT(*) FROM $_collectionsTable WHERE scope = ?',
            <Object>[normalizedScope],
          ),
        ) ??
        0;

    final List<Map<String, Object?>> rows = await _readCollectionRows(
      normalizedScope,
      sort: sort,
      limit: normalizedPageSize,
      offset: offset,
    );

    final List<ProfileLibraryItem> items = rows
        .map((Map<String, Object?> row) {
          return ProfileLibraryItem(
            title: (row['title'] as String?)?.trim() ?? '',
            coverUrl: (row['cover_url'] as String?)?.trim() ?? '',
            href: (row['href'] as String?)?.trim() ?? '',
            subtitle: (row['subtitle'] as String?)?.trim() ?? '',
            secondaryText: (row['secondary_text'] as String?)?.trim() ?? '',
            updatedAt: (row['updated_at'] as String?)?.trim() ?? '',
          );
        })
        .where((ProfileLibraryItem item) => item.title.isNotEmpty)
        .toList(growable: false);

    return (items, total);
  }

  Future<List<Map<String, Object?>>> _readCollectionRows(
    String scope, {
    required ProfileCollectionSort sort,
    required int limit,
    required int offset,
  }) {
    switch (sort) {
      case ProfileCollectionSort.readingTime:
        return _database!.rawQuery(
          '''
          SELECT c.*
          FROM $_collectionsTable c
          LEFT JOIN $_historyTable h
            ON h.id = c.id
          WHERE c.scope = ?
          ORDER BY COALESCE(h.visited_at_ms, c.added_at_ms) DESC,
                   c.added_at_ms DESC
          LIMIT ? OFFSET ?
        ''',
          <Object>[scope, limit, offset],
        );
      case ProfileCollectionSort.latestUpdate:
      case ProfileCollectionSort.alphabetical:
        return _database!.query(
          _collectionsTable,
          where: 'scope = ?',
          whereArgs: <Object>[scope],
          orderBy: sort == ProfileCollectionSort.latestUpdate
              ? 'updated_at DESC, added_at_ms DESC'
              : 'title COLLATE NOCASE ASC, added_at_ms DESC',
          limit: limit,
          offset: offset,
        );
    }
  }

  Future<void> recordHistoryFromDetail(String scope, DetailPageData page) =>
      _recordHistory(
        scope,
        comicHref: page.uri,
        title: page.title,
        coverUrl: page.coverUrl,
      );

  Future<void> recordHistoryFromReader(
    String scope,
    ReaderPageData page, {
    required String coverUrl,
  }) => _recordHistory(
    scope,
    comicHref: page.catalogHref,
    title: page.comicTitle,
    coverUrl: coverUrl,
    chapterLabel: page.chapterTitle,
    chapterHref: page.uri,
  );

  Future<void> _recordHistory(
    String scope, {
    required String comicHref,
    required String title,
    required String coverUrl,
    String? chapterLabel,
    String? chapterHref,
  }) async {
    final normalizedScope = scope.trim();
    final path = _pathKeyForHref(comicHref);
    if (normalizedScope.isEmpty || path.isEmpty) return;
    await ensureInitialized();
    await _database!.execute(
      '''
      WITH previous AS (SELECT * FROM $_historyTable WHERE id = ?1)
      INSERT OR REPLACE INTO $_historyTable
        (id, scope, comic_path_key, comic_href, title, cover_url, chapter_label, chapter_href, visited_at_ms)
      VALUES (?1, ?2, ?3, ?4,
        COALESCE(NULLIF(?5, ''), (SELECT title FROM previous), ''),
        COALESCE(NULLIF(?6, ''), (SELECT cover_url FROM previous), ''),
        COALESCE(?7, (SELECT chapter_label FROM previous), ''),
        COALESCE(?8, (SELECT chapter_href FROM previous), ''), ?9)
      ''',
      [
        _entryId(normalizedScope, path),
        normalizedScope,
        path,
        comicHref.trim(),
        title.trim(),
        coverUrl.trim(),
        chapterLabel?.trim(),
        chapterHref?.trim(),
        _now().millisecondsSinceEpoch,
      ],
    );
    await _trimHistory(normalizedScope);
  }

  Future<(List<ProfileHistoryItem> items, int total)> readHistoryPage(
    String scope, {
    required int page,
    int pageSize = 20,
  }) async {
    await ensureInitialized();
    final String normalizedScope = scope.trim();
    if (normalizedScope.isEmpty) {
      return (const <ProfileHistoryItem>[], 0);
    }
    final int normalizedPage = page < 1 ? 1 : page;
    final int normalizedPageSize = pageSize.clamp(1, 100);
    final int offset = (normalizedPage - 1) * normalizedPageSize;

    final int total =
        sqflite.Sqflite.firstIntValue(
          await _database!.rawQuery(
            'SELECT COUNT(*) FROM $_historyTable WHERE scope = ?',
            <Object>[normalizedScope],
          ),
        ) ??
        0;

    final List<Map<String, Object?>> rows = await _database!.query(
      _historyTable,
      where: 'scope = ?',
      whereArgs: <Object>[normalizedScope],
      orderBy: 'visited_at_ms DESC',
      limit: normalizedPageSize,
      offset: offset,
    );

    final List<ProfileHistoryItem> items = rows
        .map(_historyItem)
        .where((ProfileHistoryItem item) => item.title.isNotEmpty)
        .toList(growable: false);

    return (items, total);
  }

  Future<ProfileHistoryItem?> latestContinueReading(String scope) async {
    await ensureInitialized();
    final String normalizedScope = scope.trim();
    if (normalizedScope.isEmpty) {
      return null;
    }
    final List<Map<String, Object?>> rows = await _database!.query(
      _historyTable,
      where: 'scope = ? AND chapter_href != ?',
      whereArgs: <Object>[normalizedScope, ''],
      orderBy: 'visited_at_ms DESC',
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return _historyItem(rows.first);
  }

  ProfileHistoryItem _historyItem(Map<String, Object?> row) {
    final int visitedAtMs = (row['visited_at_ms'] as num?)?.toInt() ?? 0;
    return ProfileHistoryItem(
      title: (row['title'] as String?)?.trim() ?? '',
      coverUrl: (row['cover_url'] as String?)?.trim() ?? '',
      comicHref: (row['comic_href'] as String?)?.trim() ?? '',
      chapterLabel: (row['chapter_label'] as String?)?.trim() ?? '',
      chapterHref: (row['chapter_href'] as String?)?.trim() ?? '',
      visitedAt: visitedAtMs <= 0 ? '' : _formatTimestamp(visitedAtMs),
    );
  }

  Future<void> _initialize() async {
    final Directory directory = await _directoryProvider();
    final String path =
        '${directory.path}${Platform.pathSeparator}$_databaseName';
    final sqflite.DatabaseFactory databaseFactory =
        _databaseFactory ?? sqflite.databaseFactory;
    _database = await databaseFactory.openDatabase(
      path,
      options: sqflite.OpenDatabaseOptions(
        version: 7,
        onCreate: (sqflite.Database db, int version) async {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS $_collectionsTable (
              id TEXT PRIMARY KEY,
              scope TEXT NOT NULL,
              comic_path_key TEXT NOT NULL,
              title TEXT NOT NULL,
              cover_url TEXT NOT NULL,
              href TEXT NOT NULL,
              subtitle TEXT NOT NULL,
              secondary_text TEXT NOT NULL,
              updated_at TEXT NOT NULL DEFAULT '',
              added_at_ms INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE INDEX IF NOT EXISTS idx_collections_scope_added_at
            ON $_collectionsTable(scope, added_at_ms)
          ''');
          await db.execute('''
            CREATE INDEX IF NOT EXISTS idx_collections_scope_updated_at
            ON $_collectionsTable(scope, updated_at)
          ''');
          await db.execute('''
            CREATE INDEX IF NOT EXISTS idx_collections_scope_title
            ON $_collectionsTable(scope, title COLLATE NOCASE)
          ''');
          await db.execute('''
            CREATE TABLE IF NOT EXISTS $_historyTable (
              id TEXT PRIMARY KEY,
              scope TEXT NOT NULL,
              comic_path_key TEXT NOT NULL,
              title TEXT NOT NULL,
              cover_url TEXT NOT NULL,
              comic_href TEXT NOT NULL,
              chapter_label TEXT NOT NULL,
              chapter_href TEXT NOT NULL,
              visited_at_ms INTEGER NOT NULL
            )
          ''');
          await db.execute('''
            CREATE INDEX IF NOT EXISTS idx_history_scope_visited_at
            ON $_historyTable(scope, visited_at_ms)
          ''');
          await db.execute('''
            CREATE TABLE IF NOT EXISTS $_blockedTable (
              id TEXT PRIMARY KEY,
              type TEXT NOT NULL,
              item_key TEXT NOT NULL,
              label TEXT NOT NULL,
              href TEXT NOT NULL,
              added_at_ms INTEGER NOT NULL,
              UNIQUE(type, item_key)
            )
          ''');
          await db.execute('''
            CREATE INDEX IF NOT EXISTS idx_blocked_type_added_at
            ON $_blockedTable(type, added_at_ms DESC)
          ''');
          await db.execute(_createViewedCatalogs);
        },
        onUpgrade: (sqflite.Database db, int oldVersion, int newVersion) async {
          if (oldVersion < 3) {
            await db.execute('''
              ALTER TABLE $_collectionsTable
              ADD COLUMN updated_at TEXT NOT NULL DEFAULT ''
            ''');
            await db.execute('''
              CREATE INDEX IF NOT EXISTS idx_collections_scope_updated_at
              ON $_collectionsTable(scope, updated_at)
            ''');
          }
          if (oldVersion < 4) {
            await db.execute('''
              CREATE INDEX IF NOT EXISTS idx_collections_scope_title
              ON $_collectionsTable(scope, title COLLATE NOCASE)
            ''');
          }
          if (oldVersion < 5) {
            await db.execute('''
              CREATE TABLE IF NOT EXISTS $_blockedTable (
                id TEXT PRIMARY KEY,
                type TEXT NOT NULL,
                item_key TEXT NOT NULL,
                label TEXT NOT NULL,
                href TEXT NOT NULL,
                added_at_ms INTEGER NOT NULL,
                UNIQUE(type, item_key)
              )
            ''');
            await db.execute('''
              CREATE INDEX IF NOT EXISTS idx_blocked_type_added_at
              ON $_blockedTable(type, added_at_ms DESC)
            ''');
          }
          if (oldVersion < 6) {
            await db.execute('DROP TABLE IF EXISTS library_meta');
          }
          if (oldVersion < 7) {
            await db.execute(_createViewedCatalogs);
          }
        },
      ),
    );
    await _reloadBlockedItems();
  }

  Future<void> _reloadBlockedItems({bool notify = false}) async {
    final List<Map<String, Object?>> rows = await _database!.query(
      _blockedTable,
      orderBy: 'type ASC, added_at_ms DESC',
    );
    _blockedItems = rows
        .map(
          (Map<String, Object?> row) => BlockedContentItem(
            type: row['type'] == BlockedContentType.author.name
                ? BlockedContentType.author
                : BlockedContentType.comic,
            key: (row['item_key'] as String?)?.trim() ?? '',
            label: (row['label'] as String?)?.trim() ?? '',
            href: (row['href'] as String?)?.trim() ?? '',
            addedAtMs: (row['added_at_ms'] as num?)?.toInt() ?? 0,
          ),
        )
        .where((BlockedContentItem item) => item.key.isNotEmpty)
        .toList(growable: false);
    if (notify) {
      blockedRevisionNotifier.value += 1;
    }
  }

  Future<void> _trimHistory(String scope) async {
    await _database!.execute(
      '''
      DELETE FROM $_historyTable
      WHERE scope = ?
        AND id NOT IN (
          SELECT id FROM $_historyTable
          WHERE scope = ?
          ORDER BY visited_at_ms DESC
          LIMIT $maxHistoryEntries
        )
    ''',
      <Object>[scope, scope],
    );
  }

  static String _entryId(String scope, String comicPathKey) {
    return '${scope.trim()}::${comicPathKey.trim()}';
  }

  static String _pathKeyForHref(String href) => UriKeys.rawPathKey(href);

  static String _twoDigits(int value) => value >= 10 ? '$value' : '0$value';

  static int? _parseTimestamp(String value) {
    final String trimmed = value.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final int? milliseconds = int.tryParse(trimmed);
    if (milliseconds != null && milliseconds > 0) {
      // 大数按毫秒，小数按秒。
      if (milliseconds > 100000000000) {
        return milliseconds;
      }
      if (milliseconds > 1000000000) {
        return milliseconds * 1000;
      }
    }
    final DateTime? parsed =
        DateTime.tryParse(trimmed) ??
        DateTime.tryParse(trimmed.replaceFirst(' ', 'T'));
    return parsed?.millisecondsSinceEpoch;
  }

  static String _formatTimestamp(int millisecondsSinceEpoch) {
    final DateTime dt = DateTime.fromMillisecondsSinceEpoch(
      millisecondsSinceEpoch,
    ).toLocal();
    return '${dt.year}-${_twoDigits(dt.month)}-${_twoDigits(dt.day)} '
        '${_twoDigits(dt.hour)}:${_twoDigits(dt.minute)}';
  }
}
