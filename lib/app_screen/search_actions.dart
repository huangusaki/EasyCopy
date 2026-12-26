import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reader/app_screen/route_utils.dart';
import 'package:reader/config/app_config.dart';
import 'package:reader/services/primary_tab_session_store.dart';
import 'package:reader/services/search_history_store.dart';
import 'package:reader/widgets/clear_search_history_dialog.dart';

typedef SearchUriLoader =
    Future<void> Function(
      Uri uri, {
      int? targetTabIndexOverride,
      required NavigationIntent historyMode,
    });

class AppSearchActions {
  AppSearchActions({
    required SearchHistoryStore historyStore,
    required Uri Function() currentUri,
    required int Function() selectedIndex,
    required VoidCallback updateUi,
    required void Function(String message) showNotice,
    required SearchUriLoader loadUri,
  }) : _historyStore = historyStore,
       _currentUri = currentUri,
       _selectedIndex = selectedIndex,
       _updateUi = updateUi,
       _showNotice = showNotice,
       _loadUri = loadUri {
    _historyStore.addListener(_updateUi);
  }

  final SearchHistoryStore _historyStore;
  final Uri Function() _currentUri;
  final int Function() _selectedIndex;
  final VoidCallback _updateUi;
  final void Function(String message) _showNotice;
  final SearchUriLoader _loadUri;

  final TextEditingController textController = TextEditingController();
  List<String> get entries => _historyStore.items;

  void dispose() {
    _historyStore.removeListener(_updateUi);
    textController.dispose();
  }

  void syncFromCurrentUri() {
    prime(_currentUri().queryParameters['q'] ?? '');
  }

  void prime(String query) {
    if (textController.text == query) {
      return;
    }
    textController.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
  }

  void _submit(String value, {int? targetTabIndexOverride}) {
    final String query = value.trim();
    if (query.isEmpty) {
      return;
    }
    prime(query);
    unawaited(_historyStore.record(query));
    unawaited(
      _loadUri(
        AppConfig.buildSearchUri(query),
        targetTabIndexOverride: targetTabIndexOverride,
        historyMode: NavigationIntent.push,
      ),
    );
  }

  Future<void> removeHistoryEntry(String query) async {
    final String normalized = query.trim();
    if (normalized.isEmpty || !entries.contains(normalized)) {
      return;
    }
    await _historyStore.remove(normalized);
    _showNotice('已删除搜索历史：$normalized');
  }

  Future<void> confirmClearHistory(BuildContext context) async {
    if (entries.isEmpty) {
      return;
    }
    final bool? confirmed = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.32),
      builder: (BuildContext context) =>
          ClearSearchHistoryDialog(entryCount: entries.length),
    );
    if (confirmed != true) {
      return;
    }
    await _historyStore.clear();
    _showNotice('已清空搜索历史');
  }

  void submitFromCurrentStack(String value) {
    _submit(value, targetTabIndexOverride: _selectedIndex());
  }

  bool get keepDiscoverSearchInStack {
    return _selectedIndex() != 1 && isPrimaryDiscoverUri(_currentUri());
  }

  void submitVisible(String value) {
    if (keepDiscoverSearchInStack) {
      submitFromCurrentStack(value);
      return;
    }
    _submit(value);
  }

  void clearVisibleDiscoverSearch() {
    textController.clear();
    if (_currentUri().path == '/search') {
      unawaited(
        _loadUri(
          AppConfig.resolvePath('/comics'),
          targetTabIndexOverride: keepDiscoverSearchInStack
              ? _selectedIndex()
              : null,
          historyMode: NavigationIntent.preserve,
        ),
      );
    }
  }
}
