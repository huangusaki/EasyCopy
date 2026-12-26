import 'package:reader/config/app_config.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/services/local_library_store.dart';
import 'package:reader/services/site_api_client.dart';
import 'package:reader/services/site_session.dart';

class LocalProfilePageLoader {
  LocalProfilePageLoader({
    LocalLibraryStore? libraryStore,
    SiteApiClient? apiClient,
    SiteSession? session,
  }) : _libraryStore = libraryStore ?? LocalLibraryStore.instance,
       _apiClient = apiClient ?? SiteApiClient.instance,
       _session = session ?? SiteSession.instance;

  final LocalLibraryStore _libraryStore;
  final SiteApiClient _apiClient;
  final SiteSession _session;
  Future<ProfileHistoryItem?>? _pendingContinueReading;

  Future<ProfilePageData> loadProfile(
    Uri uri, {
    required String authScope,
  }) async {
    final ProfileSubview view = AppConfig.profileSubviewForUri(uri);
    final local = loadLocalProfile(uri, authScope: authScope);
    if (authScope == LocalLibraryStore.guestScope || view.isLocalOnly) {
      return local;
    }

    final [localPage, serverPage] = await Future.wait([
      local,
      _apiClient.loadProfile(uri: uri),
    ]);
    return serverPage.copyWith(
      continueReading: localPage.continueReading,
      clearContinueReading: localPage.continueReading == null,
    );
  }

  Future<ProfilePageData> loadLocalProfile(
    Uri uri, {
    required String authScope,
  }) async {
    await _session.ensureInitialized();

    final ProfileSubview view = AppConfig.profileSubviewForUri(uri);
    final int activePage = AppConfig.profilePageForUri(uri);
    final ProfileCollectionSort collectionSort =
        AppConfig.profileCollectionSortForUri(uri);

    final bool isLoggedIn = authScope != LocalLibraryStore.guestScope;
    final String guestScope = LocalLibraryStore.guestScope;

    if (view == ProfileSubview.blocked) {
      final blockedPage = await _libraryStore.readBlockedPage(page: activePage);
      return ProfilePageData(
        title: '已屏蔽',
        uri: AppConfig.buildProfileUri(
          view: view,
          page: blockedPage.page,
        ).toString(),
        isLoggedIn: isLoggedIn,
        blockedItems: blockedPage.items,
        blockedPager: _buildPager(
          view: view,
          currentPage: blockedPage.page,
          totalItems: blockedPage.total,
        ),
      );
    }

    ProfileHistoryItem? continueReading;
    if (view == ProfileSubview.root) {
      // 首次打开时占位页与远端请求共享正在进行的本地查询。
      _pendingContinueReading ??= _libraryStore
          .latestContinueReading()
          .whenComplete(() {
            _pendingContinueReading = null;
          });
      continueReading = await _pendingContinueReading;
    }

    final (
      List<ProfileLibraryItem> collectionsPreview,
      int collectionsTotal,
    ) = !isLoggedIn && view.showsCollections
        ? await _libraryStore.readCollectionsPage(
            guestScope,
            page: view == ProfileSubview.collections ? activePage : 1,
            pageSize: _pageSize,
            sort: collectionSort,
          )
        : (const <ProfileLibraryItem>[], 0);
    final (List<ProfileHistoryItem> historyPreview, int historyTotal) =
        !isLoggedIn &&
            (view == ProfileSubview.root || view == ProfileSubview.history)
        ? await _libraryStore.readHistoryPage(
            guestScope,
            page: view == ProfileSubview.history ? activePage : 1,
            pageSize: _pageSize,
          )
        : (const <ProfileHistoryItem>[], 0);

    switch (view) {
      case ProfileSubview.collections:
        return ProfilePageData(
          title: '我的收藏',
          uri: uri.toString(),
          isLoggedIn: isLoggedIn,
          user: null,
          collections: collectionsPreview,
          collectionsPager: _buildPager(
            view: ProfileSubview.collections,
            currentPage: activePage,
            totalItems: collectionsTotal,
            collectionSort: collectionSort,
          ),
          collectionsTotal: collectionsTotal,
        );
      case ProfileSubview.history:
        return ProfilePageData(
          title: '浏览历史',
          uri: uri.toString(),
          isLoggedIn: isLoggedIn,
          user: null,
          history: historyPreview,
          historyPager: _buildPager(
            view: ProfileSubview.history,
            currentPage: activePage,
            totalItems: historyTotal,
          ),
          historyTotal: historyTotal,
        );
      case ProfileSubview.cached:
      case ProfileSubview.blocked:
      case ProfileSubview.root:
        return ProfilePageData(
          title: '我的',
          uri: uri.toString(),
          isLoggedIn: isLoggedIn,
          user: null,
          continueReading: continueReading,
          collections: collectionsPreview,
          history: historyPreview,
          collectionsTotal: collectionsTotal,
          historyTotal: historyTotal,
        );
    }
  }

  static const _pageSize = 20;

  PagerData _buildPager({
    required ProfileSubview view,
    required int currentPage,
    required int totalItems,
    ProfileCollectionSort collectionSort =
        AppConfig.defaultProfileCollectionSort,
  }) {
    return AppConfig.buildProfilePager(
      view: view,
      currentPage: currentPage,
      totalPages: (totalItems / _pageSize).ceil(),
      totalItems: totalItems,
      collectionSort: collectionSort,
    );
  }
}
