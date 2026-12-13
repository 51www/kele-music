import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/errors.dart';
import '../../core/constants.dart';
import '../../core/local_store.dart';
import '../../core/styles.dart';
import '../../core/widgets.dart';
import '../../data/models.dart';
import '../../providers.dart';
import '../player/play_utils.dart' as play;

/// 上次命中的雷达歌单缓存：两个接口都刷不到时回退使用，保证「私人雷达」
/// 在「推荐歌单」头卡位「刷不出也不消失」（跨发现页重建仍有效，应用内常驻）。
/// 同时持久化到 LocalStore，应用重启后首进也能显示（见 _loadRadarCache）。
Playlist? _radarCache;

/// LocalStore 中雷达歌单缓存键。
const String kRadarCacheKey = 'radar_playlist_cache';

/// LocalStore 中发现页整页数据缓存键（A 方案：缓存优先 + 后台刷新）。
const String kDiscoverCacheKey = 'discover_page_cache';

class DiscoverScreen extends ConsumerStatefulWidget {
  const DiscoverScreen({super.key});
  @override
  ConsumerState<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends ConsumerState<DiscoverScreen> {
  List<Playlist> _playlists = [];
  List<Ranking> _rankings = [];
  List<Song> _newSongs = [];
  bool _loading = true;
  bool _busyHero = false;

  /// 首屏是否已由本地缓存立即渲染（A 方案）。true 时即使接口在飞也不显示全屏转圈。
  bool _hasCache = false;

  /// /personalized 与 /recommend/resource 的原始返回，供雷达推导复用。
  List<Playlist> _rawPlaylists = [];
  List<Playlist> _recommendRaw = [];

  /// 固定钉在「推荐歌单」最前的「私人雷达」歌单（每接口挑一条，未命中为
  /// null 时回退 [_radarCache]），未登录不展示。
  Playlist? _pinnedRadar;

  String? _error;

  /// 并发去重：登录态变化可能连触多次 _load，只保留最后一次的写入。
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _loadRadarCache();
    _loadFromCache();
    _load();
  }

  /// A 方案：启动先用本地缓存同步渲染整页，后台再刷新。免费服务器慢时，
  /// 用户看到的是「立刻出内容」而非「全屏转圈」。
  void _loadFromCache() {
    final raw = LocalStore.instance.getString(kDiscoverCacheKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      List<Playlist> pls(dynamic v) => (v as List? ?? [])
          .whereType<Map<String, dynamic>>()
          .map(Playlist.fromJson)
          .toList();
      List<Ranking> rks(dynamic v) => (v as List? ?? [])
          .whereType<Map<String, dynamic>>()
          .map(Ranking.fromJson)
          .toList();
      List<Song> sgs(dynamic v) => (v as List? ?? [])
          .whereType<Map<String, dynamic>>()
          .map(Song.fromJson)
          .toList();
      final cachedPlaylists = pls(m['playlists']);
      final cachedRankings = rks(m['rankings']);
      final cachedNewSongs = sgs(m['newSongs']);
      if (cachedPlaylists.isEmpty &&
          cachedRankings.isEmpty &&
          cachedNewSongs.isEmpty) {
        return;
      }
      // 缓存里存的是「已推导」的展示列表，这里同时回填原始字段，
      // 供接口刷新时 _settleRadar 重新挑雷达。
      // 注意：本方法在 initState 里首帧前调用，直接赋值即可，不能 setState。
      _playlists = cachedPlaylists;
      _rankings = cachedRankings;
      _newSongs = cachedNewSongs;
      _rawPlaylists = cachedPlaylists;
      _hasCache = true;
      _loading = false; // 缓存已能撑起首屏，不再要全屏转圈
      _error = null;
      // _pinnedRadar 只在 _settleRadar（本轮加载收尾）里赋值，断网/
      // 接口失败时不会执行——缓存首屏先用持久化的雷达兜底，否则
      // _loadRadarCache 宣称的「重启后首进也能显示」就不成立。
      _pinnedRadar = _radarCache;
    } catch (_) {
      // 数据损坏：忽略，走全屏加载。
    }
  }

  /// A 方案：每次成功刷新后把整页数据写回缓存，供下次启动秒开。
  void _persistCache() {
    try {
      LocalStore.instance.setString(
          kDiscoverCacheKey,
          jsonEncode({
            'ts': DateTime.now().millisecondsSinceEpoch,
            'playlists': _playlists.map((e) => e.toJson()).toList(),
            'rankings': _rankings.map((e) => e.toJson()).toList(),
            'newSongs': _newSongs.map((e) => e.toJson()).toList(),
          }));
    } catch (_) {
      // 缓存失败不影响本次会话。
    }
  }

  /// 启动即从 LocalStore 读回上次持久化的雷达歌单，保证首进（含重启后）
  /// 即使接口没返回也能显示，不依赖当次接口命中。
  void _loadRadarCache() {
    final raw = LocalStore.instance.getString(kRadarCacheKey);
    if (raw == null) return;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      _radarCache = Playlist(
        id: m['id'] as int,
        name: m['name'] as String? ?? '私人雷达',
        coverImgUrl: m['cover'] as String? ?? '',
        trackCount: m['trackCount'] as int? ?? 0,
        playCount: m['playCount'] as int? ?? 0,
      );
    } catch (_) {
      // 数据损坏：忽略，相当于无缓存。
    }
  }

  /// C 方案：把「推荐歌单推导」从 _load 里抽出，供接口刷新与缓存渲染共用
  /// （纯推导，不发请求）。「私人雷达」等雷达类歌单从列表里剔除，改以固定
  /// 头卡钉在「推荐歌单」最前（每日推荐之后）——原「个人专属」栏目已并入
  /// 本栏目：推荐歌单 = /personalized 去掉雷达类歌单（栏目已合并，重复来源
  /// 消失）。注意这里只更新列表，**不动雷达头卡**：雷达统一由 [_settleRadar]
  /// 在本轮加载收尾时一次性钉定，避免中途先钉 A 再换成 B 的闪现。
  void _applyPlaylists(List<Playlist> rawPlaylists) {
    final radarFree =
        rawPlaylists.where((p) => !p.name.contains('雷达')).toList();
    final playlists = radarFree.isNotEmpty ? radarFree : rawPlaylists;
    setState(() {
      _playlists = playlists;
    });
  }

  /// 雷达头卡的一次性收口：每轮加载只在本方法里钉定一次。优先级为
  /// /recommend/resource 的真实项 > /personalized 里的雷达项 > 上次持久化
  /// 的雷达（[_radarCache]），保证「刷不出也不消失」。此前列表推导与雷达
  /// 钉选耦合在 _derivePlaylists 里，/personalized 先回、/recommend/resource
  /// 后回会各 setState 一次，头卡先显示 A 再跳成 B（闪现/跳动）——现在
  /// /personalized 只刷列表，雷达等推荐接口尘埃落定后一次写定。
  void _settleRadar() {
    Playlist? radar;
    for (final p in _recommendRaw) {
      if (p.name.contains('雷达')) {
        radar = p;
        break;
      }
    }
    if (radar == null) {
      for (final p in _rawPlaylists) {
        if (p.name.contains('雷达')) {
          radar = p;
          break;
        }
      }
    }
    // 命中则刷新缓存（内存 + 本地持久化）。/recommend/resource 可能返回
    // 多条雷达类歌单（同名不同 id），只钉一张。
    if (radar != null) {
      _radarCache = radar;
      LocalStore.instance.setString(
          kRadarCacheKey,
          jsonEncode({
            'id': radar.id,
            'name': radar.name,
            'cover': radar.coverImgUrl,
            'trackCount': radar.trackCount,
            'playCount': radar.playCount,
          }));
    }
    setState(() {
      _pinnedRadar = radar ?? _radarCache;
    });
  }

  /// 发现页加载。三个内容接口（歌单/排行榜/新歌）用 Future.wait 并行拉，
  /// 但每一路各自容错，谁先回来谁先渲染（C 方案）；每日推荐歌单接口单独拉
  /// （供雷达头卡挑选），失败不影响其它板块。[bustCache] 为 true 时穿透边缘缓存（下拉刷新用）。
  Future<void> _load({bool bustCache = false}) async {
    final seq = ++_loadSeq;
    final api = ref.read(apiProvider);
    final loggedIn =
        ref.read(authStateProvider).status == AuthStatus.authenticated;
    // 每轮加载从干净的推荐原始数据开始，避免上一轮（或上一会话）残留的
    // _recommendRaw 在本轮推荐接口失败时被误当成本轮结果参与雷达挑选。
    _recommendRaw = [];
    // 只有在完全没有缓存可展示时才上全屏转圈；有缓存则后台静默刷新。
    if (!_hasCache) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    // C 方案：三个接口并行，逐个容错。谁先到谁先 setState，不互相拖累。
    // 同时统计失败路数，供收尾判定「无缓存 + 三路全失败」的整页错误态。
    var failed = 0;
    Future<void> guard<T>(Future<T> fut, void Function(T) onOk) async {
      try {
        final v = await fut;
        if (!mounted || seq != _loadSeq) return;
        onOk(v);
      } catch (_) {
        // 单板块失败：保留缓存/占位，不上升为整页错误。
        failed++;
      }
    }

    await Future.wait([
      guard(api.personalizedPlaylists(bustCache: bustCache), (v) {
        _rawPlaylists = v;
        // 只刷列表；雷达头卡等 /recommend/resource 收尾后由 _settleRadar
        // 一次性钉定（否则两接口先后落地会让头卡先 A 后 B 闪现）。
        _applyPlaylists(v);
        _maybeFinishLoading();
      }),
      guard(api.rankings(bustCache: bustCache), (v) {
        if (!mounted) return;
        setState(() => _rankings = v);
        _maybeFinishLoading();
      }),
      guard(api.newSongs(bustCache: bustCache), (v) {
        if (!mounted) return;
        setState(() => _newSongs = v);
        _maybeFinishLoading();
      }),
    ]);

    // 每日推荐歌单接口（需登录）：现供「私人雷达」头卡挑选（优先真实项）。
    // 游客态跳过，避免 301 触发统一登出；失败容错（此时雷达回退
    // /personalized 里的雷达项，再回退上次持久化的雷达，见 _settleRadar）。
    if (!mounted || seq != _loadSeq) return;
    if (loggedIn) {
      try {
        final recommend = await api.recommendPlaylists(bustCache: bustCache);
        if (!mounted || seq != _loadSeq) return;
        _recommendRaw = recommend;
      } catch (_) {
        // 雷达挑选失败不影响其它板块（C 方案）。
      }
    }
    // 无论推荐接口成功与否，本轮加载在此收口一次雷达头卡（唯一写入点）。
    if (!mounted || seq != _loadSeq) return;
    _settleRadar();

    if (!mounted || seq != _loadSeq) return;
    setState(() {
      // 无缓存且三个内容接口全部失败 → 整页错误态，落到 build 里的
      // 「重试」按钮（该分支此前不可达，见 _error 声明处注释）；
      // 任一成功则清掉可能残留的错误态；有缓存时静默保留缓存内容。
      _error = (failed >= 3 && !_hasCache)
          ? '内容加载失败，请检查网络后重试'
          : null;
    });
    // 兜底收尾：结束全屏转圈（有缓存时 _loading 已是 false，此调用无副作用）。
    _maybeFinishLoading();
    // 整页错误态（无数据可存）不回写缓存，避免把失败结果当快照留到下次启动。
    if (_error == null) _persistCache();
  }

  /// C 方案：三个内容板块都已尝试过（成功或失败）且已结束全屏加载时收尾。
  void _maybeFinishLoading() {
    if (!mounted) return;
    if (_loading) setState(() => _loading = false);
  }

  /// Hero 大卡 CTA：立即跳播放页，歌单详情拉取与起播在后台完成。
  Future<void> _playPlaylist(Playlist p) async {
    if (_busyHero) return;
    setState(() => _busyHero = true);
    ref.read(playStartErrorProvider.notifier).state = null;
    context.push('/now-playing');
    try {
      final detail = await ref.read(apiProvider).playlistDetail(p.id);
      if (detail.tracks.isEmpty) {
        // 空歌单提前短路：不让 playQueue 清掉现有队列后无歌可播。
        throw const ApiException(null, '歌单暂无可播放的歌曲');
      }
      await play.playQueue(ref, detail.tracks, 0);
    } catch (e) {
      final msg = e is ApiException ? e.userMessage : '加载失败，请稍后重试';
      if (mounted) {
        // 详情先于起播失败时播放页尚无任何曲目：注入错误态，让占位页
        // 展示失败原因与「返回」出口，而不是永远转在「正在准备播放…」。
        ref.read(playStartErrorProvider.notifier).state = msg;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(msg),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 2)));
      }
    }
    if (mounted) setState(() => _busyHero = false);
  }

  @override
  Widget build(BuildContext context) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    final sp = AppSpacing.of(context);
    // 登录态变化时重新加载：登录 → 头卡即时出现；
    // 登出（含停留本页时 cookie 过期被 301 统一登出，页面不会重建）
    // → 立即隐藏板块并清掉登录态专属缓存，避免向已登出用户残留展示
    // 个人推荐数据、点「每日推荐」必触发 301。
    ref.listen<AuthState>(authStateProvider, (prev, next) {
      final was = prev?.status;
      final now = next.status;
      if (now == AuthStatus.authenticated &&
          was != AuthStatus.authenticated) {
        _load();
      } else if (now == AuthStatus.unauthenticated &&
          was == AuthStatus.authenticated) {
        // 头卡（每日推荐 / 私人雷达）由实时登录态决定（见
        // _buildPlaylistsSection），这里只清登录态专属数据缓存，
        // 避免已登出用户回滚时短暂看到推荐内容。
        setState(() {
          _recommendRaw = [];
          _pinnedRadar = null;
        });
        _load();
      }
    });
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Container(
        decoration: BoxDecoration(gradient: style.backgroundGradient),
        child: SafeArea(
          bottom: false,
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: style.textSecondary)),
                          SizedBox(height: sp.block),
                          OutlinedButton.icon(
                            onPressed: _load,
                            icon:
                                Icon(Icons.refresh_outlined, color: style.textSecondary),
                            label: Text('重试',
                                style: TextStyle(color: style.textSecondary)),
                          ),
                        ],
                      ),
                    )
                  : RefreshIndicator(
                      // 下拉刷新 = 用户主动要最新：穿透边缘缓存（bustCache）。
                      onRefresh: () => _load(bustCache: true),
                      child: AppContentColumn(
                        child: ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: sp.listPadding,
                          children: [
                            _buildHeader(style),
                            // 每个板块自带上边距（AppSection 承担），因此板块缺席
                            // （游客态 / 空数据）时不会残留空档，相邻留白恒定。
                            _buildHero(style),
                            _buildQuickDualCards(style),
                            _buildPlaylistsSection(style),
                            _buildNewSongsSection(style),
                            _buildRankingsSection(style),
                          ],
                        ),
                      ),
                    ),
        ),
      ),
    );
  }

  /// 问候头：按时段问候 + 日期，右侧搜索入口。
  Widget _buildHeader(AppStyle style) {
    final now = DateTime.now();
    final greeting = now.hour < 5
        ? '夜深了'
        : now.hour < 11
            ? '早上好'
            : now.hour < 13
                ? '中午好'
                : now.hour < 18
                    ? '下午好'
                    : '晚上好';
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final date = '${now.month}月${now.day}日 ${weekdays[now.weekday - 1]}';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(greeting,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: style.textPrimary,
                      fontSize: 30,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -1)),
              const SizedBox(height: AppSpacing.micro),
              Text(date,
                  style: TextStyle(
                      color: style.textSecondary,
                      fontSize: 13,
                      letterSpacing: 1)),
            ],
          ),
        ),
        // 搜索页在导航项移除后的唯一入口：保留此按钮，勿随导航一起删除。
        GestureDetector(
          onTap: () => context.go('/search'),
          behavior: HitTestBehavior.opaque,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: style.surface,
              border: Border.all(color: style.surfaceBorder, width: 0.5),
              boxShadow: AMTokens.glassShadows(Theme.of(context).brightness),
            ),
            alignment: Alignment.center,
            child: Icon(Icons.search_outlined, color: style.textPrimary, size: 22),
          ),
        ),
      ],
    );
  }

  /// Hero 大卡（签名元素）：今日推荐歌单封面作背景，压暗渐变 + 信息层 + 播放 CTA。
  /// 高度随断点放大，宽屏下信息层不至于被压扁。
  Widget _buildHero(AppStyle style) {
    if (_playlists.isEmpty) return const SizedBox.shrink();
    final sp = AppSpacing.of(context);
    final p = _playlists.first;
    final double height = sp.isCompact ? 220 : (sp.isMedium ? 280 : 320);
    return AppSection(
      child: GestureDetector(
        onTap: () => p.id == kDailyRecommendId
            ? context.push('/daily-recommend')
            : context.push('/playlist/${p.id}'),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AMTokens.radiusHero),
          child: SizedBox(
            height: height,
            child: Stack(
              fit: StackFit.expand,
              children: [
                SafeNetworkImage(url: p.coverImgUrl, fit: BoxFit.cover),
                // 仅底部 40% 轻压暗，保证白色标题可读（不做全图重压暗）。
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [0.6, 1.0],
                      colors: [Colors.transparent, Color(0x59000000)],
                    ),
                  ),
                ),
                Positioned(
                  left: sp.gutter,
                  right: sp.gutter,
                  bottom: sp.block,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.sm,
                                  vertical: AppSpacing.xxs),
                              decoration: BoxDecoration(
                                color: AMTokens.signal,
                                borderRadius: BorderRadius.circular(
                                    AMTokens.radiusPill),
                              ),
                              child: const Text(
                                '编辑精选',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600),
                              ),
                            ),
                            SizedBox(height: sp.inline),
                            Text(p.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 28,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.8)),
                            const SizedBox(height: AppSpacing.xxs),
                            Text('${p.trackCount} 首',
                                style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.75),
                                    fontSize: 12)),
                          ],
                        ),
                      ),
                      SizedBox(width: sp.block),
                      GestureDetector(
                        onTap: _busyHero ? null : () => _playPlaylist(p),
                        child: Container(
                          width: 48,
                          height: 48,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: AMTokens.signal,
                          ),
                          alignment: Alignment.center,
                          child: _busyHero
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: Colors.white))
                              : const Icon(Icons.play_arrow,
                                  color: Colors.white, size: 26),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 推荐歌单：/personalized 常规横条依次向下。Hero 大图取的是列表第一条，
  /// 这里把它排除，避免重复；每日推荐 / 私人雷达见上方双封面快捷卡。
  Widget _buildPlaylistsSection(AppStyle style) {
    final sp = AppSpacing.of(context);
    // 只要接口有数据板块就在：标题右侧「更多」是进入 /all-playlists 的唯一
    // 入口，不能因去重裁剪后列表为空而一起消失（历史上踩过这个坑）。
    if (_playlists.isEmpty) return const SizedBox.shrink();
    final heroId = _playlists.first.id;
    final rest = _playlists
        .where((p) => p.id != heroId)
        .take(8)
        .toList();
    return AppSection(
      title: '推荐歌单',
      action: TextButton(
        onPressed: () => context.push('/all-playlists'),
        style: _sectionActionStyle(style),
        child: const Text('更多'),
      ),
      child: Column(
        children: [
          for (var i = 0; i < rest.length; i++)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : sp.inline),
              child: _playlistRow(style, rest[i]),
            ),
        ],
      ),
    );
  }

  /// 板块标题右侧「更多」动作按钮：紧凑压进行高内，不撑高标题行。
  ButtonStyle _sectionActionStyle(AppStyle style) => TextButton.styleFrom(
        foregroundColor: style.accent,
        minimumSize: const Size(0, 24),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
      );

  /// 每日推荐 / 私人雷达：推荐歌单上方一行两个扁矮固定入口卡。
  /// 封面为固定渐变（不重新拉取），标题由代码叠上去，避免方形封面被
  /// 横向裁剪后文字看不全。
  Widget _buildQuickDualCards(AppStyle style) {
    final authed =
        ref.watch(authStateProvider).status == AuthStatus.authenticated;
    if (!authed) return const SizedBox.shrink();
    final sp = AppSpacing.of(context);
    final radar = _pinnedRadar;

    final children = <Widget>[
      Expanded(
        child: _quickCoverCard(
          style: style,
          variant: 'daily',
          title: '每日推荐',
          onTap: () => context.push('/daily-recommend'),
        ),
      ),
      if (radar != null) ...[
        SizedBox(width: sp.inline),
        Expanded(
          child: _quickCoverCard(
            style: style,
            variant: 'radar',
            title: '私人雷达',
            onTap: () => context.push('/playlist/${radar.id}'),
          ),
        ),
      ],
    ];
    return AppSection(child: Row(children: children));
  }

  /// 快捷封面卡：扁矮横向（高度固定），固定渐变背景 + 居中白色标题。
  Widget _quickCoverCard({
    required AppStyle style,
    required String variant,
    required String title,
    required VoidCallback onTap,
  }) {
    final deep = Color.lerp(style.accent, Colors.black, 0.38)!;
    final colors = variant == 'daily'
        ? [style.accent, deep]
        : const [Color(0xFF465258), Color(0xFF243033)];
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        height: 88,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AMTokens.radiusArt),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: colors,
              ),
            ),
            child: Center(
              child: ShaderMask(
                blendMode: BlendMode.srcIn,
                shaderCallback: (bounds) => LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: variant == 'daily'
                      ? [Colors.white, const Color(0xFFB7ECE5)]
                      : [Colors.white, const Color(0xFFB8C3C6)],
                ).createShader(bounds),
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.5,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 推荐歌单纵向玻璃横条：封面 + 歌名/副行 + 右侧播放次数。
  Widget _playlistRow(AppStyle style, Playlist p) {
    final sp = AppSpacing.of(context);
    final isDaily = p.id == kDailyRecommendId;
    return GlassPanel(
      padding: EdgeInsets.all(sp.inline),
      child: InkWell(
        borderRadius: BorderRadius.circular(style.uiRadius),
        onTap: () => isDaily
            ? context.push('/daily-recommend')
            : context.push('/playlist/${p.id}'),
        child: Row(
          children: [
            _playlistCover(style, p, isDaily),
            SizedBox(width: sp.inline),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: style.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w600)),
                  SizedBox(height: AppSpacing.xxs),
                  Text(isDaily ? '每日更新 · 专属好歌' : '${p.trackCount} 首',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: style.textSecondary, fontSize: 12)),
                ],
              ),
            ),
            if (p.playCount > 0) ...[
              SizedBox(width: AppSpacing.md),
              Text(fmtCount(p.playCount),
                  style:
                      TextStyle(color: style.textSecondary, fontSize: 13)),
            ],
            SizedBox(width: AppSpacing.md),
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: style.surface,
                border: Border.all(color: style.surfaceBorder, width: 0.5),
              ),
              child: Icon(Icons.play_arrow,
                  size: 18, color: style.textPrimary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _playlistCover(AppStyle style, Playlist p, bool isDaily) {
    if (isDaily) {
      final deep = Color.lerp(style.accent, Colors.black, 0.42)!;
      return Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AMTokens.radiusArt),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [style.accent, deep],
          ),
        ),
        alignment: Alignment.center,
        child: const Text('每日\n推荐',
            textAlign: TextAlign.center,
            style: TextStyle(
                color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800, height: 1.1)),
      );
    }
    return CoverImage(
        url: p.coverImgUrl,
        size: 56,
        radius: BorderRadius.circular(AMTokens.radiusArt));
  }

  /// 热门歌曲：单一玻璃卡内纵向歌曲行，序号 + 封面 + 歌名 + 歌手 + 收藏爱心，条目细分隔。
  Widget _buildNewSongsSection(AppStyle style) {
    if (_newSongs.isEmpty) return const SizedBox.shrink();
    final sp = AppSpacing.of(context);
    final liked = ref.watch(likedSongsProvider);
    final shown = _newSongs.take(6).toList();
    return AppSection(
      title: '热门歌曲',
      child: GlassPanel(
        padding: EdgeInsets.symmetric(
            horizontal: sp.inline, vertical: AppSpacing.xxs),
        child: Column(
          children: [
            for (var i = 0; i < shown.length; i++) ...[
              SongTile(
                song: shown[i],
                index: i + 1,
                showCover: true,
                onTap: () =>
                    play.playAndOpen(ref, context, [shown[i]], 0),
                trailing: IconButton(
                  onPressed: () => ref
                      .read(likedSongsProvider.notifier)
                      .toggle(shown[i]),
                  icon: Icon(
                    liked.songs.any((s) => s.id == shown[i].id)
                        ? Icons.favorite
                        : Icons.favorite_border,
                    color: liked.songs.any((s) => s.id == shown[i].id)
                        ? style.accent
                        : style.textSecondary,
                    size: 20,
                  ),
                ),
              ),
              if (i != shown.length - 1)
                Padding(
                  padding: const EdgeInsets.only(left: 26 + 8 + 48 + 8),
                  child: Container(
                    height: 0.5,
                    color: style.surfaceBorder.withValues(alpha: 0.6),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  /// 排行榜：小封面卡网格，一行 3 个（窄屏），封面下方标题 + 更新周期。
  Widget _buildRankingsSection(AppStyle style) {
    if (_rankings.isEmpty) return const SizedBox.shrink();
    final sp = AppSpacing.of(context);
    const cols = 3;
    final shown = _rankings.take(9).toList();
    return AppSection(
      title: '排行榜',
      child: LayoutBuilder(
        builder: (context, cons) {
          final cardW = (cons.maxWidth - sp.inline * (cols - 1)) / cols;
          return Wrap(
            spacing: sp.inline,
            runSpacing: sp.block,
            children: [
              for (final r in shown) _rankCard(style, r, cardW),
            ],
          );
        },
      ),
    );
  }

  Widget _rankCard(AppStyle style, Ranking r, double w) {
    return SizedBox(
      width: w,
      child: InkWell(
        onTap: () => context.push('/playlist/${r.id}'),
        borderRadius: BorderRadius.circular(AMTokens.radiusArt),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(AMTokens.radiusArt),
              child: SafeNetworkImage(
                url: r.coverImgUrl,
                width: w,
                height: w,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(r.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: style.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: AppSpacing.xxs),
            Text(r.updateFrequency,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    TextStyle(color: style.textSecondary, fontSize: 11)),
          ],
        ),
      ),
    );
  }
}
