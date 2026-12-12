import 'package:reader/models/page_models.dart';
import 'package:reader/services/local_library_store.dart';
import 'package:reader/services/site_session.dart';

typedef ResolveReaderHistoryCover = String Function(String catalogHref);

class ReaderHistoryRecorder {
  ReaderHistoryRecorder({
    required this.resolveCoverUrl,
    LocalLibraryStore? localLibraryStore,
    SiteSession? session,
  }) : _localLibraryStore = localLibraryStore ?? LocalLibraryStore.instance,
       _session = session ?? SiteSession.instance;

  final ResolveReaderHistoryCover resolveCoverUrl;
  final LocalLibraryStore _localLibraryStore;
  final SiteSession _session;

  Future<void> recordVisit(ReaderPageData page) async {
    try {
      final coverUrl = resolveCoverUrl(page.catalogHref);
      Future<void> record(String scope) => _localLibraryStore
          .recordHistoryFromReader(scope, page, coverUrl: coverUrl);
      await Future.wait([
        record(LocalLibraryStore.continueReadingScope),
        if (!_session.isAuthenticated) record(LocalLibraryStore.guestScope),
      ]);
    } catch (_) {
      // 历史记录失败不影响阅读。
    }
  }
}
