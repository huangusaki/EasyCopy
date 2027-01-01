import 'dart:io';
import 'dart:math' as math;

import 'package:reader/services/comic_image_files.dart';
import 'package:reader/services/native_engine.dart';

class ComicArchiveChapter {
  const ComicArchiveChapter(this.title, this.entries);

  final String title;
  final List<String> entries;
}

class ComicArchivePreview {
  const ComicArchivePreview(this.title, this.chapters);

  final String title;
  final List<ComicArchiveChapter> chapters;

  int get imageCount =>
      chapters.fold(0, (count, chapter) => count + chapter.entries.length);
}

class ComicArchiveChapterFiles {
  const ComicArchiveChapterFiles(this.title, this.files);

  final String title;
  final List<String> files;
}

class ComicArchiveCancelled implements Exception {
  const ComicArchiveCancelled();

  @override
  String toString() => '操作已取消';
}

class ComicArchive {
  const ComicArchive._();

  static Future<ComicArchivePreview> inspect(
    String path, {
    required String title,
  }) async {
    final List<dynamic> chapters = await _run('inspect', path);
    return ComicArchivePreview(title, [
      for (final chapter in chapters)
        ComicArchiveChapter(
          chapter['title'] ?? title,
          (chapter['files'] as List).cast<String>(),
        ),
    ]);
  }

  static Future<List<ComicArchiveChapterFiles>> extract(
    String path,
    ComicArchivePreview preview,
    String outputDirectory, {
    void Function(int, int)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final List<dynamic> files = await _run(
      'extract',
      path,
      output: Directory(outputDirectory).absolute.path,
      chapters: [
        for (final chapter in preview.chapters)
          {'title': chapter.title, 'files': chapter.entries},
      ],
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
    return [
      for (var i = 0; i < files.length; i++)
        ComicArchiveChapterFiles(
          preview.chapters[i].title,
          (files[i] as List).cast<String>(),
        ),
    ];
  }

  static Future<void> encode(
    List<ComicArchiveChapterFiles> chapters,
    String outputPath, {
    void Function(int, int)? onProgress,
    bool Function()? isCancelled,
  }) async {
    await _run(
      'encode',
      outputPath,
      chapters: [
        for (final chapter in chapters)
          {
            'title': cleanComicPathSegment(chapter.title),
            'files': chapter.files,
          },
      ],
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }

  static Future<dynamic> _run(
    String operation,
    String path, {
    String? output,
    List<Map<String, Object>>? chapters,
    void Function(int, int)? onProgress,
    bool Function()? isCancelled,
  }) async {
    try {
      final result = await NativeEngine.archive(
        {
          'op': operation,
          'path': path,
          'extensions': comicImageExtensions.toList(),
          if (output != null) 'output': output,
          if (chapters != null) 'chapters': chapters,
        },
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
      if (result case {'ioError': final String message}) {
        throw FileSystemException(message, path);
      }
      return result;
    } on NativeCancelled {
      throw const ComicArchiveCancelled();
    }
  }
}

final _sortParts = RegExp(r'\d+(?:\.\d+)?|\D+');

Comparator<String> comicArchiveNaturalComparator() {
  final cache = <String, List<(String, num?)>>{};
  List<(String, num?)> tokens(String value) => cache.putIfAbsent(
    value,
    () => [
      for (final m in _sortParts.allMatches(value.toLowerCase()))
        (m[0]!, num.tryParse(m[0]!)),
    ],
  );
  return (left, right) {
    final a = tokens(left);
    final b = tokens(right);
    for (var i = 0; i < math.min(a.length, b.length); i++) {
      final (partA, x) = a[i];
      final (partB, y) = b[i];
      final order = x != null && y != null
          ? x.compareTo(y)
          : partA.compareTo(partB);
      if (order != 0) return order;
    }
    final lengthOrder = a.length.compareTo(b.length);
    return lengthOrder != 0 ? lengthOrder : left.compareTo(right);
  };
}
