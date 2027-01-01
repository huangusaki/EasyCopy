import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';
import 'package:reader/config/app_config.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/services/host_manager.dart';
import 'package:reader/services/js_literal_utils.dart';
import 'package:reader/services/native_engine.dart';
import 'package:reader/services/site_html_rules.dart';
import 'package:reader/services/site_json_utils.dart';

part 'site_html_page_parser/html_helpers.dart';

typedef DetailChapterResultsLoader =
    Future<String> Function(DetailChapterRequest request);

class SiteHtmlPageParseException implements Exception {
  SiteHtmlPageParseException(this.message);

  final String message;

  @override
  String toString() => message;
}

class DetailChapterRequest {
  const DetailChapterRequest({
    required this.pageUri,
    required this.slug,
    required this.ccz,
    required this.dnt,
  });

  final Uri pageUri;
  final String slug;
  final String ccz;
  final String dnt;
}

class SiteHtmlPageParser {
  const SiteHtmlPageParser();

  static const SiteHtmlPageParser instance = SiteHtmlPageParser();

  static final RegExp _spacePattern = RegExp(r'\s+');
  static final RegExp _hexPattern = RegExp(r'^[0-9a-fA-F]+$');

  Future<SitePage> parsePage(
    Uri uri,
    String html, {
    DetailChapterResultsLoader? loadDetailChapterResults,
  }) async {
    final (page, request) = await _parseHtml(
      AppConfig.rewriteToCurrentHost(uri),
      html,
      loadDetailChapterResults != null,
    );
    if (page is! DetailPageData) return page;
    if (request != null && loadDetailChapterResults != null) {
      try {
        final parsed = await parseEncryptedDetailChaptersAsync(
          pageUri: request.pageUri,
          slug: request.slug,
          ccz: request.ccz,
          encryptedResults: await loadDetailChapterResults(request),
        );
        if (parsed.chapters.isNotEmpty) {
          return page.copyWith(
            chapterGroups: parsed.chapterGroups,
            chapters: parsed.chapters,
          );
        }
      } catch (_) {
        // The HTML may already include a usable copy of the chapter list.
      }
    }
    if (page.chapterGroups.isEmpty && page.chapters.isEmpty) {
      throw SiteHtmlPageParseException('详情页章节解析失败：${uri.path}');
    }
    return page;
  }

  // Parse the DOM, script literals and page model together off the UI isolate.
  // Only the caller holds the network callback used by the detail endpoint.
  Future<(SitePage, DetailChapterRequest?)> _parseHtml(
    Uri uri,
    String html,
    bool loadChapters,
  ) {
    final urls = AppConfig.hostManager.uriResolver;
    return Isolate.run(() {
      final Map<String, Object?> payload;
      try {
        payload = NativeEngine.parsePage(html, {
          'uri': uri.toString(),
          'activeHost': urls.base.host,
          'allowedHosts': urls.allowedHosts.toList(),
          'rules': siteHtmlRules,
        });
      } on FormatException catch (error) {
        throw SiteHtmlPageParseException(error.message);
      }

      switch (payload['type']) {
        case 'reader':
          final contentKey = _scriptStringValue(html, 'contentKey');
          final cct = _scriptStringValue(html, 'cct');
          if (contentKey.isNotEmpty && cct.isNotEmpty) {
            try {
              payload['imageUrls'] = parseEncryptedReaderImageUrls(
                uri,
                urls: urls,
                contentKey: contentKey,
                cct: cct,
              );
            } catch (_) {
              // Keep the images extracted from the DOM.
            }
          }
          final page = ReaderPageData.fromJson(payload);
          if (page.imageUrls.isEmpty) {
            throw SiteHtmlPageParseException('阅读页图片解析失败：${uri.path}');
          }
          return (page, null);
        case 'detail':
          payload['comicId'] = extractJsCallStringArg(
            payload['collectAction'] as String,
            'collect',
          );
          final page = DetailPageData.fromJson(payload);
          final request = loadChapters
              ? _buildDetailChapterRequest(uri, html, payload['dnt'] as String)
              : null;
          return (
            page.chapters.isNotEmpty
                ? page
                : page.copyWith(chapters: _flattenChapters(page.chapterGroups)),
            request,
          );
        case 'discover':
          final page = DiscoverPageData.fromJson(payload);
          final inlineList = payload['inlineList'] as String?;
          if (inlineList != null && inlineList.isNotEmpty) {
            return (
              page.copyWith(
                items: _discoverItemsFromInlineList(inlineList, urls.base),
              ),
              null,
            );
          }
          return (page, null);
        default:
          return (SitePage.fromJson(payload), null);
      }
    });
  }

  DetailChapterRequest? _buildDetailChapterRequest(
    Uri uri,
    String html,
    String dnt,
  ) {
    final List<String> segments = uri.pathSegments;
    if (segments.length < 2 || segments.first != 'comic') {
      return null;
    }
    final String slug = _cleanText(segments[1]);
    final String ccz = _scriptStringValue(html, 'ccz');
    if (slug.isEmpty || dnt.isEmpty || ccz.isEmpty) {
      return null;
    }
    return DetailChapterRequest(pageUri: uri, slug: slug, ccz: ccz, dnt: dnt);
  }

  List<String> parseEncryptedReaderImageUrls(
    Uri uri, {
    required SiteUriResolver urls,
    required String contentKey,
    required String cct,
  }) {
    final String encrypted = _cleanText(contentKey);
    if (encrypted.length <= 16) {
      throw SiteHtmlPageParseException('阅读页图片数据为空：${uri.path}');
    }

    final Uint8List plainBytes = _aesCbcDecrypt(
      keyMaterial: cct,
      encrypted: encrypted,
    );
    final Object? decoded = jsonDecode(utf8.decode(plainBytes));
    final List<String> imageUrls = _uniqueStrings(
      asObjectList(decoded).map((Object? item) {
        final String rawUrl = item is String
            ? _cleanText(item)
            : _stringValue(asStringKeyMap(item)['url']);
        if (rawUrl.isEmpty) {
          return '';
        }
        return urls.resolve(rawUrl, currentUri: uri).toString();
      }),
    );
    if (imageUrls.isEmpty) {
      throw SiteHtmlPageParseException('阅读页图片数据格式异常：${uri.path}');
    }
    return imageUrls;
  }

  Future<ParsedDetailChapters> parseEncryptedDetailChaptersAsync({
    required Uri pageUri,
    required String slug,
    required String ccz,
    required String encryptedResults,
  }) => Isolate.run(
    () => parseEncryptedDetailChapters(
      pageUri: pageUri,
      slug: slug,
      ccz: ccz,
      encryptedResults: encryptedResults,
    ),
  );

  ParsedDetailChapters parseEncryptedDetailChapters({
    required Uri pageUri,
    required String slug,
    required String ccz,
    required String encryptedResults,
  }) {
    final String encrypted = _cleanText(encryptedResults);
    if (encrypted.length <= 16) {
      throw SiteHtmlPageParseException('详情页章节数据为空：${pageUri.path}');
    }

    final Uint8List plainBytes = _aesCbcDecrypt(
      keyMaterial: ccz,
      encrypted: encrypted,
    );
    final Object? decoded = jsonDecode(utf8.decode(plainBytes));
    if (decoded is! Map) {
      throw SiteHtmlPageParseException('详情页章节数据格式异常：${pageUri.path}');
    }

    final Map<String, Object?> build = asStringKeyMap(decoded['build']);
    final buildPath = _stringValue(build['path_word']);
    final pathWord = buildPath.isNotEmpty ? buildPath : slug;
    final Map<int, String> typeLabels = _chapterTypeLabels(build['type']);
    final List<ChapterGroupData> groups = _chapterGroupMaps(decoded['groups'])
        .map((Map<String, Object?> group) {
          final String groupName = _normalizeGroupName(
            _stringValue(group['name']),
            pathWord: _stringValue(group['path_word']),
          );
          final List<ChapterData> chapters = asObjectList(group['chapters'])
              .map(asStringKeyMap)
              .map((Map<String, Object?> chapter) {
                final String chapterId = _stringValue(chapter['id']);
                final name = _stringValue(chapter['name']);
                final label = name.isNotEmpty
                    ? name
                    : typeLabels[(chapter['type'] as num?)?.toInt() ?? 0] ??
                          '章节';
                if (chapterId.isEmpty) {
                  return null;
                }
                return ChapterData(
                  label: label,
                  href: pageUri
                      .resolve('/comic/$pathWord/chapter/$chapterId')
                      .toString(),
                );
              })
              .whereType<ChapterData>()
              .toList(growable: false);
          return ChapterGroupData(
            label: groupName,
            chapters: _uniqueBy<ChapterData>(
              chapters,
              (ChapterData chapter) => chapter.href,
            ),
          );
        })
        .where((ChapterGroupData group) => group.chapters.isNotEmpty)
        .toList(growable: false);

    return ParsedDetailChapters(
      chapterGroups: groups,
      chapters: _flattenChapters(groups),
    );
  }

  List<ComicCardData> _discoverItemsFromInlineList(String rawList, Uri base) {
    final Object? decoded;
    try {
      decoded = parseJavaScriptLiteral(rawList);
    } on FormatException {
      return const <ComicCardData>[];
    }
    if (decoded is! List) {
      return const <ComicCardData>[];
    }

    return decoded
        .whereType<Map>()
        .map(asStringKeyMap)
        .map((Map<String, Object?> item) {
          final String pathWord = _stringValue(item['path_word']);
          final String title = _stringValue(item['name']);
          if (pathWord.isEmpty || title.isEmpty) {
            return null;
          }

          final List<LinkAction> authorLinks = asObjectList(item['author'])
              .whereType<Map>()
              .map(asStringKeyMap)
              .map((Map<String, Object?> author) {
                final String label = _stringValue(author['name']);
                final directHref = _stringValue(author['href']);
                final authorPath = _stringValue(author['path_word']);
                final href = directHref.isNotEmpty
                    ? directHref
                    : authorPath.isEmpty
                    ? ''
                    : base.resolve('/author/$authorPath').toString();
                return LinkAction(label: label, href: href);
              })
              .where((LinkAction author) {
                return author.label.isNotEmpty;
              })
              .toList(growable: false);
          final String subtitle = authorLinks.isEmpty
              ? '作者：--'
              : authorLinks.length == 1
              ? '作者：${authorLinks.first.label}'
              : '作者：${authorLinks.first.label} 等${authorLinks.length}位';

          return ComicCardData(
            title: title,
            subtitle: subtitle,
            coverUrl: _stringValue(item['cover']),
            href: base.resolve('/comic/$pathWord').toString(),
            authorLinks: authorLinks,
          );
        })
        .whereType<ComicCardData>()
        .toList(growable: false);
  }
}

class ParsedDetailChapters {
  const ParsedDetailChapters({
    required this.chapterGroups,
    required this.chapters,
  });

  final List<ChapterGroupData> chapterGroups;
  final List<ChapterData> chapters;
}
