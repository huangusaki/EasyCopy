import 'package:reader/config/app_config.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/services/local_comic.dart';
import 'package:reader/services/page_cache_store.dart';

typedef ReaderNavigationPageLoader =
    Future<ReaderPageData?> Function(Uri uri, {required String authScope});
typedef RepairCatalog = ({DetailPageData page, DateTime validatedAt});
typedef ReaderNavigationDetailLoader =
    Future<RepairCatalog?> Function(Uri uri, {required String authScope});

class ReaderNavigationRepairer {
  ({DetailPageData page, String scope, DateTime expires})? _catalog;

  void rememberCatalog(
    DetailPageData page,
    String authScope,
    DateTime validatedAt,
  ) {
    // 已下载的首末章不代表站点目录的首末章。
    if (page.isDownloadedCatalog) return;
    _catalog = (
      page: page,
      scope: authScope,
      expires: validatedAt.add(PageCachePolicy.detailPage.softTtl),
    );
  }

  DetailPageData? _cachedCatalog(String href, String scope) {
    final catalog = _catalog;
    if (catalog == null ||
        catalog.scope != scope ||
        catalog.page.uri != href ||
        !DateTime.now().isBefore(catalog.expires)) {
      return null;
    }
    return catalog.page;
  }

  bool hasConfirmedNavigation(ReaderPageData page, String scope) {
    final links = _cachedCatalog(page.catalogHref, scope)?.adjacentTo(page.uri);
    return links != null &&
        (page.prevHref.isNotEmpty || links.prevHref.isEmpty) &&
        (page.nextHref.isNotEmpty || links.nextHref.isEmpty);
  }

  Future<ReaderPageData> repair(
    ReaderPageData page, {
    required String authScope,
    required ReaderNavigationPageLoader loadReaderPage,
    required ReaderNavigationDetailLoader loadDetailPage,
    String preferredCatalogHref = '',
  }) async {
    if (isLocalComic(page.uri) ||
        !page.hasMissingChapterNavigation ||
        hasConfirmedNavigation(page, authScope)) {
      return page;
    }

    final Uri? detailUri = _detailUriForPage(
      page,
      preferredCatalogHref: preferredCatalogHref,
    );
    if (detailUri != null) {
      try {
        var detailPage = _cachedCatalog(detailUri.toString(), authScope);
        var links = detailPage?.adjacentTo(page.uri);
        if (links == null) {
          final result = await loadDetailPage(detailUri, authScope: authScope);
          if (result != null) {
            detailPage = result.page;
            rememberCatalog(detailPage, authScope, result.validatedAt);
            links = detailPage.adjacentTo(page.uri);
          }
        }
        if (detailPage != null && links != null) {
          return page.mergeMissingNavigation(
            prevHref: links.prevHref,
            nextHref: links.nextHref,
            catalogHref: detailPage.uri,
          );
        }
      } catch (_) {
        // 没有可用目录时，才尝试从章节页补齐链接。
      }
    }

    try {
      final ReaderPageData? freshReaderPage = await loadReaderPage(
        Uri.parse(page.uri),
        authScope: authScope,
      );
      if (freshReaderPage != null) {
        return page.mergeMissingNavigation(
          prevHref: freshReaderPage.prevHref,
          nextHref: freshReaderPage.nextHref,
          catalogHref: freshReaderPage.catalogHref,
        );
      }
    } catch (_) {
      // 修复失败保留原页面，后续可重试。
    }
    return page;
  }

  static Uri? _detailUriForPage(
    ReaderPageData page, {
    required String preferredCatalogHref,
  }) {
    for (final String candidate in <String>[
      preferredCatalogHref,
      page.catalogHref,
    ]) {
      final String trimmed = candidate.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      final Uri resolved = AppConfig.resolveNavigationUri(
        trimmed,
        currentUri: Uri.parse(page.uri),
      );
      if (AppConfig.isDetailCatalogUri(resolved)) {
        return resolved;
      }
    }

    final Uri readerUri = AppConfig.rewriteToCurrentHost(Uri.parse(page.uri));
    final List<String> segments = readerUri.pathSegments;
    final int chapterIndex = segments.indexOf('chapter');
    if (chapterIndex <= 0) {
      return null;
    }
    return readerUri.replace(
      pathSegments: segments.take(chapterIndex).toList(growable: false),
      queryParameters: null,
      fragment: null,
    );
  }
}
