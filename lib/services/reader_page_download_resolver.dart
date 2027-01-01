import 'package:reader/config/app_config.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/services/network_transport.dart';
import 'package:reader/services/system_proxy_resolver.dart';
import 'package:reader/services/uri_keys.dart';

typedef ReaderPageMaybeLoader = Future<ReaderPageData?> Function(Uri uri);
typedef ReaderPageLoader = Future<ReaderPageData> Function(Uri uri);

class ReaderPageDownloadResolver {
  const ReaderPageDownloadResolver({
    required ReaderPageMaybeLoader loadFromStorageCache,
    required ReaderPageMaybeLoader loadFromPageCache,
    required ReaderPageLoader loadFromLightweightSource,
    ReaderPageLoader? loadFromWebViewFallback,
  }) : _loadFromStorageCache = loadFromStorageCache,
       _loadFromPageCache = loadFromPageCache,
       _loadFromLightweightSource = loadFromLightweightSource,
       _loadFromWebViewFallback = loadFromWebViewFallback;

  final ReaderPageMaybeLoader _loadFromStorageCache;
  final ReaderPageMaybeLoader _loadFromPageCache;
  final ReaderPageLoader _loadFromLightweightSource;
  final ReaderPageLoader? _loadFromWebViewFallback;

  Future<ReaderPageData> resolve(Uri chapterUri) async {
    final ReaderPageData? pageCachedPage = await _loadFromPageCache(chapterUri);
    if (_hasRemoteImageList(chapterUri, pageCachedPage)) {
      return pageCachedPage!;
    }

    // Final image integrity is checked by the downloader against the active root.
    final ReaderPageData? storageCachedPage = await _loadFromStorageCache(
      chapterUri,
    );
    if (_hasUsableImageList(chapterUri, storageCachedPage)) {
      return storageCachedPage!;
    }

    return resolveRemote(chapterUri);
  }

  Future<ReaderPageData> resolveRemote(Uri chapterUri) async {
    try {
      final ReaderPageData lightweightPage = await _loadFromLightweightSource(
        chapterUri,
      );
      if (!_hasRemoteImageList(chapterUri, lightweightPage)) {
        throw StateError('章节解析失败');
      }
      return lightweightPage;
    } on SystemProxyConfigurationException {
      rethrow;
    } catch (_) {
      if (_loadFromWebViewFallback == null ||
          !NetworkTransportManager.instance.allowsWebView()) {
        rethrow;
      }
      // Let WebView fallback handle parser incompatibilities.
    }

    final ReaderPageData page = await _loadFromWebViewFallback(chapterUri);
    if (!_hasRemoteImageList(chapterUri, page)) {
      throw StateError('章节解析失败');
    }
    return page;
  }

  // 允许站点切换域名、补尾斜杠或查询参数，不接受重定向到另一章。
  static bool matchesChapter(Uri chapter, String href) {
    final uri = Uri.tryParse(href);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        AppConfig.rewriteToCurrentHost(uri).authority ==
            AppConfig.rewriteToCurrentHost(chapter).authority &&
        UriKeys.catalogPath(href) == UriKeys.catalogPath(chapter.toString());
  }

  bool _hasUsableImageList(Uri chapter, ReaderPageData? page) {
    return page != null &&
        page.imageUrls.isNotEmpty &&
        matchesChapter(chapter, page.uri);
  }

  bool _hasRemoteImageList(Uri chapter, ReaderPageData? page) {
    return _hasUsableImageList(chapter, page) &&
        page!.imageUrls.every((String url) {
          final Uri? uri = Uri.tryParse(url);
          return uri != null &&
              (uri.scheme == 'http' || uri.scheme == 'https') &&
              uri.host.isNotEmpty;
        });
  }
}
