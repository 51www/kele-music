import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/errors.dart';
import '../../core/styles.dart';
import '../../core/widgets.dart';
import '../../data/models.dart';
import '../../providers.dart';
import '../player/play_utils.dart' as play;
import '../player/song_actions.dart';

/// 搜索结果分类：单曲 / 歌单 / 播客（共用 /cloudsearch，仅 type 不同）。
enum _SearchKind { songs, playlists, podcasts }

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});
  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  _SearchKind _kind = _SearchKind.songs;
  List<Song> _songs = [];
  List<Playlist> _playlists = [];
  List<Podcast> _podcasts = [];
  String _query = '';
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _doSearch([String? keyword]) async {
    final kw = (keyword ?? _ctrl.text).trim();
    if (kw.isEmpty) return;
    // 点热词/历史词时回填输入框。
    if (kw != _ctrl.text) _ctrl.text = kw;
    ref.read(searchHistoryProvider.notifier).add(kw);
    await _fetch(kw, reset: true);
  }

  /// 按当前分类拉取结果。[reset] 为新关键词搜索，清空另一分类的旧结果。
  Future<void> _fetch(String kw, {bool reset = false}) async {
    setState(() {
      _loading = true;
      _error = null;
      _query = kw;
      if (reset) {
        _songs = [];
        _playlists = [];
        _podcasts = [];
      }
    });
    try {
      final api = ref.read(apiProvider);
      switch (_kind) {
        case _SearchKind.songs:
          _songs = await api.search(kw);
        case _SearchKind.playlists:
          _playlists = await api.searchPlaylists(kw);
        case _SearchKind.podcasts:
          _podcasts = await api.searchPodcasts(kw);
      }
    } catch (e) {
      _error = e is ApiException ? e.userMessage : e.toString();
    }
    if (mounted) setState(() => _loading = false);
  }

  /// 切换分类：当前关键词已搜过就直接展示，没有该分类结果才补一次请求。
  void _switchKind(_SearchKind kind) {
    if (kind == _kind) return;
    setState(() => _kind = kind);
    final empty = switch (kind) {
      _SearchKind.songs => _songs.isEmpty,
      _SearchKind.playlists => _playlists.isEmpty,
      _SearchKind.podcasts => _podcasts.isEmpty,
    };
    if (empty && _query.isNotEmpty) _fetch(_query);
  }

  void _clearInput() {
    _ctrl.clear();
    setState(() {
      _songs = [];
      _playlists = [];
      _podcasts = [];
      _query = '';
      _error = null;
    });
    _focus.requestFocus();
  }

  Future<void> _onTap(Song s) async {
    // 立即跳播放页，音源解析在后台进行。
    await play.playAndOpen(ref, context, [s], 0);
  }

  @override
  Widget build(BuildContext context) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    final sp = AppSpacing.of(context);
    final history = ref.watch(searchHistoryProvider);
    final hots = ref.watch(hotSearchProvider);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Container(
        decoration: BoxDecoration(gradient: style.backgroundGradient),
        child: SafeArea(
          bottom: false,
          child: AppContentColumn(
            child: Padding(
              padding: sp.pagePadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 返回箭头。
                  Row(
                    children: [
                      IconButton(
                        onPressed: () => context.go('/'),
                        icon: Icon(Icons.chevron_left,
                            color: style.textPrimary, size: 26),
                        tooltip: '返回',
                      ),
                    ],
                  ),
                  // 搜索框。
                  TextField(
                    controller: _ctrl,
                    focusNode: _focus,
                    style: TextStyle(color: style.textPrimary),
                    cursorColor: AMTokens.signal,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _doSearch(),
                    decoration: InputDecoration(
                      hintText: '搜索歌曲 / 歌手 / 专辑',
                      hintStyle: TextStyle(color: style.textSecondary),
                      prefixIcon:
                          Icon(Icons.search_outlined, color: style.textSecondary),
                      suffixIcon: _query.isNotEmpty
                          ? IconButton(
                              icon: Icon(Icons.close,
                                  size: 20, color: style.textSecondary),
                              onPressed: _clearInput,
                            )
                          : null,
                      filled: true,
                      fillColor: style.surface,
                      contentPadding: EdgeInsets.zero,
                      enabledBorder: OutlineInputBorder(
                          borderSide: BorderSide(
                              color: style.surfaceBorder, width: 0.5),
                          borderRadius: BorderRadius.circular(20)),
                      focusedBorder: OutlineInputBorder(
                          borderSide: BorderSide(
                              color: style.surfaceBorder, width: 0.5),
                          borderRadius: BorderRadius.circular(20)),
                    ),
                  ),
                  SizedBox(height: sp.inline),
                  // 分类切换：单曲 / 歌单 / 播客。
                  Row(
                    children: [
                      _kindChip(style, '单曲', _SearchKind.songs),
                      const SizedBox(width: 8),
                      _kindChip(style, '歌单', _SearchKind.playlists),
                      const SizedBox(width: 8),
                      _kindChip(style, '播客', _SearchKind.podcasts),
                    ],
                  ),
                  if (_loading)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: LinearProgressIndicator(
                          minHeight: 2,
                          color: style.accent,
                          backgroundColor: Colors.transparent),
                    ),
                  if (_error != null)
                    Padding(
                        padding: EdgeInsets.all(sp.inline),
                        child: Text(_error!,
                            style: TextStyle(
                                color: Colors.redAccent, fontSize: 13))),
                  Expanded(
                    child: _query.isNotEmpty
                        ? switch (_kind) {
                            _SearchKind.songs => _buildResults(style),
                            _SearchKind.playlists =>
                              _buildPlaylistResults(style),
                            _SearchKind.podcasts =>
                              _buildPodcastResults(style),
                          }
                        : _buildIdle(style, history, hots),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 分类胶囊：选中态紫填充胶囊白字，未选纯灰文字。
  Widget _kindChip(AppStyle style, String label, _SearchKind kind) {
    final selected = _kind == kind;
    return GestureDetector(
      onTap: () => _switchKind(kind),
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        decoration: selected
            ? BoxDecoration(
                color: style.accent,
                borderRadius: BorderRadius.circular(AMTokens.radiusPill),
              )
            : null,
        child: Text(
          label,
          style: TextStyle(
              color: selected ? Colors.white : style.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  /// 未搜索态：两个板块（搜索历史 / 热搜榜）由 [AppSection] 统一带上边距与
  /// 标题↔内容间距，缺席时不会残留空档。
  Widget _buildIdle(
      AppStyle style, List<String> history, AsyncValue<List<String>> hots) {
    final sp = AppSpacing.of(context);
    return ListView(
      // 顶部上边距由各板块自行承担（AppSection），这里只留底部呼吸；
      // 再叠加贴底浮层高度，热搜最后一条不会被标签栏 / 播放条盖住。
      padding: EdgeInsets.only(bottom: sp.section + sp.bottomInset),
      children: [
        if (history.isNotEmpty)
          AppSection(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.history_outlined, size: 16, color: style.textSecondary),
                    SizedBox(width: sp.inline),
                    Text('搜索历史',
                        style: TextStyle(
                            color: style.textSecondary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600)),
                    const Spacer(),
                    GestureDetector(
                      onTap: () =>
                          ref.read(searchHistoryProvider.notifier).clear(),
                      child: Icon(Icons.delete_outline,
                          size: 18, color: style.textSecondary),
                    ),
                  ],
                ),
                SizedBox(height: sp.block),
                Wrap(
                  spacing: sp.inline,
                  runSpacing: sp.inline,
                  children: history
                      .map((kw) => InputChip(
                            label: Text(kw,
                                style: TextStyle(
                                    color: style.textPrimary, fontSize: 12.5)),
                            backgroundColor: style.surface,
                            side: BorderSide(color: style.surfaceBorder),
                            deleteIconColor: style.textSecondary,
                            onPressed: () => _doSearch(kw),
                            onDeleted: () => ref
                                .read(searchHistoryProvider.notifier)
                                .remove(kw),
                          ))
                      .toList(),
                ),
              ],
            ),
          ),
        hots.when(
          loading: () => const SizedBox.shrink(),
          error: (_, __) => const SizedBox.shrink(),
          data: (words) {
            if (words.isEmpty) return const SizedBox.shrink();
            return AppSection(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.local_fire_department_outlined,
                          size: 16, color: style.textSecondary),
                      SizedBox(width: sp.inline),
                      Text('热搜榜',
                          style: TextStyle(
                              color: style.textSecondary,
                              fontSize: 13,
                              fontWeight: FontWeight.w600)),
                    ],
                  ),
                  SizedBox(height: sp.block),
                  Wrap(
                    spacing: sp.inline,
                    runSpacing: sp.inline,
                    children: List.generate(words.length, (i) {
                      final hot = i < 3;
                      return ActionChip(
                        backgroundColor: style.surface,
                        side: BorderSide(color: style.surfaceBorder),
                        onPressed: () => _doSearch(words[i]),
                        label: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 20,
                              height: 20,
                              margin: const EdgeInsets.only(
                                  right: AppSpacing.xxs),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: hot
                                    ? style.accent
                                    : style.surfaceBorder,
                              ),
                              alignment: Alignment.center,
                              child: Text('${i + 1}',
                                  style: TextStyle(
                                      color: hot
                                          ? Colors.white
                                          : style.textSecondary,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700)),
                            ),
                            Text(words[i],
                                style: TextStyle(
                                    color: style.textPrimary, fontSize: 12.5)),
                          ],
                        ),
                      );
                    }),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  /// 单曲搜索结果：序号 + 封面 + 名称/歌手·专辑 + 时长 + ⋮ 操作菜单。
  Widget _buildResults(AppStyle style) {
    if (_songs.isEmpty && !_loading) {
      return EmptyState(
          icon: Icons.search_off, title: '没有找到「$_query」相关单曲', hint: '换个关键词试试');
    }
    return ListView.separated(
      padding: AppSpacing.of(context).scrollPadding,
      itemCount: _songs.length,
      separatorBuilder: (_, __) => Divider(
          color: style.textSecondary.withValues(alpha: 0.12),
          height: 1,
          indent: AppSpacing.micro),
      itemBuilder: (c, i) {
        final s = _songs[i];
        return SongTile(
          song: s,
          index: i + 1,
          showCover: true,
          showAlbum: true,
          durationMs: s.duration,
          onTap: () => _onTap(s),
          trailing: IconButton(
            icon: Icon(Icons.more_vert_outlined, size: 20, color: style.textSecondary),
            tooltip: '更多操作',
            // 拦截点击，避免冒泡触发整行播放。
            onPressed: () => showSongActionsSheet(context, ref, s),
          ),
        );
      },
    );
  }

  /// 歌单搜索结果：封面 + 名称 + 曲目数/播放量，点击进歌单详情。
  Widget _buildPlaylistResults(AppStyle style) {
    if (_playlists.isEmpty && !_loading) {
      return EmptyState(
          icon: Icons.search_off,
          title: '没有找到「$_query」相关歌单',
          hint: '换个关键词试试');
    }
    return ListView.separated(
      padding: AppSpacing.of(context).scrollPadding,
      itemCount: _playlists.length,
      separatorBuilder: (_, __) => Divider(
          color: style.textSecondary.withValues(alpha: 0.12),
          height: 1,
          indent: AppSpacing.micro),
      itemBuilder: (c, i) {
        final p = _playlists[i];
        return ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: AppSpacing.micro),
          leading: CoverImage(
              url: p.coverImgUrl,
              size: 52,
              radius: BorderRadius.circular(style.uiRadius / 2)),
          title: Text(p.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: style.textPrimary)),
          subtitle: Text('${p.trackCount} 首 · ${fmtCount(p.playCount)} 次播放',
              maxLines: 1,
              style: TextStyle(color: style.textSecondary, fontSize: 12)),
          trailing: Icon(Icons.chevron_right,
              color: style.textSecondary, size: 20),
          onTap: () => context.push('/playlist/${p.id}'),
        );
      },
    );
  }

  /// 播客搜索结果：封面 + 名称 + 主播/期数，点击进播客详情。
  Widget _buildPodcastResults(AppStyle style) {
    if (_podcasts.isEmpty && !_loading) {
      return EmptyState(
          icon: Icons.search_off,
          title: '没有找到「$_query」相关播客',
          hint: '换个关键词试试');
    }
    return ListView.separated(
      padding: AppSpacing.of(context).scrollPadding,
      itemCount: _podcasts.length,
      separatorBuilder: (_, __) => Divider(
          color: style.textSecondary.withValues(alpha: 0.12),
          height: 1,
          indent: AppSpacing.micro),
      itemBuilder: (c, i) {
        final p = _podcasts[i];
        return ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: AppSpacing.micro),
          leading: CoverImage(
              url: p.coverUrl,
              size: 52,
              radius: BorderRadius.circular(style.uiRadius / 2)),
          title: Text(p.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: style.textPrimary)),
          subtitle: Text(
              p.subtitle.isEmpty
                  ? '${fmtCount(p.subCount)} 订阅'
                  : '${p.subtitle} · ${fmtCount(p.subCount)} 订阅',
              maxLines: 1,
              style: TextStyle(color: style.textSecondary, fontSize: 12)),
          trailing: Icon(Icons.chevron_right,
              color: style.textSecondary, size: 20),
          onTap: () => context.push('/podcast/${p.id}'),
        );
      },
    );
  }
}
