import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/styles.dart';
import '../../core/widgets.dart';
import '../../data/models.dart';
import '../../providers.dart';

/// 播客卡：方形封面 + 名称 + 「主播 · N 期」。
/// 与 PlaylistCard 保持同一视觉节奏（同一封面边长、同一标题块高度），
/// 两者并排出现在发现页时不会一高一低。
class PodcastCard extends ConsumerWidget {
  final Podcast podcast;
  final double size;
  final VoidCallback? onTap;

  const PodcastCard(
      {super.key, required this.podcast, this.size = 150, this.onTap});

  static const double coverGap = AppSpacing.sm;
  static const double titleBlockHeight = 42;
  static double cardHeight(double size) => size + coverGap + titleBlockHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: size,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CoverImage(
                url: podcast.coverUrl,
                size: size,
                radius: BorderRadius.circular(AMTokens.radiusArt)),
            const SizedBox(height: coverGap),
            SizedBox(
              height: titleBlockHeight,
              width: size,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(podcast.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: style.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          height: 1.3)),
                  Text(
                      podcast.subtitle.isEmpty ? '播客' : podcast.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: style.textSecondary,
                          fontSize: 13,
                          height: 1.3)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 单集行：封面 + 标题两行 + 「日期 · 时长 · 播放量」。
/// 整行可点即播，行内不再放播放按钮（避免注意力分散与误触）。
class EpisodeRow extends ConsumerWidget {
  final Episode episode;
  final bool isCurrent;
  final VoidCallback? onTap;

  const EpisodeRow(
      {super.key,
      required this.episode,
      this.isCurrent = false,
      this.onTap});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    final sp = AppSpacing.of(context);
    final meta = <String>[
      if (episode.createTime > 0) fmtShortDate(episode.createTime),
      if (episode.duration > 0) fmtLongDuration(episode.duration),
      if (episode.listenerCount > 0) '${fmtCount(episode.listenerCount)}播放',
    ].join(' · ');

    return GlassPanel(
      padding: EdgeInsets.all(sp.inline),
      child: InkWell(
        borderRadius: BorderRadius.circular(style.uiRadius),
        onTap: onTap,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Stack(
              children: [
                CoverImage(
                    url: episode.coverUrl,
                    size: 56,
                    radius: BorderRadius.circular(AMTokens.radiusArt)),
                if (isCurrent)
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.42),
                        borderRadius:
                            BorderRadius.circular(AMTokens.radiusArt),
                      ),
                      child: Center(
                        child: Icon(Icons.graphic_eq,
                            size: 22, color: style.accent),
                      ),
                    ),
                  ),
              ],
            ),
            SizedBox(width: sp.inline),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(episode.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: isCurrent
                              ? style.accent
                              : style.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          height: 1.35)),
                  SizedBox(height: AppSpacing.xxs),
                  Text(meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: style.textSecondary, fontSize: 12)),
                ],
              ),
            ),
            SizedBox(width: AppSpacing.sm),
            Icon(Icons.play_arrow,
                size: 20,
                color: isCurrent ? style.accent : style.textSecondary),
          ],
        ),
      ),
    );
  }
}

/// 毫秒时间戳 → `MM-dd`（跨年补年份）。
String fmtShortDate(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  final md =
      '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  return d.year == now.year ? md : '${d.year}-$md';
}

/// 毫秒时长 → `mm:ss` / `h:mm:ss`（播客动辄一小时以上，必须有小时位）。
String fmtLongDuration(int ms) {
  final total = (ms / 1000).round();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}