import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/errors.dart';
import '../../core/styles.dart';
import '../../core/widgets.dart';
import '../../core/download_queue.dart';
import '../../core/download_registry.dart';
import '../../data/models.dart';
import '../../providers.dart';
import '../player/add_to_playlist_sheet.dart';
import '../player/play_utils.dart' as play;

/// 行内三点菜单的操作项。
enum _RowAction { favorite, download, addToPlaylist, playNext }

class PlaylistDetailScreen extends ConsumerStatefulWidget {
  final String id;
  const PlaylistDetailScreen({super.key, required this.id});
  @override
  ConsumerState<PlaylistDetailScreen> createState() =>
      _PlaylistDetailScreenState();
}

class _PlaylistDetailScreenState extends ConsumerState<PlaylistDetailScreen> {
  List<Song> _songs = [];
  Playlist? _meta;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  // 多选状态：进入多选模式后可勾选曲目并批量下载。
  bool _selectMode = false;
  final Set<int> _selectedIds = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final detail =
          await ref.read(apiProvider).playlistDetail(int.parse(widget.id));
      _songs = detail.tracks;
      _meta = detail.playlist;
    } catch (e) {
      _error = e is ApiException ? e.userMessage : e.toString();
    }
    if (mounted) setState(() => _loading = false);
  }

  /// 播放整个歌单；[index]=-1 表示随机起点。
  /// 立即跳播放页，起播（含随机起点计算）在后台完成。
  Future<void> _playAll({bool shuffle = false}) async {
    if (_songs.isEmpty || _busy) return;
    setState(() => _busy = true);
    final index = shuffle ? Random().nextInt(_songs.length) : 0;
    // 以整个歌单为播放队列，播完自动切下一首。
    await play.playAndOpen(ref, context, _songs, index);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _onTap(Song s) async {
    final index = _songs.indexOf(s);
    await play.playAndOpen(ref, context, _songs, index < 0 ? 0 : index);
  }

  // ── 多选模式 ────────────────────────────────────────────────
  void _enterSelect() => setState(() {
        _selectMode = true;
        _selectedIds.clear();
      });

  void _exitSelect() => setState(() {
        _selectMode = false;
        _selectedIds.clear();
      });

  void _toggleSelect(int id) => setState(() {
        if (_selectedIds.contains(id)) {
          _selectedIds.remove(id);
        } else {
          _selectedIds.add(id);
        }
      });

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ));
  }

  /// 是否已下载（同曲且同下载音质档位，换档允许重新下载）。
  bool _isDownloaded(Song s) => ref
      .read(downloadRegistryProvider.notifier)
      .isDownloaded(s.id,
          level: ref.read(playbackSettingsProvider).downloadLevel);

  /// 单曲下载：委托全局执行器（解析音源 → 系统下载目录 + 应用内缓存 + 登记）。
  Future<bool> _downloadSong(Song s) =>
      ref.read(songDownloadExecutorProvider)(s);

  Future<void> _onRowAction(_RowAction a, Song s) async {
    switch (a) {
      case _RowAction.favorite:
        final liked = ref.read(likedSongsProvider.notifier);
        final willFav = !liked.isFavorite(s.id);
        try {
          await liked.toggle(s);
          _toast(willFav
              ? (liked.isLocal ? '已收藏到本机' : '已收藏')
              : '已取消收藏');
        } catch (e) {
          _toast(e is ApiException ? e.userMessage : '收藏失败，请稍后重试');
        }
      case _RowAction.download:
        if (_isDownloaded(s)) {
          _toast('已下载过：${s.name}');
        } else {
          _toast('正在下载：${s.name}');
          final ok = await _downloadSong(s);
          if (mounted) _toast(ok ? '已开始下载：${s.name}' : '下载失败：${s.name}');
        }
      case _RowAction.playNext:
        try {
          await ref.read(audioHandlerProvider).insertNext([s]);
          _toast('已加入下一首播放');
        } catch (_) {
          _toast('操作失败，请稍后重试');
        }
      case _RowAction.addToPlaylist:
        await showAddToPlaylistSheet(context, ref, [s]);
    }
  }

  PopupMenuItem<_RowAction> _menuItem(
    AppStyle style,
    IconData icon,
    String label,
    _RowAction value,
  ) =>
      PopupMenuItem<_RowAction>(
        value: value,
        child: Row(
          children: [
            Icon(icon, size: 19, color: style.textPrimary),
            const SizedBox(width: 12),
            Text(label, style: TextStyle(color: style.textPrimary, fontSize: 14)),
          ],
        ),
      );

  /// 行尾三点菜单：收藏 / 下载 / 下首播放。
  Widget _rowTrailing(Song s, AppStyle style) {
    return PopupMenuButton<_RowAction>(
      icon: Icon(Icons.more_vert_outlined, color: style.textSecondary, size: 20),
      padding: EdgeInsets.zero,
      splashRadius: 18,
      color: Color.alphaBlend(style.surface, style.bgBottom),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(style.uiRadius),
        side: BorderSide(color: style.surfaceBorder),
      ),
      onSelected: (a) => _onRowAction(a, s),
      itemBuilder: (c) => [
        _menuItem(style, Icons.favorite_border, '收藏', _RowAction.favorite),
        _menuItem(style, Icons.download_outlined, '下载', _RowAction.download),
        _menuItem(style, Icons.library_add_outlined, '添加到歌单',
            _RowAction.addToPlaylist),
        _menuItem(style, Icons.add_outlined, '下首播放', _RowAction.playNext),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    // 收藏歌单：元信息加载完成后可用（本地持久化）。
    final fav = _meta != null &&
        ref.watch(favoritePlaylistsProvider
            .select((l) => l.any((p) => p.id == _meta!.id)));

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Container(
        decoration: BoxDecoration(gradient: style.backgroundGradient),
        child: SafeArea(
          bottom: false,
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null && _meta == null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(_error!,
                              style: TextStyle(color: style.textSecondary)),
                          SizedBox(height: AppSpacing.of(context).block),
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
                  : AppContentColumn(
                      child: _selectMode
                          ? _buildSelectMode(style)
                          : _buildBody(style, fav),
                    ),
        ),
      ),
    );
  }

  Widget _buildBody(AppStyle style, bool fav) {
    final p = _meta;
    final sp = AppSpacing.of(context);
    return CustomScrollView(
      slivers: [
        // 头部：居中方形封面卡 + 标题数据 + 操作行。
        SliverToBoxAdapter(
          child: p == null
              ? const SizedBox(height: 120)
              : Padding(
                  padding: EdgeInsets.symmetric(horizontal: sp.gutter),
                  child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    // 顶部栏：返回 + 居中标题。
                    Row(
                      children: [
                        IconButton(
                            icon: Icon(Icons.arrow_back,
                                color: style.textPrimary),
                            onPressed: () => context.pop()),
                        Expanded(
                          child: Text('歌单',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: style.textPrimary,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600)),
                        ),
                        const SizedBox(width: 48),
                      ],
                    ),
                    SizedBox(height: sp.block),
                    // 方形封面卡；播放入口走下方「播放全部」胶囊，封面上不再叠播放钮。
                    ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: SafeNetworkImage(
                          url: p.coverImgUrl,
                          width: 180,
                          height: 180,
                          fit: BoxFit.cover),
                    ),
                    SizedBox(height: sp.block),
                    Text(p.name,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: style.textPrimary,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.5)),
                    SizedBox(height: sp.inline),
                    Text('${fmtCount(p.playCount)} 次播放 · ${p.trackCount} 首',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: style.textSecondary, fontSize: 12)),
                    SizedBox(height: sp.block),
                    // 操作行：播放全部胶囊 + 收藏圆形钮。
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _busy ? null : () => _playAll(),
                            style: FilledButton.styleFrom(
                              backgroundColor: style.accent,
                              foregroundColor: Colors.white,
                              minimumSize: const Size(0, 50),
                            ),
                            icon: _busy
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2, color: Colors.white))
                                : const Icon(Icons.play_arrow, size: 20),
                            label: const Text('播放全部',
                                style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600)),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.md),
                        GestureDetector(
                          onTap: _enterSelect,
                          child: Container(
                            width: 50,
                            height: 50,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: style.surface,
                              border: Border.all(
                                  color: style.surfaceBorder, width: 0.5),
                            ),
                            alignment: Alignment.center,
                            child: Icon(Icons.checklist_outlined,
                                color: style.textPrimary, size: 20),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.md),
                        GestureDetector(
                          onTap: () async {
                            final notifier =
                                ref.read(favoritePlaylistsProvider.notifier);
                            final wasFav = notifier.isFavorite(p.id);
                            try {
                              await notifier.toggle(p);
                              if (mounted) {
                                ScaffoldMessenger.of(context)
                                  ..hideCurrentSnackBar()
                                  ..showSnackBar(SnackBar(
                                    behavior: SnackBarBehavior.floating,
                                    duration: const Duration(seconds: 2),
                                    content: Text(wasFav
                                        ? '已取消收藏「${p.name}」'
                                        : (notifier.isLocal
                                            ? '已收藏到本机'
                                            : '已收藏，可在「音乐库 · 收藏」查看')),
                                  ));
                              }
                            } catch (e) {
                              if (mounted) {
                                ScaffoldMessenger.of(context)
                                  ..hideCurrentSnackBar()
                                  ..showSnackBar(SnackBar(
                                    behavior: SnackBarBehavior.floating,
                                    duration: const Duration(seconds: 2),
                                    content: Text(e is ApiException
                                        ? e.userMessage
                                        : '收藏失败，请稍后重试'),
                                  ));
                              }
                            }
                          },
                          child: Container(
                            width: 50,
                            height: 50,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: style.surface,
                              border: Border.all(
                                  color: style.surfaceBorder, width: 0.5),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                                fav ? Icons.favorite : Icons.favorite_border,
                                color: fav ? style.accent : style.textPrimary,
                                size: 22),
                          ),
                        ),
                      ],
                    ),
                  ],
                  ),
                ),
        ),
        if (_error != null)
          SliverToBoxAdapter(
            child: Padding(
                padding: EdgeInsets.all(sp.inline),
                child: Text(_error!,
                    style: TextStyle(color: Colors.redAccent, fontSize: 13))),
          ),
        // 曲目列表。
        if (_songs.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(
                icon: Icons.music_off_outlined,
                title: '歌单是空的',
                hint: '没有可播放的曲目'),
          )
        else
          SliverPadding(
            // 底部叠加贴底浮层高度：曲目列表要能滚到标签栏与播放条之上。
            padding: EdgeInsets.fromLTRB(
                sp.gutter, sp.inline, sp.gutter, sp.inline + sp.bottomInset),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (c, i) => SongTile(
                  song: _songs[i],
                  index: i + 1,
                  onTap: () => _onTap(_songs[i]),
                  trailing: _rowTrailing(_songs[i], style),
                ),
                childCount: _songs.length,
              ),
            ),
          ),
      ],
    );
  }

  // ── 多选模式界面 ────────────────────────────────────────────
  Widget _buildSelectMode(AppStyle style) {
    final sp = AppSpacing.of(context);
    final allSelected =
        _songs.isNotEmpty && _selectedIds.length == _songs.length;
    return Column(
      children: [
        // 顶部条：退出 + 已选择 N 项 + 全选（参考截图，已移除版权提示横条）。
        SizedBox(
          height: 52,
          child: Row(
            children: [
              IconButton(
                icon: Icon(Icons.arrow_back, color: style.textPrimary),
                onPressed: _exitSelect,
                tooltip: '退出选择',
              ),
              Expanded(
                child: Text(
                  '已选择 ${_selectedIds.length} 项',
                  style: TextStyle(
                      color: style.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: () => setState(() {
                  if (allSelected) {
                    _selectedIds.clear();
                  } else {
                    _selectedIds.addAll(_songs.map((s) => s.id));
                  }
                }),
                child: Text(allSelected ? '取消全选' : '全选',
                    style: TextStyle(color: style.accent, fontSize: 14)),
              ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: style.surfaceBorder),
        Expanded(
          child: ListView.separated(
            padding: EdgeInsets.symmetric(
                horizontal: sp.gutter, vertical: sp.inline),
            itemCount: _songs.length,
            separatorBuilder: (_, __) => const SizedBox(height: AppSpacing.xxs),
            itemBuilder: (c, i) {
              final s = _songs[i];
              final sel = _selectedIds.contains(s.id);
              return _SelectTile(
                style: style,
                song: s,
                selected: sel,
                onTap: () => _toggleSelect(s.id),
              );
            },
          ),
        ),
        _buildSelectActions(style),
      ],
    );
  }

  Widget _SelectTile({
    required AppStyle style,
    required Song song,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(style.uiRadius / 2),
      child: Container(
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.micro, vertical: AppSpacing.sm),
        decoration: BoxDecoration(
          color: selected
              ? style.accent.withValues(alpha: 0.12)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(style.uiRadius / 2),
        ),
        child: Row(
          children: [
            _checkBox(selected, style),
            SizedBox(width: AppSpacing.inline),
            CoverImage(
                url: song.coverUrl,
                size: 44,
                radius: BorderRadius.circular(style.uiRadius / 2)),
            SizedBox(width: AppSpacing.inline),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(song.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: selected ? style.accent : style.textPrimary,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w400)),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(song.artistName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: style.textSecondary, fontSize: 12)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _checkBox(bool selected, AppStyle style) => Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          color: selected ? style.accent : Colors.transparent,
          border: Border.all(
            color: selected
                ? style.accent
                : style.textSecondary.withValues(alpha: 0.6),
            width: 1.5,
          ),
          borderRadius: BorderRadius.circular(6),
        ),
        child: selected
            ? Icon(Icons.check, size: 16, color: style.bgBottom)
            : null,
      );

  /// 多选底部操作条：收藏 + 批量下载（无勾选时禁用）。
  Widget _buildSelectActions(AppStyle style) {
    final sp = AppSpacing.of(context);
    final hasSel = _selectedIds.isNotEmpty;
    return Container(
      padding: EdgeInsets.fromLTRB(sp.gutter, sp.inline, sp.gutter, sp.block),
      decoration: BoxDecoration(
        color: Color.alphaBlend(style.surface, style.bgBottom),
        border: Border(top: BorderSide(color: style.surfaceBorder)),
      ),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: hasSel ? _batchFavorite : null,
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: style.surfaceBorder),
                foregroundColor: style.textPrimary,
                minimumSize: const Size(0, 46),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(style.uiRadius),
                ),
              ),
              icon: const Icon(Icons.favorite_border, size: 18),
              label: const Text('收藏'),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: FilledButton.icon(
              onPressed: hasSel ? _batchDownload : null,
              style: FilledButton.styleFrom(
                backgroundColor: style.accent,
                foregroundColor: style.bgBottom,
                minimumSize: const Size(0, 46),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(style.uiRadius),
                ),
              ),
              icon: const Icon(Icons.download_outlined, size: 18),
              label: const Text('下载'),
            ),
          ),
        ],
      ),
    );
  }

  /// 批量下载：提交即返回，不阻塞页面——任务进入全局后台队列
  /// （FIFO 分批、批内并发执行），进度在「下载管理」页实时查看。
  /// 已下载（同曲同音质）自动跳过；任务量超过阈值时先确认一次。
  Future<void> _batchDownload() async {
    final sel = _songs.where((s) => _selectedIds.contains(s.id)).toList();
    if (sel.isEmpty) return;
    final pending = sel.where((s) => !_isDownloaded(s)).toList();
    final skipped = sel.length - pending.length;
    if (pending.isEmpty) {
      _toast('所选歌曲均已下载');
      return;
    }
    if (pending.length > kLargeBatchThreshold) {
      final style = kStyles[ref.read(styleIndexProvider)];
      final ok = await showConfirmDialog(
        context,
        style: style,
        title: '批量下载',
        message:
            '本次将下载 ${pending.length} 首歌曲，任务量较大，将在后台分批下载，'
            '期间可继续浏览其他页面。是否继续？',
      );
      if (!ok || !mounted) return;
    }
    final executor = ref.read(songDownloadExecutorProvider);
    ref.read(downloadQueueProvider.notifier).enqueue('歌单曲目', [
      for (final s in pending) DownloadJob(run: () => executor(s)),
    ]);
    _toast(skipped > 0
        ? '已提交 ${pending.length} 首下载任务（跳过已下载 $skipped 首），后台下载中'
        : '已提交 ${pending.length} 首下载任务，后台下载中');
    _exitSelect();
  }

  Future<void> _batchFavorite() async {
    final sel = _songs.where((s) => _selectedIds.contains(s.id)).toList();
    if (sel.isEmpty) return;
    final liked = ref.read(likedSongsProvider.notifier);
    int ok = 0;
    for (final s in sel) {
      if (!liked.isFavorite(s.id)) {
        try {
          await liked.toggle(s);
          ok++;
        } catch (_) {
          // 单首失败不影响其余。
        }
      }
    }
    _toast('已收藏 $ok 首');
  }
}
