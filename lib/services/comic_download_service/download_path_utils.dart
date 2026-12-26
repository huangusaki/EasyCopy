part of '../comic_download_service.dart';

extension _DownloadPathUtils on ComicDownloadService {
  String _chapterFolderName(ReaderPageData page) {
    final String label = page.chapterTitle.trim().isNotEmpty
        ? page.chapterTitle.trim()
        : page.progressLabel.trim();
    if (label.isNotEmpty) {
      return label;
    }

    final Uri uri = Uri.parse(page.uri);
    if (uri.pathSegments.isNotEmpty) {
      return uri.pathSegments.last;
    }
    return page.contentKey.trim().isNotEmpty
        ? page.contentKey.trim()
        : 'chapter';
  }

  String _sanitizePathSegment(String rawValue) {
    final String normalized = cleanComicPathSegment(rawValue);
    if (normalized.isEmpty) {
      return 'untitled';
    }
    return normalized.length <= 80 ? normalized : normalized.substring(0, 80);
  }

  String _joinRelativePath(List<String> segments) {
    return segments
        .map((String segment) => segment.trim())
        .where((String segment) => segment.isNotEmpty)
        .join('/');
  }

  String _parentRelativePath(String value) {
    final String normalized = value.trim().replaceAll('\\', '/');
    final int separatorIndex = normalized.lastIndexOf('/');
    if (separatorIndex <= 0) {
      return '';
    }
    return normalized.substring(0, separatorIndex);
  }

  String _stringValue(Object? value) {
    return value is String ? value.trim() : '';
  }

  String _cachedCatalogHref(CachedComicLibraryEntry entry) {
    if (entry.comicHref.isNotEmpty) return entry.comicHref;
    for (final CachedChapterEntry chapter in entry.chapters) {
      for (final href in [chapter.chapterHref, chapter.sourceUri]) {
        final path = Uri.tryParse(href)?.path;
        if (path != null &&
            path.contains('/chapter/') &&
            !path.endsWith('/chapter/')) {
          return _deriveComicUri(href);
        }
      }
    }
    return '';
  }

  String _cachedComicDetailUri(CachedComicLibraryEntry entry) {
    final href = _cachedCatalogHref(entry);
    if (href.isNotEmpty) return _rewriteAllowedUri(href);
    final String slug = Uri.encodeComponent(
      entry.comicTitle.isEmpty ? 'offline' : entry.comicTitle,
    );
    return AppConfig.resolvePath('/comic/offline/$slug').toString();
  }

  String _preferredStartHref(
    List<ChapterData> chapters, {
    String preferredHref = '',
  }) {
    final String preferredPathKey = _pathKeyForUri(preferredHref);
    if (preferredPathKey.isNotEmpty) {
      for (final ChapterData chapter in chapters) {
        if (_pathKeyForUri(chapter.href) == preferredPathKey) {
          return chapter.href;
        }
      }
    }
    return chapters.isEmpty ? '' : chapters.first.href;
  }

  String _deriveComicUri(String sourceUri) {
    final Uri? parsed = Uri.tryParse(sourceUri);
    if (parsed == null) {
      return '';
    }
    final List<String> segments = parsed.pathSegments;
    final int chapterIndex = segments.indexOf('chapter');
    if (chapterIndex <= 0) {
      return _rewriteAllowedUri(sourceUri);
    }
    final Uri detailUri = parsed.replace(
      pathSegments: segments.take(chapterIndex).toList(growable: false),
      query: null,
    );
    return _rewriteAllowedUri(detailUri.toString());
  }

  String _rewriteAllowedUri(String value) {
    final Uri? uri = Uri.tryParse(value);
    if (uri == null ||
        !uri.hasScheme ||
        !AppConfig.isAllowedNavigationUri(uri)) {
      return value;
    }
    return AppConfig.rewriteToCurrentHost(uri).toString();
  }

  String _comicKeyForUri(String value) {
    final Uri? uri = Uri.tryParse(_rewriteAllowedUri(value));
    if (uri == null) {
      return '';
    }
    final List<String> segments = uri.pathSegments;
    final int chapterIndex = segments.indexOf('chapter');
    final List<String> targetSegments = chapterIndex > 0
        ? segments.take(chapterIndex).toList(growable: false)
        : segments;
    return Uri(pathSegments: targetSegments).path;
  }

  String _pathKeyForUri(String value) => UriKeys.pathKey(value);
}
