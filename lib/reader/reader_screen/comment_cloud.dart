part of '../reader_screen.dart';

extension _ReaderCommentCloud on ReaderScreenState {
  static const _messageStyle = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w700,
    height: 1.25,
  );
  static const double _avatarSize = 22;
  static const double _avatarStep = _avatarSize - 8;

  Widget _buildReaderCommentComposer(
    BuildContext context,
    ReaderPageData page,
  ) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final bool isAuthenticated = _controller.session.isAuthenticated;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide(color: colorScheme.outlineVariant),
    );
    final Widget actionButton = isAuthenticated
        ? FilledButton(
            onPressed: _controller.isCommentSubmitting
                ? null
                : () => unawaited(_controller.submitComment(page)),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(_controller.isCommentSubmitting ? '发送中' : '发送'),
          )
        : TextButton(
            onPressed: () => unawaited(widget.onRequestAuth()),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('登录'),
          );
    return Stack(
      alignment: Alignment.bottomRight,
      children: <Widget>[
        TextField(
          controller: _controller.commentController,
          focusNode: commentFocus,
          enabled: !_controller.isCommentSubmitting,
          readOnly: !isAuthenticated,
          onTap: !isAuthenticated
              ? () => unawaited(widget.onRequestAuth())
              : _controller.hideChapterControls,
          onTapOutside: (_) => commentFocus.unfocus(),
          maxLines: 3,
          minLines: 2,
          textInputAction: TextInputAction.newline,
          decoration: InputDecoration(
            hintText: isAuthenticated ? '说点什么...' : '登录后评论',
            filled: true,
            fillColor: colorScheme.surface,
            border: border,
            enabledBorder: border,
            focusedBorder: border.copyWith(
              borderSide: BorderSide(color: colorScheme.primary, width: 1.2),
            ),
            contentPadding: const EdgeInsets.fromLTRB(12, 10, 90, 12),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(right: 8, bottom: 8),
          child: actionButton,
        ),
      ],
    );
  }

  Widget _buildReaderCommentCloud(
    BuildContext context,
    ReaderPageData page, {
    required List<ChapterComment> comments,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    if (_controller.isCommentsLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_controller.commentsError.isNotEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              _controller.commentsError,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colorScheme.onSurface.withValues(alpha: 0.78),
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => unawaited(_controller.loadComments(page)),
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (comments.isEmpty) {
      return _buildReaderCommentEmptyState(colorScheme);
    }
    return _CommentCloudBody(reader: this, comments: comments);
  }

  Widget _buildReaderCommentEmptyState(ColorScheme colorScheme) {
    return ReaderCommentEmptyStateLayout(
      child: Text(
        '暂无评论',
        textAlign: TextAlign.center,
        style: TextStyle(
          color: colorScheme.onSurface.withValues(alpha: 0.72),
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  ReaderCommentCloudLayout _buildReaderCommentCloudLayout(
    BuildContext context,
    List<ReaderCommentCluster> clusters, {
    required double maxWidth,
  }) {
    final double availableWidth = maxWidth
        .clamp(120.0, double.infinity)
        .toDouble();
    const double slotWidth = 6;
    const double runSpacing = 6;
    final double maxBubbleWidth = availableWidth >= 420
        ? availableWidth * 0.72
        : availableWidth * 0.92;
    final double minBubbleWidth = math.min(
      maxBubbleWidth,
      availableWidth >= 420 ? 72 : 56,
    );
    final int slotCount = math.max(1, (availableWidth / slotWidth).floor());
    final List<double> skyline = List<double>.filled(slotCount, 0);
    final List<ReaderCommentBubblePlacement> placements =
        <ReaderCommentBubblePlacement>[];
    for (int index = 0; index < clusters.length; index++) {
      final ReaderCommentBubbleMetrics metrics = _measureReaderCommentBubble(
        context,
        clusters[index],
        minBubbleWidth: minBubbleWidth,
        maxBubbleWidth: maxBubbleWidth,
      );
      final int span = math.max(
        1,
        math.min(slotCount, (metrics.width / slotWidth).ceil()),
      );
      int bestStart = 0;
      double bestTop = double.infinity;
      for (int start = 0; start <= slotCount - span; start++) {
        double top = 0;
        for (int offset = 0; offset < span; offset++) {
          top = math.max(top, skyline[start + offset]);
        }
        if (top < bestTop - 0.5) {
          bestTop = top;
          bestStart = start;
          if (bestTop == 0) break;
        }
      }
      final double left = bestStart * slotWidth;
      placements.add(
        ReaderCommentBubblePlacement(
          index: index,
          left: left,
          top: bestTop,
          width: metrics.width,
          height: metrics.height,
        ),
      );
      final double nextHeight = bestTop + metrics.height + runSpacing;
      for (int offset = 0; offset < span; offset++) {
        skyline[bestStart + offset] = nextHeight;
      }
    }
    final double contentHeight = placements.isEmpty
        ? 0
        : math.max(0, skyline.reduce(math.max) - runSpacing).toDouble();
    return ReaderCommentCloudLayout(
      height: contentHeight,
      placements: placements,
    );
  }

  ReaderCommentBubbleMetrics _measureReaderCommentBubble(
    BuildContext context,
    ReaderCommentCluster cluster, {
    required double minBubbleWidth,
    required double maxBubbleWidth,
  }) {
    const double horizontalPadding = 12;
    const double verticalPadding = 10;
    const double avatarGap = 5;
    final double avatarWidth = _readerCommentAvatarStackWidth(cluster);
    final TextPainter painter = TextPainter(
      text: TextSpan(style: _messageStyle, text: cluster.message),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final double bubbleWidth =
        (painter.width + horizontalPadding + avatarWidth + avatarGap)
            .clamp(minBubbleWidth, maxBubbleWidth)
            .toDouble();
    painter.layout(
      maxWidth: math.max(
        18,
        bubbleWidth - horizontalPadding - avatarWidth - avatarGap,
      ),
    );
    final double contentHeight = math.max(_avatarSize, painter.height);
    painter.dispose();
    return ReaderCommentBubbleMetrics(
      width: bubbleWidth,
      height: contentHeight + verticalPadding,
    );
  }

  Widget _buildReaderCommentBubble(
    BuildContext context,
    ReaderCommentCluster cluster, {
    required int index,
    required double width,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final List<Color> bubbleColors = <Color>[
      colorScheme.secondaryContainer.withValues(alpha: 0.96),
      colorScheme.tertiaryContainer.withValues(alpha: 0.96),
      colorScheme.primaryContainer.withValues(alpha: 0.94),
      colorScheme.surfaceContainerHigh.withValues(alpha: 0.98),
    ];
    final Color backgroundColor = bubbleColors[index % bubbleColors.length];
    final Color foregroundColor =
        ThemeData.estimateBrightnessForColor(backgroundColor) == Brightness.dark
        ? Colors.white
        : colorScheme.onSurface;
    final TextStyle messageStyle = _messageStyle.copyWith(
      color: foregroundColor,
    );
    return SizedBox(
      width: width,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: foregroundColor.withValues(alpha: 0.06)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 5, 6, 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _buildReaderCommentAvatarStack(cluster, foregroundColor),
              const SizedBox(width: 5),
              Flexible(
                child: RichText(
                  textScaler: MediaQuery.textScalerOf(context),
                  text: TextSpan(style: messageStyle, text: cluster.message),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  double _readerCommentAvatarStackWidth(ReaderCommentCluster cluster) {
    return _avatarSize + (cluster.avatarUrls.length - 1) * _avatarStep;
  }

  Widget _buildReaderCommentAvatarStack(
    ReaderCommentCluster cluster,
    Color foregroundColor,
  ) {
    final int visibleCount = cluster.avatarUrls.length;
    return SizedBox(
      width: _readerCommentAvatarStackWidth(cluster),
      height: _avatarSize,
      child: Stack(
        clipBehavior: Clip.none,
        children: List<Widget>.generate(visibleCount, (int index) {
          final bool isOverflowAvatar =
              cluster.hasOverflowAvatars && index == visibleCount - 1;
          return Positioned(
            left: index * _avatarStep,
            top: 0,
            child: SizedBox(
              width: _avatarSize,
              height: _avatarSize,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: foregroundColor.withValues(alpha: 0.18),
                    width: 1,
                  ),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    _buildReaderCommentAvatar(cluster.avatarUrls[index]),
                    if (isOverflowAvatar)
                      ClipOval(
                        child: ColoredBox(
                          color: Colors.black.withValues(alpha: 0.54),
                          child: const Center(
                            child: Text(
                              '...',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                                height: 1,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildReaderCommentAvatar(String avatarUrl) {
    const fallback = CircleAvatar(
      radius: _avatarSize / 2,
      child: Icon(Icons.person_rounded, size: 13),
    );
    if (avatarUrl.trim().isEmpty) return fallback;
    final pixels = (_avatarSize * MediaQuery.devicePixelRatioOf(context))
        .ceil();
    return ClipOval(
      child: CachedNetworkImage(
        imageUrl: avatarUrl,
        memCacheWidth: pixels,
        memCacheHeight: pixels,
        width: _avatarSize,
        height: _avatarSize,
        fit: BoxFit.cover,
        cacheManager: AppImageCaches.readerCache,
        errorWidget: (context, url, error) => fallback,
      ),
    );
  }
}

class _CommentCloudBody extends StatefulWidget {
  const _CommentCloudBody({required this.reader, required this.comments});
  final ReaderScreenState reader;
  final List<ChapterComment> comments;

  @override
  State<_CommentCloudBody> createState() => _CommentCloudBodyState();
}

class _CommentCloudBodyState extends State<_CommentCloudBody> {
  late List<ReaderCommentCluster> _clusters;
  (double, TextScaler, TextDirection)? _geometry;
  late ReaderCommentCloudLayout _layout;
  Drag? _drag;

  @override
  void initState() {
    super.initState();
    _clusters = buildReaderCommentClusters(widget.comments);
  }

  @override
  void didUpdateWidget(covariant _CommentCloudBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.comments, oldWidget.comments)) {
      _clusters = buildReaderCommentClusters(widget.comments);
      _geometry = null;
    }
  }

  @override
  void dispose() {
    _drag?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reader = widget.reader;
    if (_clusters.isEmpty) {
      return reader._buildReaderCommentEmptyState(
        Theme.of(context).colorScheme,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final key = (
          constraints.maxWidth,
          MediaQuery.textScalerOf(context),
          Directionality.of(context),
        );
        if (_geometry != key) {
          _layout = reader._buildReaderCommentCloudLayout(
            context,
            _clusters,
            maxWidth: constraints.maxWidth,
          );
          _geometry = key;
        }
        final height = _layout.height + 8;
        final viewport = math.min(height, constraints.maxHeight);
        final scroll = reader.controller.commentScrollController;
        return SizedBox(
          height: viewport,
          child: Stack(
            children: [
              IgnorePointer(
                child: CustomScrollView(
                  controller: scroll,
                  primary: false,
                  slivers: [
                    SliverLayoutBuilder(
                      builder: (context, constraints) {
                        final start =
                            constraints.scrollOffset + constraints.cacheOrigin;
                        final end = start + constraints.remainingCacheExtent;
                        return SliverToBoxAdapter(
                          child: SizedBox(
                            height: height,
                            child: Stack(
                              children: [
                                for (final p in _layout.placements)
                                  if (p.top + 4 <= end &&
                                      p.top + p.height + 4 >= start)
                                    Positioned(
                                      key: ValueKey(p.index),
                                      left: p.left,
                                      top: p.top + 4,
                                      child: reader._buildReaderCommentBubble(
                                        context,
                                        _clusters[p.index],
                                        index: p.index,
                                        width: p.width,
                                      ),
                                    ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              if (height > viewport + 0.5)
                Align(
                  child: FractionallySizedBox(
                    widthFactor: 0.3,
                    heightFactor: 1,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onVerticalDragStart: (details) {
                        _drag = scroll.position.drag(
                          details,
                          () => _drag = null,
                        );
                      },
                      onVerticalDragUpdate: (details) => _drag?.update(details),
                      onVerticalDragEnd: (details) => _drag?.end(details),
                      onVerticalDragCancel: () => _drag?.cancel(),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
