import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:reader/models/page_models.dart';
import 'package:reader/services/collection_update_checker.dart';
import 'package:reader/services/local_library_store.dart';
import 'package:reader/services/page_repository.dart';

class CollectionUpdateBuilder extends StatefulWidget {
  const CollectionUpdateBuilder({
    super.key,
    required this.items,
    required this.scope,
    required this.online,
    required this.revision,
    required this.refreshRequest,
    required this.store,
    required this.repository,
    required this.builder,
  });

  final List<ProfileLibraryItem> items;
  final String scope;
  final bool online;
  final int revision;
  final int refreshRequest;
  final LocalLibraryStore store;
  final PageRepository repository;
  final Widget Function(Set<String> updatedHrefs) builder;

  @override
  State<CollectionUpdateBuilder> createState() =>
      _CollectionUpdateBuilderState();
}

class _CollectionUpdateBuilderState extends State<CollectionUpdateBuilder> {
  Set<String> _updates = const {};
  late CollectionUpdateChecker _checker;

  CollectionUpdateChecker _createChecker() =>
      CollectionUpdateChecker(widget.store, widget.repository, (updates) {
        if (!setEquals(_updates, updates)) setState(() => _updates = updates);
      });

  @override
  void initState() {
    super.initState();
    _checker = _createChecker();
    _restart(force: false);
  }

  @override
  void didUpdateWidget(CollectionUpdateBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    final force = oldWidget.refreshRequest != widget.refreshRequest;
    final sourceChanged =
        oldWidget.store != widget.store ||
        oldWidget.repository != widget.repository;
    if (sourceChanged) {
      _checker.cancel();
      _checker = _createChecker();
    }
    final scopeChanged = sourceChanged || oldWidget.scope != widget.scope;
    if (scopeChanged) _updates = const {};
    if (scopeChanged ||
        force ||
        oldWidget.online != widget.online ||
        oldWidget.revision != widget.revision ||
        oldWidget.items != widget.items) {
      _restart(force: force);
    }
  }

  void _restart({required bool force}) {
    _updates = {
      for (final item in widget.items)
        if (_updates.contains(item.href)) item.href,
    };
    unawaited(
      _checker.check(
        widget.items,
        scope: widget.scope,
        online: widget.online,
        force: force,
      ),
    );
  }

  @override
  void dispose() {
    _checker.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_updates);
}
