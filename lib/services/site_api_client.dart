import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:reader/config/app_config.dart';
import 'package:reader/models/chapter_comment.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/services/host_manager.dart';
import 'package:reader/services/login_credentials_store.dart';
import 'package:reader/services/network_client.dart';
import 'package:reader/services/network_transport.dart';
import 'package:reader/services/search_endpoint_resolver.dart';
import 'package:reader/services/site_json_utils.dart';
import 'package:reader/services/site_session.dart';
import 'package:rhttp/rhttp.dart'
    show RhttpConnectionException, RhttpWrappedClientException;

part 'site_api_client/parsing.dart';
part 'site_api_client/session_recovery.dart';

typedef SearchHttpResponse = ({String body, int statusCode});

typedef SearchResponseLoader =
    Future<SearchHttpResponse> Function(
      Uri uri, {
      required Map<String, String> headers,
    });

class SiteApiException implements Exception {
  SiteApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

class _SearchEndpointInvalid implements Exception {
  const _SearchEndpointInvalid();
}

class SiteLoginResult {
  const SiteLoginResult({required this.token, required this.cookies});

  final String token;
  final Map<String, String> cookies;
}

class _PagedProfileSection {
  const _PagedProfileSection({
    this.items = const <Map<String, Object?>>[],
    this.pager = const PagerData(),
    this.total = 0,
  });

  final List<Map<String, Object?>> items;
  final PagerData pager;
  final int total;
}

class SiteApiClient {
  SiteApiClient({
    http.Client? client,
    SiteSession? session,
    HostManager? hostManager,
    LoginCredentialsStore? credentialsStore,
    SearchResponseLoader? searchResponseLoader,
    SearchEndpointResolver? searchEndpointResolver,
  }) : _client = client ?? AppHttpClientFactory.create(),
       _session = session ?? SiteSession.instance,
       _hostManager = hostManager ?? HostManager.instance,
       _credentialsStore = credentialsStore ?? LoginCredentialsStore.instance,
       _searchEndpointResolver =
           searchEndpointResolver ?? SearchEndpointResolver.instance,
       _searchResponseLoader = searchResponseLoader;

  static final SiteApiClient instance = SiteApiClient();
  static const String _chapterCommentApiHost = 'api.mangacopy.com';
  static const String _userInfoPath = '/api/v2/web/user/info';

  final http.Client _client;
  final SiteSession _session;
  final HostManager _hostManager;
  Uri get _baseUri => _hostManager.baseUri;
  ({int generation, ProfileUserData user})? _lastProfileUser;
  bool _reuseUserAfterLogin = false;
  final LoginCredentialsStore _credentialsStore;
  ({int generation, String token, Future<bool> result})? _sessionRecovery;
  final SearchResponseLoader? _searchResponseLoader;
  final SearchEndpointResolver _searchEndpointResolver;
  ({String siteHost, String commentHost})? _lastWorkingCommentHost;
  static const int _searchPageSize = 12;
  static const int _profilePageSize = 20;

  Future<SiteLoginResult> login({
    required String username,
    required String password,
  }) async {
    final String normalizedUsername = username.trim();
    final String normalizedPassword = password.trim();
    if (normalizedUsername.isEmpty || normalizedPassword.isEmpty) {
      throw SiteApiException('请输入账号和密码。');
    }

    Future<http.Response> send(String path) => _postLogin(
      path,
      username: normalizedUsername,
      password: normalizedPassword,
    );
    try {
      var response = await send('/api/kb/web/login');
      // 仅在 HTTP 明确表示原路径不可用时尝试备用接口。
      if (const {404, 405, 410}.contains(response.statusCode)) {
        response = await send('/api/v1/login');
      }
      return _parseLogin(response);
    } on SiteApiException {
      rethrow;
    } catch (_) {
      throw SiteApiException('登录失败，请稍后重试。');
    }
  }

  Future<ProfilePageData> loadProfile({Uri? uri}) async {
    await _session.ensureInitialized();
    final int generation = _session.generation;
    final Uri targetUri = AppConfig.rewriteToCurrentHost(
      uri ?? AppConfig.profileUri,
    );
    final ProfileSubview activeSubview = AppConfig.profileSubviewForUri(
      targetUri,
    );
    final ProfileCollectionSort collectionSort = _serverCollectionSort(
      AppConfig.profileCollectionSortForUri(targetUri),
    );
    final int activePage = AppConfig.profilePageForUri(targetUri);
    if (!_session.isAuthenticated) {
      return ProfilePageData.loggedOut(uri: targetUri.toString());
    }

    final cachedUser = _lastProfileUser;
    final reuseUser =
        cachedUser != null &&
        cachedUser.generation == generation &&
        (_reuseUserAfterLogin || activeSubview != ProfileSubview.root);
    _reuseUserAfterLogin = false;
    final Future<ProfileUserData> userFuture = reuseUser
        ? Future.value(cachedUser.user)
        : loadUserInfo();
    final Future<_PagedProfileSection> collectionsFuture =
        activeSubview == ProfileSubview.history
        ? Future<_PagedProfileSection>.value(const _PagedProfileSection())
        : _loadProfileSection(
            const <String>['/api/v3/member/collect/comics'],
            view: ProfileSubview.collections,
            preview: activeSubview == ProfileSubview.root,
            page: activeSubview == ProfileSubview.collections ? activePage : 1,
            collectionSort: collectionSort,
          );
    final Future<_PagedProfileSection> historyFuture =
        activeSubview == ProfileSubview.collections
        ? Future<_PagedProfileSection>.value(const _PagedProfileSection())
        : _loadProfileSection(
            const <String>['/api/kb/web/browses', '/api/v2/web/browses'],
            view: ProfileSubview.history,
            preview: activeSubview == ProfileSubview.root,
            page: activeSubview == ProfileSubview.history ? activePage : 1,
          );

    final List<Object> results = await Future.wait<Object>(<Future<Object>>[
      userFuture,
      collectionsFuture,
      historyFuture,
    ]);
    _checkSessionGeneration(generation);
    final ProfileUserData user = results[0] as ProfileUserData;
    final _PagedProfileSection collectionsPayload =
        results[1] as _PagedProfileSection;
    final _PagedProfileSection historyPayload =
        results[2] as _PagedProfileSection;

    final List<ProfileLibraryItem> collections = _parseCollections(
      collectionsPayload.items,
      sort: collectionSort,
    );
    final List<ProfileHistoryItem> history = _parseHistory(
      historyPayload.items,
    );

    return ProfilePageData(
      title: '我的',
      uri: targetUri.toString(),
      isLoggedIn: true,
      user: user,
      collections: collections,
      history: history,
      collectionsPager: collectionsPayload.pager,
      historyPager: historyPayload.pager,
      collectionsTotal: collectionsPayload.total,
      historyTotal: historyPayload.total,
    );
  }

  Future<void> acceptWebLogin(Uri loginUri, Map<String, String> cookies) async {
    final token = cookies['token'];
    if (loginUri.scheme != 'https' ||
        loginUri.origin != _baseUri.origin ||
        token == null ||
        token.isEmpty) {
      throw SiteApiException('登录页面已变化，请重新登录。');
    }
    final generation = _session.generation;
    // 只验证本次网页登录的凭据，不能沿用现有账号或触发自动续期。
    final response = await NetworkClient.get(
      _client,
      loginUri.resolve(_userInfoPath),
      headers: {
        ..._buildRequestHeaders(
          authorization: 'Token $token',
          contentType: 'application/x-www-form-urlencoded',
        ),
        'Cookie': 'token=$token',
      },
      followRedirects: false,
      label: 'api.web_login',
    );
    final payload = _tryDecodeJsonMap(response);
    if (response.statusCode != 200 || payload == null) {
      throw SiteApiException('无法确认登录状态，请重试。');
    }
    _checkApiStatus(payload, response.statusCode, '网页登录失败');
    final user = _parseUser(payload);
    if (user.userId.isEmpty) throw SiteApiException('无法确认登录账号，请重试。');
    _checkSessionGeneration(generation);
    await _session.saveToken(token, cookies: cookies, userId: user.userId);
    if (_session.token != token) throw _SessionChangedException();
    _lastProfileUser = (generation: _session.generation, user: user);
    _reuseUserAfterLogin = true;
  }

  Future<ProfileUserData> loadUserInfo({bool forLogin = false}) async {
    await _session.ensureInitialized();
    final int generation = _session.generation;
    if (!_session.isAuthenticated) {
      throw SiteApiException('请先登录后再操作。');
    }
    final Map<String, Object?> payload = await _getJson(_userInfoPath);
    final ProfileUserData user = _parseUser(payload);
    _checkSessionGeneration(generation);
    await _session.bindUserId(user.userId, expectedGeneration: generation);
    _checkSessionGeneration(generation);
    _lastProfileUser = (generation: generation, user: user);
    _reuseUserAfterLogin = forLogin;
    return user;
  }

  Future<void> setComicCollection({
    required String comicId,
    required bool isCollected,
  }) async {
    await _session.ensureInitialized();
    if (!_session.isAuthenticated) {
      throw SiteApiException('请先登录后再操作收藏。');
    }

    final String normalizedComicId = comicId.trim();
    if (normalizedComicId.isEmpty) {
      throw SiteApiException('漫画收藏信息缺失，请刷新详情页后重试。');
    }

    final response = await _withSessionRecovery(
      () => NetworkClient.post(
        _client,
        AppConfig.resolvePath('/api/v2/web/collect'),
        headers: _memberHeaders(),
        body: <String, String>{
          'comic_id': normalizedComicId,
          'is_collect': isCollected ? '1' : '0',
        },
        label: 'api.collect',
      ),
    );

    final payload = response.payload;
    if (payload == null) {
      throw SiteApiException('收藏接口返回格式异常。');
    }
    _checkApiStatus(payload, response.statusCode, '收藏失败');
  }

  Future<ChapterCommentFeed> loadChapterComments({
    required String chapterId,
    int limit = 40,
    int offset = 0,
  }) async {
    final String normalizedChapterId = _requireChapterId(chapterId);

    await _session.ensureInitialized();
    final int normalizedLimit = limit.clamp(1, 120);
    final int normalizedOffset = offset < 0 ? 0 : offset;
    final payload = await _requestChapterComment(
      submit: false,
      fields: <String, String>{
        'chapter_id': normalizedChapterId,
        'limit': '$normalizedLimit',
        'offset': '$normalizedOffset',
        '_update': 'true',
      },
    );

    final Map<String, Object?> results = asStringKeyMap(payload['results']);
    final List<ChapterComment> comments = _extractList(results)
        .map(_parseChapterComment)
        .where((ChapterComment comment) => comment.message.isNotEmpty)
        .toList(growable: false);
    return ChapterCommentFeed(
      total: pickInt(results, const <String>[
        'total',
        'count',
        'total_count',
      ], fallback: comments.length),
      comments: comments,
    );
  }

  Future<void> postChapterComment({
    required String chapterId,
    required String content,
  }) async {
    await _session.ensureInitialized();
    if (!_session.isAuthenticated) {
      throw SiteApiException('请先登录后再评论。');
    }

    final String normalizedChapterId = _requireChapterId(chapterId);
    final String normalizedContent = content.trim();
    if (normalizedContent.isEmpty) {
      throw SiteApiException('请输入评论内容。');
    }

    await _requestChapterComment(
      submit: true,
      fields: <String, String>{
        'chapter_id': normalizedChapterId,
        'roast': normalizedContent,
        '_update': 'true',
      },
    );
  }

  Future<DiscoverPageData> loadSearchResults({
    required String query,
    int page = 1,
    String qType = '',
  }) async {
    final String normalizedQuery = query.trim();
    final int normalizedPage = page < 1 ? 1 : page;
    final String normalizedQueryType = qType.trim();
    if (normalizedQuery.isEmpty) {
      return DiscoverPageData(
        title: '搜索',
        uri: AppConfig.buildSearchUri('', page: normalizedPage).toString(),
        filters: const <FilterGroupData>[],
        items: const <ComicCardData>[],
        pager: const PagerData(),
      );
    }

    final Map<String, Object?> results = await _getSearchJson(
      query: normalizedQuery,
      page: normalizedPage,
      qType: normalizedQueryType,
    );
    final List<Map<String, Object?>> list = _extractList(results);
    final int total =
        (results['total'] as num?)?.toInt() ??
        (results['count'] as num?)?.toInt() ??
        (results['total_count'] as num?)?.toInt() ??
        list.length;
    final int totalPages = (total / _searchPageSize).ceil().clamp(1, 999999);
    String pageUri(int page) => AppConfig.buildSearchUri(
      normalizedQuery,
      page: page,
      qType: normalizedQueryType,
    ).toString();

    return DiscoverPageData(
      title: '搜索',
      uri: pageUri(normalizedPage),
      filters: const <FilterGroupData>[],
      items: list
          .map(_parseSearchComic)
          .where((ComicCardData item) => item.title.isNotEmpty)
          .toList(growable: false),
      pager: PagerData(
        currentLabel: '$normalizedPage',
        totalLabel: '共$totalPages页 · $total条',
        prevHref: normalizedPage > 1 ? pageUri(normalizedPage - 1) : '',
        nextHref: normalizedPage < totalPages
            ? pageUri(normalizedPage + 1)
            : '',
      ),
    );
  }

  Future<Map<String, Object?>> _getJson(
    String path, {
    Map<String, String>? queryParameters,
  }) async {
    await _session.ensureInitialized();
    final Uri baseUri = AppConfig.resolvePath(path);
    final Uri uri = queryParameters == null
        ? baseUri
        : baseUri.replace(queryParameters: queryParameters);
    final response = await _withSessionRecovery(
      () => NetworkClient.get(
        _client,
        uri,
        headers: _memberHeaders(),
        label: 'api.json',
      ),
    );
    final payload = response.payload;
    if (payload == null) {
      throw SiteApiException('接口返回格式异常。');
    }
    _checkApiStatus(payload, response.statusCode, '接口请求失败');
    return payload;
  }

  void _checkApiStatus(
    Map<String, Object?> payload,
    int statusCode,
    String failureMessage,
  ) {
    final int code = statusCode >= 400
        ? statusCode
        : (payload['code'] as num?)?.toInt() ?? statusCode;
    if (code != 200) {
      throw SiteApiException(
        (payload['message'] as String?) ?? '$failureMessage：$code',
      );
    }
  }

  String _requireChapterId(String chapterId) {
    final normalized = chapterId.trim();
    if (normalized.isEmpty) {
      throw SiteApiException('章节评论信息缺失，请刷新后重试。');
    }
    return normalized;
  }

  Future<Map<String, Object?>> _requestChapterComment({
    required bool submit,
    required Map<String, String> fields,
  }) async {
    await _session.ensureInitialized();
    final String activeSiteHost = _baseUri.host.trim().toLowerCase();
    final failureMessage = submit ? '评论发送失败' : '评论加载失败';
    Object? lastError;
    for (final String host in _chapterCommentApiHosts(
      siteHost: activeSiteHost,
    )) {
      final uri = submit
          ? Uri.https(host, '/api/v3/member/roast')
          : Uri.https(host, '/api/v3/roasts', fields);
      final _ApiResponse response;
      try {
        response = await _withSessionRecovery(() {
          if (submit) {
            return NetworkClient.post(
              _client,
              uri,
              headers: _buildRequestHeaders(
                authorization: _session.isAuthenticated
                    ? 'Token ${_session.token}'
                    : null,
                contentType: 'application/x-www-form-urlencoded',
                includeSiteContext: true,
              ),
              body: fields,
              label: 'api.comment.submit',
            );
          }
          return NetworkClient.get(
            _client,
            uri,
            headers: _buildRequestHeaders(includeSiteContext: true),
            maxRetries: 0,
            label: 'api.comments',
          );
        });
      } on _SessionExpiredException {
        rethrow;
      } on _SessionChangedException {
        rethrow;
      } catch (error) {
        if (submit) {
          if (error is SiteApiException) rethrow;
          // 非幂等评论提交：仅在能确定请求尚未发出（TLS 握手或 rhttp 建连阶段失败）时
          // 才允许切换备用域名；通用 SocketException 可能发生在 HTTP 200 响应正文中断阶段，
          // 一律交由用户决定是否重试，避免重复评论。
          if (!_isUnambiguousPreSendError(error)) {
            throw SiteApiException('$failureMessage，请稍后重试。');
          }
        }
        lastError = error;
        continue;
      }
      final payload = response.payload;
      if (payload == null) {
        final SiteApiException formatError = SiteApiException(
          submit ? '评论接口返回格式异常。' : '章节评论返回格式异常。',
        );
        if (submit) {
          throw formatError;
        }
        lastError = formatError;
        continue;
      }
      _checkApiStatus(payload, response.statusCode, failureMessage);
      if (activeSiteHost.isNotEmpty &&
          _baseUri.host.trim().toLowerCase() == activeSiteHost) {
        _lastWorkingCommentHost = (siteHost: activeSiteHost, commentHost: host);
      }
      return payload;
    }

    if (lastError is SiteApiException) {
      throw lastError;
    }
    throw SiteApiException('$failureMessage，请稍后重试。');
  }

  /// 仅当异常可确定发生在发送请求体之前（TLS 握手失败或 reqwest connect 失败）时返回 true。
  bool _isUnambiguousPreSendError(Object error) {
    if (error is HandshakeException) {
      return true;
    }
    if (error is RhttpWrappedClientException) {
      return error.rhttpException is RhttpConnectionException;
    }
    return false;
  }

  Future<Map<String, Object?>> _getSearchJson({
    required String query,
    required int page,
    required String qType,
  }) async {
    await _session.ensureInitialized();
    final Uri baseUri = _baseUri;
    final generation = _session.generation;
    Future<Map<String, Object?>> resolve(SearchResponseLoader load) {
      return _resolveSearch(
        baseUri,
        query: query,
        page: page,
        qType: qType,
        load: (uri, {required headers}) async {
          _checkSessionGeneration(generation);
          final response = await load(uri, headers: headers);
          _checkSessionGeneration(generation);
          return response;
        },
      );
    }

    final injected = _searchResponseLoader;
    if (injected != null) return resolve(injected);
    return resolve(_loadSearchResponse);
  }

  Future<Map<String, Object?>> _resolveSearch(
    Uri baseUri, {
    required String query,
    required int page,
    required String qType,
    required SearchResponseLoader load,
  }) async {
    try {
      final String? cachedPath = await _searchEndpointResolver.pathFor(
        baseUri.host,
      );
      Future<Map<String, Object?>> search(String path) => _requestSearchJson(
        load: load,
        baseUri: baseUri,
        path: path,
        query: query,
        page: page,
        qType: qType,
      );

      Map<String, Object?>? original;
      if (cachedPath != null) {
        try {
          original = await search(cachedPath);
          if ((original['list'] as List).isNotEmpty) {
            await _searchEndpointResolver.confirm(baseUri.host, cachedPath);
            return original;
          }
        } on _SearchEndpointInvalid {
          // Retired routes may return 404, invalid JSON, or successful empties.
        }
      }

      final String resolvedPath = await _searchEndpointResolver.refresh(
        host: baseUri.host,
        previousPath: cachedPath,
        loadPage: () async {
          final SearchHttpResponse response = await load(
            baseUri.replace(
              path: '/search',
              queryParameters: <String, String>{'q': query, 'q_type': qType},
            ),
            headers: <String, String>{
              ..._buildRequestHeaders(accept: 'text/html'),
              'Cache-Control': 'no-cache',
            },
          );
          if (response.statusCode != 200) {
            throw const SearchEndpointUnavailable();
          }
          return response.body;
        },
      );
      // Do not repeat a failed request when the site still publishes that route.
      final results = resolvedPath == cachedPath
          ? original
          : await search(resolvedPath);
      if (results == null) throw const SearchEndpointUnavailable();
      await _searchEndpointResolver.confirm(baseUri.host, resolvedPath);
      return results;
    } on SearchEndpointUnavailable {
      throw SiteApiException('搜索暂时不可用，请稍后重试。');
    } on SiteApiException {
      rethrow;
    } catch (_) {
      throw SiteApiException('搜索失败，请稍后重试。');
    }
  }

  Future<Map<String, Object?>> _requestSearchJson({
    required SearchResponseLoader load,
    required Uri baseUri,
    required String path,
    required String query,
    required int page,
    required String qType,
  }) async {
    final Uri uri = baseUri.replace(
      path: path,
      queryParameters: <String, String>{
        'offset': '${(page - 1) * _searchPageSize}',
        'platform': '2',
        'limit': '$_searchPageSize',
        'q': query,
        'q_type': qType,
      },
    );
    final SearchHttpResponse response = await load(
      uri,
      headers: _buildRequestHeaders(),
    );
    void checkStatus(int code) {
      if (code == 401 || code == 403 || code == 429 || code >= 500) {
        throw SiteApiException('搜索请求失败（$code），请稍后重试。');
      }
      if (code != 200) throw const _SearchEndpointInvalid();
    }

    checkStatus(response.statusCode);
    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw const _SearchEndpointInvalid();
    }
    if (decoded is! Map) throw const _SearchEndpointInvalid();
    final Map<String, Object?> payload = asStringKeyMap(decoded);
    final Object? code = payload['code'];
    if (code != null) {
      if (code is! num) throw const _SearchEndpointInvalid();
      checkStatus(code.toInt());
    }
    final Map<String, Object?> results = asStringKeyMap(payload['results']);
    if (results['list'] is! List) {
      throw const _SearchEndpointInvalid();
    }
    return results;
  }

  Future<SearchHttpResponse> _loadSearchResponse(
    Uri uri, {
    required Map<String, String> headers,
  }) async {
    final http.Response response = await NetworkClient.get(
      _client,
      uri,
      headers: headers,
      label: 'api.search',
    );
    return (
      body: utf8.decode(response.bodyBytes),
      statusCode: response.statusCode,
    );
  }

  Future<http.Response> _postLogin(
    String path, {
    required String username,
    required String password,
  }) {
    final int salt = 100000 + Random().nextInt(900000);
    final Uri uri = AppConfig.resolvePath(path);
    return NetworkClient.post(
      _client,
      uri,
      headers: <String, String>{
        'Accept': 'application/json, text/plain, */*',
        'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
        'User-Agent': AppConfig.desktopUserAgent,
        'platform': '2',
      },
      body: <String, String>{
        'username': username,
        'password': base64Encode(utf8.encode('$password-$salt')),
        'salt': '$salt',
        'platform': '2',
        'version': '2025.12.10',
        'source': 'freeSite',
      },
      label: 'api.login',
    );
  }

  SiteLoginResult _parseLogin(http.Response response) {
    final payload = _tryDecodeJsonMap(response);
    if (payload == null) {
      throw SiteApiException('登录返回格式异常。');
    }
    _checkApiStatus(payload, response.statusCode, '登录失败');

    final Map<String, Object?> results = asStringKeyMap(payload['results']);
    final String token = pickString(results, <String>['token']);
    if (token.isEmpty) {
      throw SiteApiException('登录成功，但未拿到有效凭证。');
    }

    return SiteLoginResult(
      token: token,
      cookies: <String, String>{
        'token': token,
        'name': pickString(results, const ['username']),
        'user_id': pickString(results, const ['user_id']),
        'avatar': pickString(results, const ['avatar']),
        'create': pickString(results, const ['datetime_created']),
      }..removeWhere((_, value) => value.isEmpty),
    );
  }

  Future<_PagedProfileSection> _loadProfileSection(
    List<String> paths, {
    required ProfileSubview view,
    required bool preview,
    required int page,
    ProfileCollectionSort collectionSort =
        AppConfig.defaultProfileCollectionSort,
  }) async {
    final queryParameters = <String, String>{
      'offset': '${(page - 1) * _profilePageSize}',
      'limit': '$_profilePageSize',
      if (view == ProfileSubview.collections) ...{
        'free_type': '1',
        'ordering': _collectionOrdering(collectionSort),
      },
    };
    for (final String path in paths) {
      try {
        final payload = await _getJson(path, queryParameters: queryParameters);
        return _parsePagedSection(
          asStringKeyMap(payload['results']),
          view: view,
          page: page,
          collectionSort: collectionSort,
        );
      } on _SessionExpiredException {
        rethrow;
      } on _SessionChangedException {
        rethrow;
      } catch (_) {
        // Only the profile overview can omit a failed section.
        if (!preview && path == paths.last) rethrow;
      }
    }
    return _PagedProfileSection(
      pager: AppConfig.buildProfilePager(
        view: view,
        currentPage: page,
        totalPages: 1,
        totalItems: 0,
        collectionSort: collectionSort,
      ),
    );
  }

  _PagedProfileSection _parsePagedSection(
    Map<String, Object?> results, {
    required ProfileSubview view,
    required int page,
    required ProfileCollectionSort collectionSort,
  }) {
    final items = _extractList(results, requireList: true);
    final int total = pickInt(results, const <String>[
      'total',
      'count',
      'total_count',
    ], fallback: items.length);
    final int limit = pickInt(results, const <String>[
      'limit',
      'page_size',
      'pageSize',
    ], fallback: _profilePageSize);
    final int effectiveLimit = limit <= 0 ? _profilePageSize : limit;
    final int totalPages = total <= 0
        ? 1
        : ((total + effectiveLimit - 1) / effectiveLimit).floor();
    return _PagedProfileSection(
      items: items,
      total: total,
      pager: AppConfig.buildProfilePager(
        view: view,
        currentPage: min(page, totalPages),
        totalPages: totalPages,
        totalItems: total,
        collectionSort: collectionSort,
      ),
    );
  }

  Map<String, String> _memberHeaders() => _buildRequestHeaders(
    authorization: 'Token ${_session.token}',
    contentType: 'application/x-www-form-urlencoded',
  );

  Map<String, String> _buildRequestHeaders({
    String? authorization,
    String accept = 'application/json',
    String? contentType,
    bool includeSiteContext = false,
  }) {
    return <String, String>{
      if (authorization != null) 'Authorization': authorization,
      'Accept': accept,
      if (contentType != null) 'Content-Type': contentType,
      'User-Agent': AppConfig.desktopUserAgent,
      'platform': '2',
      if (includeSiteContext) 'Origin': _baseUri.origin,
      if (includeSiteContext) 'Referer': _baseUri.toString(),
      if (_session.cookieHeader.isNotEmpty) 'Cookie': _session.cookieHeader,
    };
  }

  List<String> _chapterCommentApiHosts({String? siteHost}) {
    final String currentHost = (siteHost ?? _baseUri.host).trim().toLowerCase();
    final String bareHost = currentHost.startsWith('www.')
        ? currentHost.substring(4)
        : currentHost;
    final List<String> candidates = <String>{
      if (bareHost.isNotEmpty) 'api.$bareHost',
      _chapterCommentApiHost,
      'api.copy-manga.com',
      'api.2026copy.com',
    }.toList(growable: false);

    final cached = _lastWorkingCommentHost;
    if (cached != null) {
      if (cached.siteHost == currentHost &&
          candidates.contains(cached.commentHost)) {
        return <String>[
          cached.commentHost,
          for (final String host in candidates)
            if (host != cached.commentHost) host,
        ];
      }
      // 站点域名已切换或删除，立即失效旧的评论域名偏好，绝不向已删除域名发送认证头。
      _lastWorkingCommentHost = null;
    }
    return candidates;
  }

  Map<String, Object?>? _tryDecodeJsonMap(http.Response response) {
    try {
      final Object? decoded = jsonDecode(utf8.decode(response.bodyBytes));
      return decoded is Map ? asStringKeyMap(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  String _collectionOrdering(ProfileCollectionSort sort) {
    return switch (sort) {
      ProfileCollectionSort.readingTime => '-datetime_browse',
      ProfileCollectionSort.latestUpdate ||
      ProfileCollectionSort.alphabetical => '-datetime_updated',
    };
  }

  ProfileCollectionSort _serverCollectionSort(ProfileCollectionSort sort) {
    return sort == ProfileCollectionSort.alphabetical
        ? AppConfig.defaultProfileCollectionSort
        : sort;
  }

  int _compareByUpdatedDesc(ProfileLibraryItem left, ProfileLibraryItem right) {
    final DateTime? leftUpdatedAt = _tryParseSortDateTime(left.updatedAt);
    final DateTime? rightUpdatedAt = _tryParseSortDateTime(right.updatedAt);
    if (leftUpdatedAt != null && rightUpdatedAt != null) {
      final int dateCompare = rightUpdatedAt.compareTo(leftUpdatedAt);
      if (dateCompare != 0) {
        return dateCompare;
      }
    } else if (leftUpdatedAt != null) {
      return -1;
    } else if (rightUpdatedAt != null) {
      return 1;
    }
    final int textCompare = right.updatedAt.compareTo(left.updatedAt);
    if (textCompare != 0) {
      return textCompare;
    }
    return left.title.compareTo(right.title);
  }

  DateTime? _tryParseSortDateTime(String value) {
    final String normalized = value.trim();
    if (normalized.isEmpty) {
      return null;
    }
    final dashed = normalized.replaceAll('/', '-');
    final candidates = <String>{
      normalized,
      dashed,
      normalized.replaceFirst(' ', 'T'),
      dashed.replaceFirst(' ', 'T'),
    };
    for (final String candidate in candidates) {
      final DateTime? parsed = DateTime.tryParse(candidate);
      if (parsed != null) {
        return parsed;
      }
    }
    return null;
  }
}
