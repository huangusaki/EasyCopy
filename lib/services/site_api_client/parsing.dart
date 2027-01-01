part of '../site_api_client.dart';

extension _SiteApiParsing on SiteApiClient {
  ProfileUserData _parseUser(Map<String, Object?> payload) {
    final Map<String, Object?> results = asStringKeyMap(payload['results']);
    final String userId = pickString(results, <String>[
      'user_id',
      'id',
      'uuid',
    ]);
    final String username = pickString(results, <String>[
      'username',
      'mobile',
      'email',
    ]);
    final String nickname = pickString(results, <String>['nickname', 'name']);
    return ProfileUserData(
      userId: userId,
      username: username.isEmpty ? '未命名用户' : username,
      nickname: nickname,
    );
  }

  ({
    Map<String, Object?> source,
    String pathWord,
    String title,
    String coverUrl,
    String href,
  })
  _parseComicFields(Map<String, Object?> item, {bool history = false}) {
    final comic = _firstNonEmptyMap(item, [
      'comic',
      'comic_info',
      'cartoon',
      if (!history) 'results',
    ]);
    final source = comic.isEmpty ? item : comic;
    final pathWord = pickString(source, const [
      'path_word',
      'pathWord',
      'slug',
    ]);
    return (
      source: source,
      pathWord: pathWord,
      title: pickString(source, const ['name', 'title']),
      coverUrl: pickString(source, const ['cover', 'cover_url', 'image']),
      href: _buildComicHref(pathWord, source, item),
    );
  }

  List<ProfileLibraryItem> _parseCollections(
    List<Map<String, Object?>> results, {
    required ProfileCollectionSort sort,
  }) {
    final List<ProfileLibraryItem> items = results
        .map((Map<String, Object?> item) {
          final comic = _parseComicFields(item);
          final source = comic.source;
          final String updatedAt = pickFirstString(
            <Map<String, Object?>>[source, item],
            const <String>[
              'datetime_updated',
              'updated_at',
              'updatedAt',
              'last_update_time',
              'last_update_at',
              'update_time',
            ],
          );
          final latestChapterName = pickString(source, const [
            'last_chapter_name',
          ]);
          return ProfileLibraryItem(
            title: comic.title,
            coverUrl: comic.coverUrl,
            href: comic.href,
            subtitle: pickString(source, <String>[
              'author_name',
              'author',
              'subtitle',
            ]),
            secondaryText: latestChapterName.isNotEmpty
                ? '最新：$latestChapterName'
                : pickString(source, const ['datetime_updated', 'status']),
            updatedAt: updatedAt,
            latestChapterId: pickString(source, const ['last_chapter_id']),
          );
        })
        .where((ProfileLibraryItem item) => item.title.isNotEmpty)
        .toList(growable: false);
    if (sort == ProfileCollectionSort.latestUpdate) {
      items.sort(_compareByUpdatedDesc);
    }
    return items;
  }

  List<ProfileHistoryItem> _parseHistory(List<Map<String, Object?>> results) {
    return results
        .map((Map<String, Object?> item) {
          final comic = _parseComicFields(item, history: true);
          final Map<String, Object?> chapter = _firstNonEmptyMap(item, <String>[
            'chapter',
            'last_chapter',
            'browse',
          ]);
          final Map<String, Object?> browse = _firstNonEmptyMap(item, <String>[
            'browse',
            'last_browse',
          ]);
          final String chapterUuidFromChapter = pickString(
            chapter,
            const <String>['uuid', 'chapter_uuid', 'id'],
          );
          final String chapterUuid = chapterUuidFromChapter.isNotEmpty
              ? chapterUuidFromChapter
              : pickString(item, const <String>['last_chapter_id']);
          final String chapterLabelFromChapter = pickString(
            chapter,
            const <String>['name', 'title', 'chapter_name'],
          );
          final String chapterLabel = chapterLabelFromChapter.isNotEmpty
              ? chapterLabelFromChapter
              : pickString(item, const <String>['last_chapter_name']);
          return ProfileHistoryItem(
            title: comic.title,
            coverUrl: comic.coverUrl,
            comicHref: comic.href,
            chapterLabel: chapterLabel,
            chapterHref: _buildChapterHref(comic.pathWord, chapterUuid),
            visitedAt: pickFirstString(
              <Map<String, Object?>>[item, browse],
              const <String>[
                'datetime_created',
                'datetime_updated',
                'created_at',
                'updated_at',
                'browse_at',
                'browse_time',
                'read_at',
                'read_time',
              ],
            ),
          );
        })
        .where((ProfileHistoryItem item) => item.title.isNotEmpty)
        .toList(growable: false);
  }

  ComicCardData _parseSearchComic(Map<String, Object?> item) {
    final comic = _parseComicFields(item);
    final source = comic.source;
    final authors = _searchAuthorLinks(source);
    final authorText = authors.isEmpty
        ? pickString(source, const ['author_name', 'author'])
        : authors.map((author) => author.label).join(' / ');
    return ComicCardData(
      title: comic.title,
      subtitle: authorText.isEmpty ? '作者：--' : '作者：$authorText',
      secondaryText: pickString(source, <String>[
        'datetime_updated',
        'status',
        'brief',
      ]),
      coverUrl: comic.coverUrl,
      href: comic.href,
      authorLinks: authors,
    );
  }

  ChapterComment _parseChapterComment(Map<String, Object?> item) {
    final Map<String, Object?> user = _firstNonEmptyMap(item, const <String>[
      'user',
      'member',
      'author',
    ]);
    final int commentId = pickInt(item, const <String>['id']);
    final String itemAvatar = pickString(item, const <String>[
      'user_avatar',
      'avatar',
      'avatar_url',
    ]);
    final String avatarUrl = itemAvatar.isNotEmpty
        ? itemAvatar
        : pickString(user, const <String>[
            'avatar',
            'avatar_url',
            'user_avatar',
          ]);
    return ChapterComment(
      id: commentId > 0
          ? '$commentId'
          : pickString(item, const <String>['uuid', 'comment_id', 'roast_id']),
      message: pickString(item, const <String>[
        'comment',
        'roast',
        'content',
        'text',
      ]),
      avatarUrl: avatarUrl,
    );
  }

  List<Map<String, Object?>> _extractList(
    Map<String, Object?> source, {
    bool requireList = false,
  }) {
    for (final key in const [
      'list',
      'items',
      'comics',
      'results',
      'records',
      'browse',
      'browses',
    ]) {
      final nested = source[key];
      if (nested is List) {
        final items = nested
            .whereType<Map>()
            .map(asStringKeyMap)
            .toList(growable: false);
        if (requireList && items.length != nested.length) break;
        return items;
      }
    }
    if (requireList) throw SiteApiException('列表数据格式异常。');
    return const <Map<String, Object?>>[];
  }

  Map<String, Object?> _firstNonEmptyMap(
    Map<String, Object?> source,
    List<String> keys,
  ) {
    for (final String key in keys) {
      final Map<String, Object?> value = asStringKeyMap(source[key]);
      if (value.isNotEmpty) {
        return value;
      }
    }
    return const <String, Object?>{};
  }

  String _buildComicHref(
    String pathWord,
    Map<String, Object?> primary,
    Map<String, Object?> fallback,
  ) {
    if (pathWord.isNotEmpty) {
      return AppConfig.resolvePath('/comic/$pathWord').toString();
    }
    final href = pickFirstString([primary, fallback], const ['href', 'url']);
    return href.isEmpty ? '' : AppConfig.resolveNavigationUri(href).toString();
  }

  String _buildChapterHref(String pathWord, String chapterUuid) {
    if (pathWord.isEmpty || chapterUuid.isEmpty) {
      return '';
    }
    return AppConfig.resolvePath(
      '/comic/$pathWord/chapter/$chapterUuid',
    ).toString();
  }

  List<LinkAction> _searchAuthorLinks(Map<String, Object?> source) {
    final Object? authorValue = source['author'];
    if (authorValue is! List) {
      return const <LinkAction>[];
    }
    return authorValue
        .whereType<Map>()
        .map(asStringKeyMap)
        .map((author) {
          final String label = pickString(author, const <String>[
            'name',
            'author_name',
            'title',
          ]);
          final String directHref = pickString(author, const <String>[
            'href',
            'url',
          ]);
          final String pathWord = pickString(author, const <String>[
            'path_word',
            'pathWord',
            'slug',
          ]);
          final String href = directHref.isNotEmpty
              ? AppConfig.resolveNavigationUri(directHref).toString()
              : pathWord.isEmpty
              ? ''
              : AppConfig.resolvePath('/author/$pathWord').toString();
          return LinkAction(label: label, href: href);
        })
        .where((LinkAction author) {
          return author.label.isNotEmpty;
        })
        .toList(growable: false);
  }
}
