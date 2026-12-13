import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../features/album/album_detail_screen.dart';
import '../features/auth/login_screen.dart';
import '../features/settings/account_screen.dart';
import '../features/stats/listen_stats_screen.dart';
import '../features/discover/all_playlists_screen.dart';
import '../features/podcast/all_podcasts_screen.dart';
import '../features/podcast/podcast_detail_screen.dart';
import '../features/discover/daily_recommend_screen.dart';
import '../features/discover/discover_screen.dart';
import '../features/history/history_screen.dart';
import '../features/library/library_screen.dart';
import '../features/library/liked_songs_detail_screen.dart';
import '../features/library/user_playlist_detail_screen.dart';
import '../features/local/local_playlist_detail_screen.dart';
import '../features/playlist/playlist_detail_screen.dart';
import '../features/player/app_shell.dart';
import '../features/player/now_playing.dart';
import '../features/player/queue_screen.dart';
import '../features/profile/profile_screen.dart';
import '../features/profile/download_manager_screen.dart';
import '../features/search/search_screen.dart';
import '../features/settings/settings_screen.dart';
import '../providers.dart';
import '../core/styles.dart';

/// 把 authStateProvider 的变化转成 Listenable，供 GoRouter.refreshListenable 用。
/// 绝不能用 ref.watch(authStateProvider) 来建 GoRouter——那会导致每次登录态
/// 变化都重建整个 router（丢导航栈、旧 context 失效，扫码确认后跳转失灵）。
class _AuthRefreshListenable extends ChangeNotifier {
  _AuthRefreshListenable(Ref ref) {
    ref.listen<AuthState>(authStateProvider, (_, __) => notifyListeners());
    ref.onDispose(dispose);
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  final listenable = _AuthRefreshListenable(ref);
  return GoRouter(
    initialLocation: '/',
    refreshListenable: listenable,
    redirect: (context, state) {
      // 游客模式：未登录可访问全部核心页面（发现/搜索/音乐库/我的），
      // 不再强制跳登录页；登录与否只影响云端数据（创建的歌单/签到/每日推荐）。
      // 初始化中（恢复 cookie + 校验）暂不干预，避免闪烁。
      final status = ref.read(authStateProvider).status;
      if (status == AuthStatus.unknown) return null;
      final onLogin = state.matchedLocation == '/login';
      final loggedIn = status == AuthStatus.authenticated ||
          const bool.fromEnvironment('SKIP_AUTH');
      // 已登录用户误入 /login：回到来处（?next=，账号绑定流程用）或首页。
      // 其余一律放行。
      if (loggedIn && onLogin) return state.uri.queryParameters['next'] ?? '/';
      return null;
    },
    routes: [
      GoRoute(
        path: '/login',
        builder: (c, s) => LoginScreen(next: s.uri.queryParameters['next']),
      ),
      ShellRoute(
        builder: (c, s, child) =>
            AppShell(child: child, location: s.matchedLocation),
        routes: [
          GoRoute(path: '/', builder: (c, s) => const DiscoverScreen()),
          GoRoute(path: '/search', builder: (c, s) => const SearchScreen()),
          GoRoute(
            path: '/playlist/:id',
            builder: (c, s) =>
                PlaylistDetailScreen(id: s.pathParameters['id'] ?? ''),
          ),
          GoRoute(
            path: '/all-playlists',
            builder: (c, s) => const AllPlaylistsScreen(),
          ),
          GoRoute(
            path: '/all-podcasts',
            builder: (c, s) => const AllPodcastsScreen(),
          ),
          GoRoute(
            path: '/podcast/:id',
            builder: (c, s) =>
                PodcastDetailScreen(id: s.pathParameters['id'] ?? ''),
          ),
          GoRoute(
            path: '/daily-recommend',
            builder: (c, s) => const DailyRecommendScreen(),
          ),
          GoRoute(path: '/library', builder: (c, s) => const LibraryScreen()),
          GoRoute(
            path: '/liked-songs',
            builder: (c, s) => const LikedSongsDetailScreen(),
          ),
          GoRoute(
            path: '/user-playlist/:id',
            builder: (c, s) =>
                UserPlaylistDetailScreen(id: s.pathParameters['id'] ?? ''),
          ),
          GoRoute(
            path: '/local-playlist/:id',
            builder: (c, s) =>
                LocalPlaylistDetailScreen(id: s.pathParameters['id'] ?? ''),
          ),
          GoRoute(path: '/profile', builder: (c, s) => const ProfileScreen()),
          GoRoute(
              path: '/downloads',
              builder: (c, s) => const DownloadManagerScreen()),
          GoRoute(path: '/history', builder: (c, s) => const HistoryScreen()),
          GoRoute(
              path: '/listen-stats',
              builder: (c, s) => const ListenStatsScreen()),
          GoRoute(path: '/settings', builder: (c, s) => const SettingsScreen()),
          GoRoute(
              path: '/settings/account',
              builder: (c, s) => const AccountScreen()),
        ],
      ),
      // 专辑页与播放页同为 Shell 外顶层路由：播放页（Shell 外）push 一个
      // Shell 内子路由会让 AppShell 内容区渲染为空（已实测），故不放进
      // ShellRoute。push 进来后 pop 可回到播放页，专辑页自带 Scaffold 与返回。
      GoRoute(
        path: '/album/:id',
        builder: (c, s) => AlbumDetailScreen(id: s.pathParameters['id'] ?? ''),
      ),
      GoRoute(
        path: '/now-playing',
        pageBuilder: (c, s) =>
            _amSheetPage(key: s.pageKey, child: const NowPlayingScreen()),
      ),
      GoRoute(
        path: '/queue',
        pageBuilder: (c, s) =>
            _amSheetPage(key: s.pageKey, child: const QueueScreen()),
      ),
    ],
  );
});

/// 全屏页转场：从底部展开 + 淡入 + 轻微放大；系统减少动态效果时瞬时完成。
/// 只改变页面呈现，不改路径、参数、目标页面与任何导航行为。
CustomTransitionPage<T> _amSheetPage<T>({
  required LocalKey key,
  required Widget child,
}) {
  final reduce =
      PlatformDispatcher.instance.accessibilityFeatures.disableAnimations;
  return CustomTransitionPage<T>(
    key: key,
    child: child,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: reduce ? Offset.zero : const Offset(0, 0.12),
            end: Offset.zero,
          ).animate(curved),
          child: ScaleTransition(
            scale: Tween<double>(
              begin: reduce ? 1.0 : 0.96,
              end: 1.0,
            ).animate(curved),
            child: child,
          ),
        ),
      );
    },
    transitionDuration: reduce
        ? Duration.zero
        : const Duration(milliseconds: AMTokens.motionPage),
    reverseTransitionDuration:
        reduce ? Duration.zero : const Duration(milliseconds: 260),
  );
}
