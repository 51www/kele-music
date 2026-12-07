import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'auto_recommend_queue.dart';
import 'models.dart';
import 'player_repository.dart';

/// 自动播放的取数上限：超过就按失败处理（宁可安静待机，也不让用户
/// 盯着一个「正在播放」却迟迟没声的界面）。底层请求超时更晚，这里只
/// 负责到点放弃，不影响请求本身。
const Duration _autoPlayLoadTimeout = Duration(seconds: 12);

/// 冷启动自动播放的结局，供调用方决定是否显示顶部轻条 / 轻提示。
enum LaunchAutoPlayResult {
  /// 开关关闭且非快捷方式触发：什么都不做。
  skipped,

  /// 从新鲜断点续播（不显示「今日推荐」轻条）。
  resumed,

  /// 起播今日推荐（或降级后的公开歌单）。
  recommend,

  /// 拉不到任何可用曲目，保持待机并提示。
  failed,
}

/// 冷启动自动播放：由 main 在首帧后调用一次。
///
/// 口径（与设置页说明一致）：
/// 1. 开关关闭且不是快捷方式 → 不播；
/// 2. 断点在有效期内（[resumeAvailable] 由调用方按
///    kAutoPlayResumeWindow 判定）→ 续播。队列恢复是 fire-and-forget，
///    `play()` 内部会等待在飞装载完成后从断点起播；
/// 3. 否则 → 今日推荐，未登录或失败时降级公开推荐歌单。
///
/// 全程不抛异常：失败返回 [LaunchAutoPlayResult.failed]，由调用方提示。
Future<LaunchAutoPlayResult> autoPlayOnLaunch({
  required NcmAudioHandler handler,
  required NcmApi api,
  required bool authenticated,
  required bool enabled,
  required bool resumeAvailable,
  bool forceRecommend = false,
}) async {
  if (!enabled && !forceRecommend) return LaunchAutoPlayResult.skipped;

  if (!forceRecommend && resumeAvailable) {
    debugPrint('[player] autoPlay 从新鲜断点续播');
    try {
      await handler.play();
      return LaunchAutoPlayResult.resumed;
    } catch (e) {
      // 续播失败不阻塞：继续尝试今日推荐，保证「打开就有声」。
      debugPrint('[player] autoPlay 续播失败，改为播今日推荐: $e');
    }
  }

  final started = await playTodayRecommend(
    handler: handler,
    api: api,
    authenticated: authenticated,
  );
  return started ? LaunchAutoPlayResult.recommend : LaunchAutoPlayResult.failed;
}

/// 直接起播今日推荐（冷启动无断点 / 桌面快捷方式共用）。
///
/// 返回 false 表示取不到歌（调用方负责提示），整个过程不抛异常，
/// 也不会顺带清空当前队列——只有真的拿到曲目才 `playQueue`。
Future<bool> playTodayRecommend({
  required NcmAudioHandler handler,
  required NcmApi api,
  required bool authenticated,
}) async {
  final songs = await loadAutoRecommendQueue(
    api: api,
    authenticated: authenticated,
  ).timeout(
    _autoPlayLoadTimeout,
    onTimeout: () {
      debugPrint('[player] autoPlay 取数超过 ${_autoPlayLoadTimeout.inSeconds}s，放弃');
      return const <Song>[];
    },
  );
  if (songs.isEmpty) {
    debugPrint('[player] autoPlay 今日推荐为空，保持待机');
    return false;
  }
  try {
    debugPrint('[player] autoPlay 今日推荐 ${songs.length} 首，开始起播');
    await handler.playQueue(songs, 0);
    return true;
  } catch (e) {
    debugPrint('[player] autoPlay 起播失败: $e');
    return false;
  }
}
