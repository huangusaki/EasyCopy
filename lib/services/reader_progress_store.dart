import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:reader/services/persistence/serial_executor.dart';
import 'package:reader/services/uri_keys.dart';
import 'package:sqflite/sqflite.dart' as sqflite;

typedef ReaderProgressDirectoryProvider = Future<Directory> Function();
typedef ReaderProgressNowProvider = DateTime Function();

enum ReaderProgressMode { scroll, paged }

/// 视口中心所在的图片及其在图内的相对位置。
typedef ReaderScrollAnchor = ({int index, double fraction});

@immutable
class ReaderPosition {
  const ReaderPosition({
    required this.mode,
    this.offset = 0,
    this.pageIndex = 0,
    this.pageOffset = 0,
    this.anchor,
  });

  factory ReaderPosition.scroll({
    double offset = 0,
    ReaderScrollAnchor? anchor,
  }) {
    return ReaderPosition(
      mode: ReaderProgressMode.scroll,
      offset: offset,
      anchor: anchor,
    );
  }

  factory ReaderPosition.paged({int pageIndex = 0, double pageOffset = 0}) {
    return ReaderPosition(
      mode: ReaderProgressMode.paged,
      pageIndex: pageIndex,
      pageOffset: pageOffset,
    );
  }

  final ReaderProgressMode mode;
  final double offset;
  final int pageIndex;
  final double pageOffset;
  final ReaderScrollAnchor? anchor;

  bool get isScroll => mode == ReaderProgressMode.scroll;

  bool get isPaged => mode == ReaderProgressMode.paged;
}

@immutable
class ReaderProgressEntry {
  const ReaderProgressEntry({
    required this.comicPathKey,
    required this.position,
    required this.chapterPathKey,
  });

  factory ReaderProgressEntry.fromRow(Map<String, Object?> row) {
    final mode = (row['mode'] as String?)?.trim();
    final index = ((row['page_index'] as num?) ?? 0).round().clamp(0, 999999);
    final pageOffset = ((row['page_offset'] as num?) ?? 0).toDouble();
    return ReaderProgressEntry(
      comicPathKey: (row['comic_path_key'] as String?)?.trim() ?? '',
      chapterPathKey: (row['chapter_path_key'] as String?)?.trim() ?? '',
      position: mode == 'paged'
          ? ReaderPosition.paged(pageIndex: index, pageOffset: pageOffset)
          : ReaderPosition.scroll(
              offset: ((row['offset'] as num?) ?? 0).toDouble(),
              anchor: mode == 'scrollImage'
                  ? (index: index, fraction: pageOffset)
                  : null,
            ),
    );
  }

  final String comicPathKey;
  final String chapterPathKey;
  final ReaderPosition position;

  Map<String, Object?> toRow(DateTime updatedAt) {
    // 滚动和翻页互斥，复用原页码、页内偏移列，不改表或批量转换旧进度。
    final anchor = position.anchor;
    return <String, Object?>{
      'comic_path_key': comicPathKey,
      'chapter_path_key': chapterPathKey,
      'mode': switch (position.mode) {
        ReaderProgressMode.scroll => anchor == null ? 'scroll' : 'scrollImage',
        ReaderProgressMode.paged => 'paged',
      },
      'offset': position.offset,
      'page_index': anchor?.index ?? position.pageIndex,
      'page_offset': anchor?.fraction ?? position.pageOffset,
      'updated_at': updatedAt.toIso8601String(),
    };
  }
}

class ReaderProgressStore {
  ReaderProgressStore({
    ReaderProgressDirectoryProvider? directoryProvider,
    ReaderProgressNowProvider? now,
    sqflite.DatabaseFactory? databaseFactory,
  }) : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory,
       _now = now ?? DateTime.now,
       _databaseFactory = databaseFactory;

  static final ReaderProgressStore instance = ReaderProgressStore();

  static const String _tableName = 'reader_progress';
  static const String _visitedTableName = 'reader_visited_chapters';
  static const String _databaseName = 'reader_state.db';
  static const String _createTableStatement =
      '''
    CREATE TABLE $_tableName (
      comic_path_key TEXT PRIMARY KEY,
      chapter_path_key TEXT NOT NULL DEFAULT '',
      mode TEXT NOT NULL DEFAULT 'scroll',
      offset REAL NOT NULL DEFAULT 0,
      page_index INTEGER NOT NULL DEFAULT 0,
      page_offset REAL NOT NULL DEFAULT 0,
      updated_at TEXT NOT NULL DEFAULT ''
    )
  ''';
  static const String _createVisitedTable =
      '''
    CREATE TABLE $_visitedTableName (
      comic_path_key TEXT NOT NULL,
      chapter_path_key TEXT NOT NULL,
      PRIMARY KEY (comic_path_key, chapter_path_key)
    )
  ''';

  final ReaderProgressDirectoryProvider _directoryProvider;
  final ReaderProgressNowProvider _now;
  final sqflite.DatabaseFactory? _databaseFactory;

  Future<void>? _initialization;
  final SerialExecutor _writes = SerialExecutor();
  sqflite.Database? _database;
  final Map<String, ReaderProgressEntry> _entries = {};
  final Map<String, Set<String>> _visitedChapters = <String, Set<String>>{};
  final ValueNotifier<int> chapterRevision = ValueNotifier<int>(0);

  Future<void> ensureInitialized() {
    return _initialization ??= _initialize();
  }

  Future<ReaderPosition?> readPosition({
    required String catalogHref,
    required String chapterHref,
  }) async {
    await ensureInitialized();
    final (comicPathKey, chapterPathKey) = _progressKeys(
      catalogHref,
      chapterHref,
    );
    if (chapterPathKey.isEmpty) return null;
    final ReaderProgressEntry? entry = _entries[comicPathKey];
    if (entry == null || entry.chapterPathKey != chapterPathKey) {
      return null;
    }
    return entry.position;
  }

  String? latestChapterPathKeyForCatalog(String catalogHref) {
    final String targetComicPathKey = UriKeys.rawPathKey(catalogHref);
    if (targetComicPathKey.isEmpty) {
      return null;
    }
    final ReaderProgressEntry? entry = _entries[targetComicPathKey];
    if (entry == null || entry.chapterPathKey.isEmpty) {
      return null;
    }
    return entry.chapterPathKey;
  }

  Set<String> visitedChapterPathKeysForCatalog(String catalogHref) {
    return UnmodifiableSetView<String>(
      _visitedChapters[UriKeys.rawPathKey(catalogHref)] ?? const <String>{},
    );
  }

  Future<void> markChapterOpened({
    required String catalogHref,
    required String chapterHref,
  }) => _saveProgress(catalogHref, chapterHref);

  Future<void> writePosition(
    ReaderPosition position, {
    required String catalogHref,
    required String chapterHref,
  }) => _saveProgress(catalogHref, chapterHref, position: position);

  Future<void> _saveProgress(
    String catalogHref,
    String chapterHref, {
    ReaderPosition? position,
  }) async {
    await ensureInitialized();
    final (comicPathKey, chapterPathKey) = _progressKeys(
      catalogHref,
      chapterHref,
    );
    if (chapterPathKey.isEmpty) return;
    final normalized = position == null ? null : _normalizePosition(position);
    await _writes.run(() {
      final existing = _entries[comicPathKey];
      final nextPosition =
          normalized ??
          (existing != null && existing.chapterPathKey == chapterPathKey
              ? existing.position
              : ReaderPosition.scroll());
      return _persistEntry(
        ReaderProgressEntry(
          comicPathKey: comicPathKey,
          chapterPathKey: chapterPathKey,
          position: nextPosition,
        ),
      );
    });
  }

  Future<void> remove(String catalogHref) async {
    await ensureInitialized();
    final String comicPathKey = UriKeys.rawPathKey(catalogHref);
    if (comicPathKey.isEmpty) {
      return;
    }
    await _writes.run(() async {
      await _database!.transaction((sqflite.Transaction transaction) async {
        for (final String table in <String>[_tableName, _visitedTableName]) {
          await transaction.delete(
            table,
            where: 'comic_path_key = ?',
            whereArgs: <Object>[comicPathKey],
          );
        }
      });
      _entries.remove(comicPathKey);
      _visitedChapters.remove(comicPathKey);
      chapterRevision.value += 1;
    });
  }

  Future<void> close() async {
    await _writes.run(() {});
    final sqflite.Database? database = _database;
    _database = null;
    _initialization = null;
    _entries.clear();
    _visitedChapters.clear();
    if (database == null) {
      return;
    }
    try {
      await database.close();
    } catch (_) {
      return;
    }
  }

  Future<void> _initialize() async {
    final String path = await _databasePath();
    final sqflite.DatabaseFactory databaseFactory =
        _databaseFactory ?? sqflite.databaseFactory;
    _database = await databaseFactory.openDatabase(
      path,
      options: sqflite.OpenDatabaseOptions(
        version: 3,
        onCreate: (sqflite.Database db, int version) async {
          await db.execute(_createTableStatement);
          await db.execute(_createVisitedTable);
        },
        onUpgrade: (sqflite.Database db, int oldVersion, int newVersion) async {
          await db.execute(_createVisitedTable);
          await db.execute('''
            INSERT OR IGNORE INTO $_visitedTableName (comic_path_key, chapter_path_key)
            SELECT comic_path_key, chapter_path_key FROM $_tableName
            WHERE comic_path_key != '' AND chapter_path_key != ''
          ''');
        },
        // v2.8.0 和 v2.9.0 已使用同一库版本，仍有旧时间索引。
        onOpen: (db) =>
            db.execute('DROP INDEX IF EXISTS idx_reader_progress_updated_at'),
      ),
    );

    final rows = await _database!.rawQuery('''
      SELECT comic_path_key, chapter_path_key, mode, offset, page_index, page_offset
      FROM $_tableName
    ''');
    for (final row in rows) {
      final entry = ReaderProgressEntry.fromRow(row);
      _entries[entry.comicPathKey] = entry;
    }
    final List<Map<String, Object?>> visitedRows = await _database!.query(
      _visitedTableName,
    );
    _visitedChapters.clear();
    for (final Map<String, Object?> row in visitedRows) {
      _visitedChapters
          .putIfAbsent(row['comic_path_key']! as String, () => <String>{})
          .add(row['chapter_path_key']! as String);
    }
  }

  Future<String> _databasePath() async {
    final Directory directory = await _directoryProvider();
    await directory.create(recursive: true);
    return '${directory.path}${Platform.pathSeparator}$_databaseName';
  }

  ReaderPosition _normalizePosition(ReaderPosition position) {
    if (position.isPaged) {
      return ReaderPosition.paged(
        pageIndex: position.pageIndex < 0 ? 0 : position.pageIndex,
        pageOffset: position.pageOffset.isFinite && position.pageOffset >= 0
            ? position.pageOffset
            : 0,
      );
    }
    return ReaderPosition.scroll(
      anchor: position.anchor,
      offset: position.offset.isFinite && position.offset >= 0
          ? position.offset
          : 0,
    );
  }

  (String, String) _progressKeys(String catalogHref, String chapterHref) {
    final String catalog = UriKeys.rawPathKey(catalogHref);
    final String chapter = UriKeys.rawPathKey(chapterHref);
    return (catalog.isEmpty ? chapter : catalog, chapter);
  }

  Future<void> _persistEntry(ReaderProgressEntry entry) async {
    final bool chapterChanged =
        _entries[entry.comicPathKey]?.chapterPathKey != entry.chapterPathKey;
    final bool firstVisit =
        !(_visitedChapters[entry.comicPathKey]?.contains(
              entry.chapterPathKey,
            ) ??
            false);
    await _database!.transaction((sqflite.Transaction transaction) async {
      await transaction.insert(
        _tableName,
        entry.toRow(_now()),
        conflictAlgorithm: sqflite.ConflictAlgorithm.replace,
      );
      if (firstVisit) {
        await transaction.insert(_visitedTableName, <String, Object>{
          'comic_path_key': entry.comicPathKey,
          'chapter_path_key': entry.chapterPathKey,
        }, conflictAlgorithm: sqflite.ConflictAlgorithm.ignore);
      }
    });
    _entries[entry.comicPathKey] = entry;
    _visitedChapters
        .putIfAbsent(entry.comicPathKey, () => <String>{})
        .add(entry.chapterPathKey);
    if (firstVisit || chapterChanged) chapterRevision.value += 1;
  }
}
