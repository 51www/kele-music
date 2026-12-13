import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/styles.dart';
import '../../core/widgets.dart';
import '../../data/listen_stats.dart';
import '../../providers.dart';

/// 「我的」页顶部收听大环：
///
/// 一个圆环分三段，分别对应今日 / 本周 / 本月播放；中心放累计收听总量。
/// 与「收听统计」详情页的三栏卡片共用同一份 [listenStatsProvider] 快照，
/// 口径一致，只是两处版式不同（详情页看明细用卡片，首页看概览用大环）。
class ListenRingDial extends ConsumerWidget {
  const ListenRingDial({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    final stats = ref.watch(listenStatsProvider);

    final today = stats.todaySeconds;
    final week = stats.weekSeconds;
    final month = stats.monthSeconds;
    final activeDays = stats.activeDays;
    // 环进度 = 累计天数 / 当前阶段目标：30 天以内按 30 算，之后换 365，
    // 再之后按 1000 / 1 万 / 10 万递增，让「坚持了多久」既有早期增长，
    // 又不会一进 365 天就把环贴满。
    final targetDays = _targetDays(activeDays);
    final progress = (activeDays / targetDays).clamp(0.0, 1.0);

    final segments = [
      _Segment(
        seconds: today,
        label: '今日',
        color: style.accent,
      ),
      _Segment(
        seconds: week,
        label: '本周',
        color: style.accent.withValues(alpha: 0.6),
      ),
      _Segment(
        seconds: month,
        label: '本月',
        color: style.accent.withValues(alpha: 0.32),
      ),
    ];

    return GlassPanel(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('收听概览',
                    style: TextStyle(
                        color: style.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.2)),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Center(
            child: SizedBox(
              width: 188,
              height: 188,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  TweenAnimationBuilder<double>(
                    tween: Tween<double>(begin: 0, end: progress),
                    duration: const Duration(milliseconds: 700),
                    curve: Curves.easeOutCubic,
                    builder: (context, value, _) => CustomPaint(
                      size: const Size(188, 188),
                      painter: _RingPainter(
                        accent: style.accent,
                        track: style.textSecondary.withValues(alpha: 0.12),
                        strokeWidth: 13,
                        progress: value,
                      ),
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(activeDays.toString(),
                                style: TextStyle(
                                    color: style.textPrimary,
                                    fontSize: 30,
                                    height: 1,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.5,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures()
                                    ])),
                            const SizedBox(width: 4),
                            Padding(
                              padding: const EdgeInsets.only(bottom: 3),
                              child: Text('天',
                                  style: TextStyle(
                                      color: style.textSecondary,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500)),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text('累计天数',
                          style: TextStyle(
                              color: style.textSecondary, fontSize: 11)),
                      const SizedBox(height: 3),
                      Text('目标 $targetDays 天',
                          style: TextStyle(
                              color: style.textSecondary.withValues(alpha: 0.75),
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500)),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              for (final s in segments)
                Expanded(
                  child: _Legend(
                    style: style,
                    label: s.label,
                    seconds: s.seconds,
                    color: s.color,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Segment {
  final int seconds;
  final String label;
  final Color color;
  const _Segment({
    required this.seconds,
    required this.label,
    required this.color,
  });
}

class _Legend extends StatelessWidget {
  final AppStyle style;
  final String label;
  final int seconds;
  final Color color;
  const _Legend({
    required this.style,
    required this.label,
    required this.seconds,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final d = formatListenDuration(seconds);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: AppSpacing.xs),
            Text(label,
                style: TextStyle(
                    color: style.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600)),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(d.spaced,
              maxLines: 1,
              style: TextStyle(
                  color: style.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()])),
        ),
      ],
    );
  }
}

/// 圆环绘制：浅灰底环 + 一整圈连续同色前景环，不做分段，避免色段割裂。
class _RingPainter extends CustomPainter {
  final Color accent;
  final Color track;
  final double strokeWidth;

  /// 0~1：顺时针从 12 点开始画多长。
  final double progress;
  const _RingPainter({
    required this.accent,
    required this.track,
    required this.strokeWidth,
    required this.progress,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = (size.shortestSide - strokeWidth) / 2;

    final trackPaint = Paint()
      ..color = track
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, radius, trackPaint);

    if (progress <= 0) return;
    final fgPaint = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    final rect = Rect.fromCircle(center: center, radius: radius);
    // 从 12 点（-π/2）开始顺时针铺开。
    canvas.drawArc(rect, -math.pi / 2, 2 * math.pi * progress, false, fgPaint);
  }

  @override
  bool shouldRepaint(covariant _RingPainter oldDelegate) =>
      oldDelegate.accent != accent ||
      oldDelegate.track != track ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.progress != progress;
}

/// 累计天数的阶段目标：≤30 → 30，≤365 → 365，之后 1000 / 1 万 / 10 万…
///
/// 用「≤」而不是「<」：刚好满 30 天时环是满的（今天刚好达成这一档），
/// 第 31 天才切到 365 档，避免里程碑当天显示成 8% 让人以为进度没了。
int _targetDays(int days) {
  if (days <= 30) return 30;
  if (days <= 365) return 365;
  var target = 1000;
  while (days > target && target < 10000000) {
    target *= 10;
  }
  return target;
}
