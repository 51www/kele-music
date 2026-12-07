import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'models.dart';

/// 「今日推荐」兜底曲目加载器（冷启动自动播放 / 桌面快捷方式共用）。
///
/// 降级链（任何一步拿到非空曲目即返回）：
/// 1. 已登录 → `/recommend/songs`（今日推荐，需 cookie）；
/// 2. `/personalized` 前几张公开推荐歌单（免登录）；
/// 3. `/top/playlist` 热门歌单（免登录，最后兜底）。
///
/// 全程不抛异常：取不到就返回空列表，由调用方提示并保持待机态。
/// 注意调用方必须先判登录态——过期 cookie 调 `/recommend/songs` 会 301
/// 触发统一登出，在自动播放场景下会把用户莫名踢回登录页。
Future<List<Song>> loadAutoRecommendQueue({
  required NcmApi api,
  required bool authenticated,
}) async {
  if (authenticated) {
    try {
      final songs = await api.recommendSongs();
      if (songs.isNotEmpty) return songs;
      debugPrint('[player] autoRecommend 今日推荐为空，降级公开歌单');
    } catch (e) {
      debugPrint('[player] autoRecommend 今日推荐失败: $e');
    }
  }

  try {
    final playlists = await api.personalizedPlaylists();
    final songs = await _firstPlayable(api, playlists, limit: 3);
    if (songs.isNotEmpty) return songs;
    debugPrint('[player] autoRecommend 推荐歌单无可用曲目，降级热门歌单');
  } catch (e) {
    debugPrint('[player] autoRecommend 推荐歌单失败: $e');
  }

  try {
    final playlists = await api.topPlaylists(limit: 5);
    final songs = await _firstPlayable(api, playlists, limit: 5);
    if (songs.isNotEmpty) return songs;
  } catch (e) {
    debugPrint('[player] autoRecommend 热门歌单失败: $e');
  }

  return const [];
}

/// 按顺序尝试前 [limit] 张歌单，返回第一个有曲目的结果。
/// 跳过合成/占位歌单（id <= 0，如「每日推荐」头卡），单张失败不影响后续。
Future<List<Song>> _firstPlayable(
  NcmApi api,
  List<Playlist> playlists, {
  required int limit,
}) async {
  for (final p in playlists.take(limit)) {
    if (p.id <= 0) continue;
    try {
      final detail = await api.playlistDetail(p.id);
      if (detail.tracks.isNotEmpty) return detail.tracks;
    } catch (e) {
      debugPrint('[player] autoRecommend 歌单 ${p.id} 取曲目失败: $e');
    }
  }
  return const [];
}
