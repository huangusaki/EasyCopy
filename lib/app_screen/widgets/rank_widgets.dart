// ignore_for_file: use_key_in_widget_constructors

part of '../widgets.dart';

class RankRow extends StatelessWidget {
  const RankRow({required this.item, required this.onTap, this.onPreview});

  final RankEntryData item;
  final VoidCallback onTap;
  final VoidCallback? onPreview;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final rank = int.tryParse(item.rankLabel.trim());
    final top = rank != null && rank >= 1 && rank <= 3;
    final (trendIcon, trendColor, trendLabel) = switch (item.trend) {
      'up' => (
        Icons.trending_up_rounded,
        theme.extension<AppSemanticColors>()!.success,
        '上升',
      ),
      'down' => (Icons.trending_down_rounded, colors.error, '下降'),
      _ => (Icons.trending_flat_rounded, colors.onSurfaceVariant, '持平'),
    };
    final meta = TextStyle(fontSize: 12, color: colors.onSurfaceVariant);
    return Material(
      type: MaterialType.transparency,
      child: ComicCardInk(
        onTap: onTap,
        onLongPress: onPreview,
        child: Row(
          spacing: 10,
          children: [
            Container(
              width: 32,
              height: 32,
              alignment: Alignment.center,
              decoration: top
                  ? BoxDecoration(
                      color: colors.primaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    )
                  : null,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  item.rankLabel,
                  style: TextStyle(
                    color: top
                        ? colors.onPrimaryContainer
                        : colors.onSurfaceVariant,
                    fontSize: top ? 17 : 14,
                    fontWeight: top ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ),
            SizedBox(
              width: 54,
              child: CoverImage(
                imageUrl: item.coverUrl,
                aspectRatio: 0.72,
                borderRadius: 9,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Text(
                    ChineseConverter.instance.convert(item.title),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (item.authors.isNotEmpty)
                    Text(
                      ChineseConverter.instance.convert(item.authors),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: meta,
                    ),
                  Row(
                    spacing: 4,
                    children: [
                      Expanded(
                        child: Text(
                          ChineseConverter.instance.convert(item.heat),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: meta,
                        ),
                      ),
                      Icon(trendIcon, size: 16, color: trendColor),
                      Text(trendLabel, style: meta.copyWith(color: trendColor)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
