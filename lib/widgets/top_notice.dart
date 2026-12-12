import 'dart:async';

import 'package:flutter/material.dart';

enum TopNoticeTone { info, success, warning, error }

class TopNotice {
  static OverlayEntry? _currentEntry;
  static Timer? _dismissTimer;

  static void show(
    BuildContext context,
    String message, {
    TopNoticeTone tone = TopNoticeTone.info,
    Duration duration = const Duration(seconds: 3),
  }) {
    final String trimmedMessage = message.trim();
    if (trimmedMessage.isEmpty) {
      return;
    }
    final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) {
      return;
    }
    _remove(_currentEntry);
    late final OverlayEntry entry;
    void dismiss() => _remove(entry);
    entry = OverlayEntry(
      builder: (_) => _TopNoticeBubble(
        message: trimmedMessage,
        tone: tone,
        onDismissed: dismiss,
      ),
    );
    _currentEntry = entry;
    overlay.insert(entry);
    _dismissTimer = Timer(duration, dismiss);
  }

  static void _remove(OverlayEntry? entry) {
    if (entry == null || !identical(_currentEntry, entry)) return;
    _dismissTimer?.cancel();
    _dismissTimer = null;
    _currentEntry = null;
    entry.remove();
  }

  static TopNoticeTone toneForMessage(String message) {
    if (message.contains('失败') ||
        message.contains('异常') ||
        message.contains('错误') ||
        message.contains('失效') ||
        message.contains('不可用')) {
      return TopNoticeTone.error;
    }
    if (message.contains('警告') ||
        message.contains('稍后') ||
        message.contains('阻止')) {
      return TopNoticeTone.warning;
    }
    if (message.contains('已') ||
        message.contains('完成') ||
        message.contains('恢复') ||
        message.contains('继续')) {
      return TopNoticeTone.success;
    }
    return TopNoticeTone.info;
  }
}

class _TopNoticeBubble extends StatelessWidget {
  const _TopNoticeBubble({
    required this.message,
    required this.tone,
    required this.onDismissed,
  });

  final String message;
  final TopNoticeTone tone;
  final VoidCallback onDismissed;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final _TopNoticePalette palette = _paletteFor(colorScheme);
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: 1),
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            builder: (BuildContext context, double value, Widget? child) {
              return Transform.translate(
                offset: Offset(0, -16 * (1 - value)),
                child: Opacity(opacity: value, child: child),
              );
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: onDismissed,
                  borderRadius: BorderRadius.circular(18),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: palette.backgroundColor,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: palette.borderColor, width: 1),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.12),
                          blurRadius: 18,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 13,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Icon(
                            palette.icon,
                            size: 18,
                            color: palette.foregroundColor,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              message,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: palette.foregroundColor,
                                fontWeight: FontWeight.w600,
                                height: 1.35,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  _TopNoticePalette _paletteFor(ColorScheme colorScheme) {
    return switch (tone) {
      TopNoticeTone.success => _TopNoticePalette(
        backgroundColor: colorScheme.tertiaryContainer,
        foregroundColor: colorScheme.onTertiaryContainer,
        borderColor: colorScheme.tertiary.withValues(alpha: 0.34),
        icon: Icons.check_circle_rounded,
      ),
      TopNoticeTone.warning => _TopNoticePalette(
        backgroundColor: colorScheme.secondaryContainer,
        foregroundColor: colorScheme.onSecondaryContainer,
        borderColor: colorScheme.secondary.withValues(alpha: 0.32),
        icon: Icons.warning_amber_rounded,
      ),
      TopNoticeTone.error => _TopNoticePalette(
        backgroundColor: colorScheme.errorContainer,
        foregroundColor: colorScheme.onErrorContainer,
        borderColor: colorScheme.error.withValues(alpha: 0.36),
        icon: Icons.error_rounded,
      ),
      TopNoticeTone.info => _TopNoticePalette(
        backgroundColor: colorScheme.surfaceContainerHigh,
        foregroundColor: colorScheme.onSurface,
        borderColor: colorScheme.outlineVariant,
        icon: Icons.info_rounded,
      ),
    };
  }
}

class _TopNoticePalette {
  const _TopNoticePalette({
    required this.backgroundColor,
    required this.foregroundColor,
    required this.borderColor,
    required this.icon,
  });

  final Color backgroundColor;
  final Color foregroundColor;
  final Color borderColor;
  final IconData icon;
}
