import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:reader/config/app_config.dart';
import 'package:reader/models/page_models.dart';

enum NavigationIntent { push, preserve, resetToRoot }

Uri _normalizeSessionUri(Uri uri) {
  final Uri rewrittenUri = AppConfig.rewriteToCurrentHost(uri);
  return rewrittenUri.replace(
    path: rewrittenUri.path.isEmpty ? '/' : rewrittenUri.path,
    queryParameters: AppConfig.sortedQuery(rewrittenUri.queryParameters),
  );
}

@immutable
class PrimaryTabRouteEntry {
  const PrimaryTabRouteEntry({
    required this.uri,
    required this.routeKey,
    this.page,
    this.isLoading = false,
    this.errorMessage,
    this.standardScrollOffset = 0,
    this.activeRequestId = 0,
    this.needsSessionRefresh = false,
  });

  factory PrimaryTabRouteEntry.root(Uri uri) {
    final Uri normalizedUri = _normalizeSessionUri(uri);
    return PrimaryTabRouteEntry(
      uri: normalizedUri,
      routeKey: AppConfig.routeKeyForUri(normalizedUri),
    );
  }

  final Uri uri;
  final String routeKey;
  final SitePage? page;
  final bool isLoading;
  final String? errorMessage;
  final double standardScrollOffset;
  final int activeRequestId;
  final bool needsSessionRefresh;

  bool get dependsOnSession => uri.path.startsWith(AppConfig.profilePath)
      ? !AppConfig.profileSubviewForUri(uri).isLocalOnly
      : uri.scheme != 'local' && AppConfig.isDetailCatalogUri(uri);

  PrimaryTabRouteEntry copyWith({
    Uri? uri,
    SitePage? page,
    bool clearPage = false,
    bool? isLoading,
    String? errorMessage,
    bool clearError = false,
    double? standardScrollOffset,
    int? activeRequestId,
    bool? needsSessionRefresh,
  }) {
    final Uri nextUri = uri == null ? this.uri : _normalizeSessionUri(uri);
    return PrimaryTabRouteEntry(
      uri: nextUri,
      routeKey: uri == null ? routeKey : AppConfig.routeKeyForUri(nextUri),
      page: clearPage ? null : (page ?? this.page),
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      standardScrollOffset: standardScrollOffset ?? this.standardScrollOffset,
      activeRequestId: activeRequestId ?? this.activeRequestId,
      needsSessionRefresh:
          !clearPage && (needsSessionRefresh ?? this.needsSessionRefresh),
    );
  }
}

class PrimaryTabSessionStore {
  PrimaryTabSessionStore({required Map<int, Uri> rootUris})
    : _rootUris = Map<int, Uri>.unmodifiable(
        rootUris.map(
          (int key, Uri value) => MapEntry(key, _normalizeSessionUri(value)),
        ),
      ),
      _stacks = <int, List<PrimaryTabRouteEntry>>{
        for (final MapEntry<int, Uri> entry in rootUris.entries)
          entry.key: <PrimaryTabRouteEntry>[
            PrimaryTabRouteEntry.root(entry.value),
          ],
      };

  final Map<int, Uri> _rootUris;
  final Map<int, List<PrimaryTabRouteEntry>> _stacks;

  PrimaryTabRouteEntry currentEntry(int tabIndex) {
    return _stackFor(tabIndex).last;
  }

  /// 当前 Tab 路由栈深度。
  int depth(int tabIndex) {
    return _stackFor(tabIndex).length;
  }

  void push(int tabIndex, Uri uri) {
    final List<PrimaryTabRouteEntry> stack = _stackFor(tabIndex);
    final PrimaryTabRouteEntry nextEntry = PrimaryTabRouteEntry.root(uri);
    if (AppConfig.rewriteToCurrentHost(stack.last.uri) == nextEntry.uri) {
      stack[stack.length - 1] = stack.last.copyWith(uri: nextEntry.uri);
      return;
    }
    stack.add(nextEntry);
  }

  PrimaryTabRouteEntry? pop(int tabIndex) {
    final List<PrimaryTabRouteEntry> stack = _stackFor(tabIndex);
    if (stack.length <= 1) {
      return null;
    }
    stack.removeLast();
    return stack.last;
  }

  PrimaryTabRouteEntry? popToRoute(int tabIndex, Uri uri) {
    final List<PrimaryTabRouteEntry> stack = _stackFor(tabIndex);
    final Uri normalizedUri = _normalizeSessionUri(uri);
    final int index = stack.lastIndexWhere(
      (entry) => AppConfig.rewriteToCurrentHost(entry.uri) == normalizedUri,
    );
    if (index == -1) {
      return null;
    }
    stack.removeRange(index + 1, stack.length);
    return stack.last;
  }

  PrimaryTabRouteEntry resetToRoot(int tabIndex) {
    final List<PrimaryTabRouteEntry> stack = _stackFor(tabIndex);
    final PrimaryTabRouteEntry rootEntry = stack.first.copyWith(
      uri: _rootUris[tabIndex]!,
      isLoading: false,
      clearError: true,
      activeRequestId: 0,
    );
    _stacks[tabIndex] = <PrimaryTabRouteEntry>[rootEntry];
    return rootEntry;
  }

  void updatePage(int tabIndex, SitePage page) {
    final List<PrimaryTabRouteEntry> stack = _stackFor(tabIndex);
    stack[stack.length - 1] = stack.last.copyWith(
      uri: Uri.parse(page.uri),
      page: page,
      needsSessionRefresh: false,
      isLoading: false,
      clearError: true,
    );
  }

  void abandonCurrentRequest(int tabIndex) {
    updateCurrent(tabIndex, (entry) {
      // 翻页期间暂留的上一页只能用于过渡，不能作为目标地址的已加载结果。
      final page = entry.page;
      return entry.copyWith(
        clearPage:
            page != null &&
            AppConfig.routeKeyForUri(Uri.parse(page.uri)) != entry.routeKey,
        isLoading: false,
        activeRequestId: 0,
      );
    });
  }

  /// 保留各标签的返回路径，重新显示时再按当前身份读取个人页和在线目录。
  void invalidateSessionPages({PrimaryTabRouteEntry? visibleOfflineEntry}) {
    for (final stack in _stacks.values) {
      for (final (index, entry) in stack.indexed) {
        if (!entry.dependsOnSession) continue;
        final page = entry.page;
        final downloaded = page is DetailPageData && page.isDownloadedCatalog;
        final keepDetail =
            identical(entry, visibleOfflineEntry) &&
            page is DetailPageData &&
            !downloaded &&
            AppConfig.routeKeyForUri(Uri.parse(page.uri)) == entry.routeKey;
        stack[index] = entry.copyWith(
          clearPage: !downloaded && !keepDetail,
          needsSessionRefresh: keepDetail,
          clearError: true,
          isLoading: false,
          activeRequestId: 0,
        );
      }
    }
  }

  void updateScroll(int tabIndex, String routeKey, double offset) {
    final stack = _stackFor(tabIndex);
    final index = stack.lastIndexWhere((entry) => entry.routeKey == routeKey);
    if (index == -1) return;
    stack[index] = stack[index].copyWith(
      standardScrollOffset: offset < 0 ? 0 : offset,
    );
  }

  void updateCurrent(
    int tabIndex,
    PrimaryTabRouteEntry Function(PrimaryTabRouteEntry entry) updater,
  ) {
    final List<PrimaryTabRouteEntry> stack = _stackFor(tabIndex);
    stack[stack.length - 1] = updater(stack.last);
  }

  List<PrimaryTabRouteEntry> stackForTab(int tabIndex) {
    return UnmodifiableListView(_stackFor(tabIndex));
  }

  List<PrimaryTabRouteEntry> _stackFor(int tabIndex) {
    return _stacks[tabIndex] ??
        (throw RangeError('No root URI configured for tab $tabIndex.'));
  }
}
