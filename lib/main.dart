import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'app/app.dart';
import 'core/constants.dart';
import 'core/download_registry.dart';
import 'core/launch_action.dart';
import 'core/local_store.dart';
import 'core/notification_permission.dart';
import 'data/api_client.dart';
import 'data/app_config.dart';
import 'data/auth_repository.dart';
import 'data/auto_play_on_launch.dart';
import 'data/player_repository.dart';
import 'providers.dart';

Future<NcmAudioHandler> initAudioService() => AudioService.init(
      builder: () => NcmAudioHandler(),
      config: const AudioServiceConfig(
        // 通知渠道 id 是 Android 系统持久化的标识，与应用包名无关且发布后
        // 不可更改：改动会新建渠道、残留旧渠道并丢失用户自定义的通知设置。
        // 手机端保持历史值，不随正式包名统一。
        androidNotificationChannelId: 'com.example.kele.client',
        androidNotificationChannelName: 'kele-music',
        androidNotificationIcon: 'drawable/ic_notification',
        // 暂停时**不**退出前台服务（默认 true 会 stopForeground）。ColorOS /
        // MIUI 等激进后台管控会趁此时把进程降级冻结，长时间挂起后回前台
        // 音频引擎已僵死 → 「点播放无反应，只能拖进度条或杀进程」。
        // 保持前台 + 常驻媒体通知，是 OPPO 上能活过长时间后台的关键。
        androidStopForegroundOnPause: false,
      ),
    );

Future<void> _bootstrap() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 同步、即时落盘的本地存储必须在任何读写的 notifier / AppConfig 之前就绪。
  await LocalStore.init();
  // 最外层加载 API 配置：登录依赖 baseUrl，必须在任何请求（含登录）之前。
  await AppConfig.load();
  final handler = await initAudioService();
  // 配置音频会话类别并接管系统打断（来电/其他 App 抢焦点）：否则 iOS 后台
  // 播放无保障、打断后播放状态易错乱。须在 AudioService.init 之后调用。
  await handler.configureSession();
  // Android 13+ 通知权限：被拒后媒体通知不可见，前台服务在 OPPO 上更易被
  // 冻结。启动即请求一次；回前台再检查并给引导（见 QueueSnapshotStore）。
  unawaited(NotificationPermission.requestIfNeeded());
  final api = NcmApi();
  final auth = AuthRepository(api);
  // 自管 ProviderContainer（配合 UncontrolledProviderScope）：
  // - overrides 只放长生命周期对象（handler/api/auth 单例）；
  // - playbackSettings 不 override——urlResolver 每次解析音源时经 container
  //   现读 provider，天然拿到「当前」实例。此前直接持有 notifier 实例，而
  //   设置页 ref.invalidate(playbackSettingsProvider)（保存/恢复 API 地址的
  //   刷新页面 hack）与热重载都会 dispose 并重建该实例，导致共享实例被
  //   dispose 后继续使用，抛 Bad state 并让后续播放全部静默失败。
  final container = ProviderContainer(overrides: [
    audioHandlerProvider.overrideWithValue(handler),
    apiProvider.overrideWithValue(api),
    authRepositoryProvider.overrideWithValue(auth),
  ]);
  // 音源解析交给 handler（队列自动切歌时使用），handler 不直接依赖 HTTP 层。
  // 档位在闭包内现读 playbackSettings：设置页改音质后下一次解析立即生效。
  // 注意 StateNotifierProvider.read 返回 state，取 notifier 需再 .notifier。
  // 已下载歌曲优先直读本地缓存文件（下载时同步落的应用内缓存），
  // 不再请求网络音源接口；未下载 / 缓存丢失（登记已自愈撤销）/ Web 才走网络。
  handler.urlResolver = (id) async {
    // 0) 本地歌单（「本地」页签）导入的音频文件：按歌曲 id 匹配直接
    //    返回 file:// 路径，不经缓存登记、不走网络音源接口。
    for (final pl in container.read(localPlaylistsProvider)) {
      for (final s in pl.songs) {
        final u = s.url;
        if (s.id == id && u != null && u.startsWith('file:')) return u;
      }
    }
    // 1) 显式下载的歌曲：直读本地缓存文件（下载时同步落的应用内缓存）。
    final local =
        container.read(downloadRegistryProvider.notifier).resolveLocalPath(id);
    if (local != null) return Uri.file(local).toString();
    // 2) 透明播放缓存：最近播放过的歌，冷启断点续播直接本地加载、跳过缓冲
    //    与直链过期——无论间隔多久重新打开都能秒续播。
    final pb =
        container.read(playbackCacheProvider.notifier).resolvePlaybackPath(id);
    if (pb != null) return Uri.file(pb).toString();
    // 3) 否则请求网络音源（含解灰兜底）；未下载 / 缓存丢失 / Web 才走此路。
    return api.songUrl(id,
        level: container
            .read(playbackSettingsProvider.notifier)
            .currentPlayLevel());
  };
  // 透明播放缓存：歌曲音源真正加载成功后后台落盘，供下次冷启秒开。
  // 已缓存 / 已被显式下载的歌曲会自动跳过，不重复落盘、不写系统下载目录。
  handler.onSongLoaded = (song, url) {
    container.read(playbackCacheProvider.notifier).cacheSong(song, url);
  };
  // 断点续听：先把 cookie 恢复到 api（否则恢复装载 VIP 曲会因无登录态失败），
  // 再读 queueSnapshotProvider 触发「上次播放队列 → 暂停态」的启动恢复。
  // AuthNotifier._init 后续会再 init 一次（幂等），此处仅为恢复时序提前就绪。
  await auth.init();
  container.read(queueSnapshotProvider);
  // Android 上冷启动时若还没真正出过声，系统可能仍把蓝牙/耳机媒体键派发给
  // 上一个媒体会话，表现为按播放/上下曲都没反应。短暂播放一段静音，让系统
  // 把媒体键路由到本 App 的媒体会话；iOS 由后台音频与 MPRemoteCommandCenter
  // 处理，无需也不支持这一步。
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    try {
      await AudioService.androidForceEnableMediaButtons();
    } catch (e) {
      debugPrint('[player] enable android media buttons failed: $e');
    }
  }
  // iOS 实时活动（灵动岛 / 锁屏）：常驻监听播放状态；非 iOS 平台自动 no-op。
  container.read(liveActivityControllerProvider);
  // 收听统计：启动即常驻（每秒累计 + 定时落盘），不依赖用户是否进过统计页。
  container.read(listenStatsProvider);
  runApp(UncontrolledProviderScope(
    container: container,
    child: const MyApp(),
  ));
  // 冷启动自动播放（设置 → 播放开关 / 桌面快捷方式）：放到首帧之后再决定，
  // 一是 AppShell 已订阅提示通道、失败提示不会丢，二是给队列恢复留出准备
  // 时间，避免与 restoreQueue 的音源装载抢跑。
  unawaited(Future<void>.delayed(const Duration(milliseconds: 600))
      .then((_) => _autoPlayAfterLaunch(container, api, auth)));
}

/// 冷启动自动播放入口：快捷方式优先，其次看设置开关。
///
/// 口径：断点在有效期内 → 续播；否则播今日推荐（未登录/失败降级公开歌单）。
/// 快捷方式（「播放今日推荐」）是用户显式点击，绕开开关且强制播推荐。
Future<void> _autoPlayAfterLaunch(
  ProviderContainer container,
  NcmApi api,
  AuthRepository auth,
) async {
  // App 已在运行时再次点击快捷方式（onNewIntent）。
  LaunchAction.listen((action) {
    if (action == LaunchAction.playDaily) {
      unawaited(_playRecommendNow(container, api, auth));
    }
  });
  final action = await LaunchAction.consume();
  if (action == LaunchAction.playDaily) {
    await _playRecommendNow(container, api, auth);
    return;
  }
  if (!container.read(playbackSettingsProvider).autoPlayOnLaunch) return;
  final result = await autoPlayOnLaunch(
    handler: container.read(audioHandlerProvider),
    api: api,
    authenticated: auth.isLoggedIn,
    enabled: true,
    resumeAvailable: hasResumableQueueSnapshot(kAutoPlayResumeWindow),
  );
  _handleAutoPlayResult(container, result);
}

/// 快捷方式动作：无视开关，直接起播今日推荐。
Future<void> _playRecommendNow(
  ProviderContainer container,
  NcmApi api,
  AuthRepository auth,
) async {
  final result = await autoPlayOnLaunch(
    handler: container.read(audioHandlerProvider),
    api: api,
    authenticated: auth.isLoggedIn,
    enabled: true,
    resumeAvailable: false,
    forceRecommend: true,
  );
  _handleAutoPlayResult(container, result);
}

/// 自动播放收尾：起播今日推荐则亮出 5 秒「停止」轻条；失败给一条轻提示。
void _handleAutoPlayResult(
  ProviderContainer container,
  LaunchAutoPlayResult result,
) {
  if (result == LaunchAutoPlayResult.recommend) {
    container.read(launchAutoPlayBarProvider.notifier).state = true;
    Timer(const Duration(seconds: 5), () {
      container.read(launchAutoPlayBarProvider.notifier).state = false;
    });
  } else if (result == LaunchAutoPlayResult.failed) {
    container.read(audioHandlerProvider).notifyUser('今日推荐暂时拉不到，请检查网络或稍后重试');
  }
}

void main() {
  // 全局兜底：release 包里任何漏网的未捕获异步异常（插件回调、stream
  // 错误等）不再直接杀死进程，仅记录日志。播放错误已在 audio handler
  // 的 stream onError 与切歌容错层处理，这里是最后一道防线。
  runZonedGuarded(() {
    _bootstrap().catchError((Object e, StackTrace st) {
      debugPrint('bootstrap failed: $e\n$st');
    });
  }, (Object e, StackTrace st) {
    debugPrint('uncaught zone error: $e\n$st');
  });
}
