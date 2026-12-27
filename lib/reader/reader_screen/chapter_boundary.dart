part of '../reader_screen.dart';

extension _ReaderChapterBoundary on ReaderScreenState {
  Widget _buildNextChapterCue() {
    return Positioned.fill(
      child: ListenableBuilder(
        listenable: _controller.gestureFrameListenable,
        builder: (BuildContext context, Widget? _) {
          final isPrevious = _controller.previousChapterPullDistance > 0;
          if (!isPrevious && _controller.nextChapterPullDistance <= 0) {
            return const SizedBox.shrink();
          }
          return _buildBoundaryCueOverlayEntry(context, isPrevious: isPrevious);
        },
      ),
    );
  }

  Widget _buildBoundaryCueOverlayEntry(
    BuildContext context, {
    required bool isPrevious,
  }) {
    final EdgeInsets viewPadding = MediaQuery.viewPaddingOf(context);
    final ReaderPreferences preferences = _controller.preferences;
    final Alignment alignment;
    final EdgeInsets padding;
    if (_controller.isPaged) {
      final bool nextOnRight =
          preferences.readingDirection == ReaderReadingDirection.rightToLeft;
      final bool placeOnRight = isPrevious ? !nextOnRight : nextOnRight;
      alignment = placeOnRight ? Alignment.centerRight : Alignment.centerLeft;
      padding = EdgeInsets.only(
        left: placeOnRight ? 0 : viewPadding.left + 14,
        right: placeOnRight ? viewPadding.right + 14 : 0,
      );
    } else {
      alignment = isPrevious ? Alignment.topCenter : Alignment.bottomCenter;
      padding = EdgeInsets.only(
        top: isPrevious ? viewPadding.top + 18 : 0,
        bottom: isPrevious
            ? 0
            : (viewPadding.bottom > 0 ? viewPadding.bottom : 0) + 18,
      );
    }
    return Align(
      alignment: alignment,
      child: Padding(
        padding: padding,
        child: _buildReaderChapterBoundaryCue(context, isPrevious: isPrevious),
      ),
    );
  }

  Widget _buildReaderChapterBoundaryCue(
    BuildContext context, {
    required bool isPrevious,
  }) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final ReaderPreferences preferences = _controller.preferences;
    final bool isLoading = _controller.isNextChapterLoading;
    final double pullDistance = isPrevious
        ? _controller.previousChapterPullDistance
        : _controller.nextChapterPullDistance;
    final bool isReady =
        (isPrevious
            ? _controller.previousChapterPullReady
            : _controller.nextChapterPullReady) &&
        !isLoading;
    final double triggerDistance = _controller.chapterTriggerDistance;
    final double progress = (pullDistance / triggerDistance)
        .clamp(0, 1)
        .toDouble();
    final IconData directionIcon = switch ((
      isPrevious,
      _controller.isPaged,
      preferences.readingDirection,
    )) {
      (false, true, ReaderReadingDirection.leftToRight) =>
        Icons.chevron_left_rounded,
      (false, true, ReaderReadingDirection.rightToLeft) =>
        Icons.chevron_right_rounded,
      (true, true, ReaderReadingDirection.leftToRight) =>
        Icons.chevron_right_rounded,
      (true, true, ReaderReadingDirection.rightToLeft) =>
        Icons.chevron_left_rounded,
      (false, true, _) => Icons.chevron_left_rounded,
      (false, false, _) => Icons.expand_less_rounded,
      (true, false, _) => Icons.expand_more_rounded,
      (true, true, _) => Icons.chevron_right_rounded,
    };
    final String label = isPrevious ? '上一章' : '下一章';
    final Color accentColor = colorScheme.primary;
    const double iconSize = 18;

    return AnimatedOpacity(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutQuart,
      opacity: isLoading || isReady ? 1 : (0.5 + progress * 0.5).clamp(0, 1),
      child: AnimatedScale(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutQuart,
        scale: isReady ? 1.0 : 0.88 + (progress * 0.12),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: colorScheme.surface.withValues(alpha: 0.82),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: accentColor.withValues(
                alpha: isReady ? 0.5 : 0.15 + (progress * 0.2),
              ),
              width: isReady ? 1.5 : 1.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (isLoading)
                SizedBox.square(
                  dimension: iconSize,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.0,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      accentColor.withValues(alpha: 0.8),
                    ),
                  ),
                )
              else
                Icon(
                  directionIcon,
                  size: iconSize,
                  color: accentColor.withValues(
                    alpha: isReady ? 1 : 0.5 + (progress * 0.5),
                  ),
                ),
              const SizedBox(width: 4),
              Text(
                isLoading ? '加载中' : (isReady ? '松手跳转' : label),
                style: TextStyle(
                  color: isReady
                      ? accentColor
                      : colorScheme.onSurface.withValues(
                          alpha: 0.6 + (progress * 0.4),
                        ),
                  fontSize: 12,
                  fontWeight: isReady ? FontWeight.w700 : FontWeight.w600,
                  height: 1.0,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
