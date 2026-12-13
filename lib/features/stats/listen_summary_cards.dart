import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/styles.dart';
import '../../core/widgets.dart';
import '../../data/listen_stats.dart';
import '../../providers.dart';

/// 「今日 / 本周 / 本月」收听概览：统计详情页使用。
///
/// 版式为**一整张外框面板 + 内三列竖分隔**：外框统一承担背景模糊与 hairline
/// 描边，内列只放内容、不再各自画框。早期版本三张独立玻璃卡在暗色下半透明底
/// 偏淡、hairline 发虚，且 `AMGlass` 内部 `ClipRRect+Stack` 不随父级 stretch
/// 拉伸，导致三卡高度参差、文本无界宽度测量后溢出 1px 报红条。改成外框内列后，
/// 三列等宽、等高，边框与外层面板完全对齐。
class ListenSummaryCards extends ConsumerWidget {
  const ListenSummaryCards({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    final stats = ref.watch(listenStatsProvider);

    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.md, AppSpacing.md, AppSpacing.md, AppSpacing.md),
      // IntrinsicHeight 先测各列自然高度取最大值作为行高，再靠 stretch 把
      // 三列与竖分隔线拉到同一高度；缺了它，Row 在 ListView 的无界高度下
      // 会被 stretch 逼出无限高度断言。
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _StatCard(
                style: style,
                label: '今日播放',
                seconds: stats.todaySeconds,
                caption: _todayCaption(stats),
              ),
            ),
            _Divider(style: style),
            Expanded(
              child: _StatCard(
                style: style,
                label: '本周播放',
                seconds: stats.weekSeconds,
                caption: stats.weekSeconds == 0
                    ? '本周还没听'
                    : '日均 ${listenMinutes(stats.weekDailyAverageSeconds)} 分钟',
              ),
            ),
            _Divider(style: style),
            Expanded(
              child: _StatCard(
                style: style,
                label: '本月播放',
                seconds: stats.monthSeconds,
                caption: stats.monthSeconds == 0
                    ? '本月还没听'
                    : '${stats.monthActiveDays} 天有记录',
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 今日卡片底部：优先给「较昨天」的增减，昨天无记录时退回展示昨天的量。
  String _todayCaption(ListenStats stats) {
    final today = listenMinutes(stats.todaySeconds);
    final yesterday = listenMinutes(stats.yesterdaySeconds);
    if (stats.yesterdaySeconds == 0) {
      return stats.todaySeconds == 0 ? '还没有记录' : '今天开始记录';
    }
    final delta = today - yesterday;
    if (delta == 0) return '与昨天持平';
    return delta > 0 ? '较昨天 +$delta' : '较昨天 $delta';
  }
}

/// 内列之间的竖细分隔线，上下留出呼吸边距，高度随外框拉伸。
class _Divider extends StatelessWidget {
  final AppStyle style;
  const _Divider({required this.style});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      margin: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      color: style.surfaceBorder,
    );
  }
}

class _StatCard extends StatelessWidget {
  final AppStyle style;
  final String label;
  final int seconds;
  final String caption;
  const _StatCard({
    required this.style,
    required this.label,
    required this.seconds,
    required this.caption,
  });

  @override
  Widget build(BuildContext context) {
    final minutes = listenMinutes(seconds);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.inline),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: style.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          // 数字会随播放逐分钟增长：定高 + 只缩不拉，卡片高度始终不乱跳；
          // 外层限宽让 FittedBox 拿到列宽，避免在无界宽度下测量溢出。
          SizedBox(
            height: 30,
            width: double.infinity,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '$minutes',
                    style: TextStyle(
                      color: style.textPrimary,
                      fontSize: 23,
                      height: 1,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 3),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 1.5),
                    child: Text(
                      '分钟',
                      style: TextStyle(
                        color: style.textSecondary,
                        fontSize: 10,
                        height: 1,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          // 说明行固定高度：行高 + 字号余量收进 16px，避免 1px 底部溢出红条。
          SizedBox(
            height: 16,
            child: Text(
              caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: style.textSecondary.withValues(alpha: 0.85),
                fontSize: 10,
                height: 1.0,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
