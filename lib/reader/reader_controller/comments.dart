import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:reader/models/app_preferences.dart';
import 'package:reader/models/chapter_comment.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/services/reader_comment_utils.dart';
import 'package:reader/services/site_api_client.dart';
import 'package:reader/services/site_session.dart';

class ReaderCommentsController {
  ReaderCommentsController({
    required this.apiClient,
    required this.session,
    required this.preferences,
    required this.currentPage,
    required this.chapterIdForPage,
    required this.isDisposed,
    required this.notify,
    required this.onRequestAuth,
    required this.onLogoutForExpiredSession,
    required this.onShowMessage,
  });

  final SiteApiClient apiClient;
  final SiteSession session;
  final ReaderPreferences Function() preferences;
  final ReaderPageData? Function() currentPage;
  final String Function(ReaderPageData page) chapterIdForPage;
  final bool Function() isDisposed;
  final VoidCallback notify;
  final Future<void> Function() onRequestAuth;
  final Future<void> Function() onLogoutForExpiredSession;
  final void Function(String message) onShowMessage;

  final TextEditingController textController = TextEditingController();
  final ScrollController scrollController = ScrollController();

  final List<ChapterComment> _loadedComments = [];
  List<ChapterComment> _items = const <ChapterComment>[];
  String _chapterId = '';
  int _requestGeneration = 0;
  final Set<String> _identities = {};
  String _error = '';
  int _loadedStartOffset = 0;
  bool _isLoading = false;
  bool _isLoadingMore = false;
  bool _isSubmitting = false;

  List<ChapterComment> get items => _items;
  String get chapterId => _chapterId;
  String get error => _error;
  bool get isLoading => _isLoading;
  bool get isSubmitting => _isSubmitting;

  bool shouldShowTailPage(ReaderPageData page) {
    return preferences().showChapterComments &&
        chapterIdForPage(page).isNotEmpty;
  }

  void prepare(ReaderPageData page, {required bool resetForNewChapter}) {
    final String nextChapterId = chapterIdForPage(page);
    if (!preferences().showChapterComments || nextChapterId.isEmpty) {
      _resetFeed('', loading: false);
      if (resetForNewChapter) {
        textController.clear();
      }
      _notify();
      return;
    }

    final bool shouldRefresh =
        resetForNewChapter || _chapterId != nextChapterId;
    if (!shouldRefresh || (_isLoading && _chapterId == nextChapterId)) {
      return;
    }
    if (resetForNewChapter) {
      textController.clear();
      if (scrollController.hasClients) {
        scrollController.jumpTo(0);
      }
    }
    unawaited(load(page));
  }

  Future<void> load(ReaderPageData page, {bool append = false}) async {
    final String nextChapterId = chapterIdForPage(page);
    if (nextChapterId.isEmpty || !preferences().showChapterComments) {
      return;
    }
    bool isCurrentChapter() {
      final active = currentPage();
      return active != null && chapterIdForPage(active) == nextChapterId;
    }

    if (isDisposed() || !isCurrentChapter()) return;
    final bool keepExisting =
        append && _chapterId == nextChapterId && _items.isNotEmpty;
    ReaderCommentPageWindow? window;
    if (append) {
      if (_isLoading || _isLoadingMore) return;
      window = nextCommentWindow(loadedStartOffset: _loadedStartOffset);
      if (window.isEmpty) return;
      _isLoadingMore = true;
    } else {
      _resetFeed(nextChapterId, loading: true);
    }
    final int generation = _requestGeneration;
    _notify();

    bool isCurrentRequest() =>
        !isDisposed() && generation == _requestGeneration;

    try {
      final (comments, offset) = await _loadPage(nextChapterId, window);
      if (!isCurrentRequest() || !isCurrentChapter()) return;
      _chapterId = nextChapterId;
      for (final comment in normalizeCommentPage(comments)) {
        if (_identities.add(readerCommentIdentity(comment))) {
          _loadedComments.add(comment);
        }
      }
      _items = UnmodifiableListView(_loadedComments);
      _loadedStartOffset = offset;
      _error = '';
    } catch (error) {
      if (isCurrentRequest() && isCurrentChapter() && !keepExisting) {
        _clearComments(nextChapterId);
        _error = error is SiteApiException ? error.message : '评论加载失败，请稍后重试。';
      }
    } finally {
      if (isCurrentRequest() && _chapterId == nextChapterId) {
        _isLoading = false;
        _isLoadingMore = false;
        _notify();
      }
    }
  }

  void handleScroll() {
    if (!scrollController.hasClients || _isLoading || _isLoadingMore) {
      return;
    }
    final ReaderPageData? current = currentPage();
    if (current == null || !shouldShowTailPage(current)) {
      return;
    }
    final ScrollPosition position = scrollController.position;
    if (position.maxScrollExtent <= 0) return;
    if (position.maxScrollExtent - position.pixels > 180) return;
    unawaited(load(current, append: true));
  }

  Future<void> submit(ReaderPageData page) async {
    if (_isSubmitting) return;
    final String nextChapterId = chapterIdForPage(page);
    if (nextChapterId.isEmpty) {
      onShowMessage('章节评论信息缺失，请刷新后重试。');
      return;
    }
    final String content = textController.text.trim();
    if (content.isEmpty) {
      onShowMessage('请输入评论内容。');
      return;
    }

    if (!session.isAuthenticated) {
      await onRequestAuth();
      if (!session.isAuthenticated) return;
    }

    if (isDisposed()) return;
    _isSubmitting = true;
    _notify();

    try {
      await apiClient.postChapterComment(
        chapterId: nextChapterId,
        content: content,
      );
      if (isDisposed()) return;
      textController.clear();
      onShowMessage('已发送评论');
      await load(page);
    } catch (error) {
      final String message = error is SiteApiException
          ? error.message
          : '评论发送失败，请稍后重试。';
      if (message.contains('登录已失效')) {
        await onLogoutForExpiredSession();
      }
      if (!isDisposed()) {
        onShowMessage(message);
      }
    } finally {
      _isSubmitting = false;
      _notify();
    }
  }

  void dispose() {
    textController.dispose();
    scrollController.dispose();
  }

  Future<(List<ChapterComment>, int)> _loadPage(
    String chapterId,
    ReaderCommentPageWindow? window,
  ) async {
    if (window == null) {
      final probe = await apiClient.loadChapterComments(
        chapterId: chapterId,
        limit: readerCommentPageSize,
        offset: 0,
      );
      if (probe.total <= probe.comments.length) return (probe.comments, 0);
      window = initialCommentWindow(total: probe.total);
    }
    final feed = await apiClient.loadChapterComments(
      chapterId: chapterId,
      limit: window.limit,
      offset: window.offset,
    );
    return (feed.comments, window.offset);
  }

  void _resetFeed(String chapterId, {required bool loading}) {
    _requestGeneration++;
    _clearComments(chapterId);
    _error = '';
    _isLoading = loading;
    _isLoadingMore = false;
  }

  void _clearComments(String chapterId) {
    _chapterId = chapterId;
    _identities.clear();
    _loadedComments.clear();
    _items = const <ChapterComment>[];
    _loadedStartOffset = 0;
  }

  void _notify() {
    if (!isDisposed()) {
      notify();
    }
  }
}
