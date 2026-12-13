import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors.dart';
import '../../core/styles.dart';
import '../../core/widgets.dart';
import '../../data/models.dart';
import '../../providers.dart';
import '../player/play_utils.dart' as play;
import 'podcast_widgets.dart';

/// 播客详情：头部信息 + 订阅 + 节目分页列表。
/// 点节目整行即播（队列 = 当前已加载的全部节目），播放页复用现有实现。
class PodcastDetailScreen extends ConsumerStatefulWidget {
  final String id;
  const PodcastDetailScreen({super.key, required this.id});

  @override
  ConsumerState<PodcastDetailScreen> createState() =>
      _PodcastDetailScreenState();
}

class _PodcastDetailScreenState extends ConsumerState<PodcastDetailScreen> {
  final _scrollCtrl = ScrollController();
  bool? _subed; // 本地订阅态：null 表示跟随接口返回的 subed。
  bool _subBusy = false;
  bool _descExpanded = false;

  int get _rid => int.tryParse(widget.id) ?? 0;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    if (pos.pixels > pos.maxScrollExtent - 360) {
      ref.read(podcastProgramsProvider(_rid).notifier).loadMore();
    }
  }

  Future<void> _toggleSubscribe(Podcast p) async {
    if (_subBusy) return;
    final authed =
        ref.read(authStateProvider).status == AuthStatus.authenticated;
    if (!authed) {
      showAppToast(context, ref, '登录后可订阅播客');
      context.push('/login?next=${Uri.encodeComponent('/podcast/${p.id}')}');
      return;
    }
    final willSub = !(_subed ?? false);
    setState(() {
      _subBusy = true;
      _subed = willSub; // 乐观更新
    });
    try {
      await ref
          .read(apiProvider)
          .subscribePodcast(p.id, subscribe: willSub);
      if (mounted) {
        showAppToast(context, ref, willSub ? '已订阅「${p.name}」' : '已取消订阅');
      }
    } catch (e) {
      // 501/502 表示服务端状态已一致，按成功处理。
      final code = e is ApiException ? e.code : null;
      if (code == 501 || code == 502) {
        if (mounted) {
          showAppToast(context, ref, willSub ? '已订阅「${p.name}」' : '已取消订阅');
        }
      } else {
        if (mounted) {
          setState(() => _subed = !willSub);
          showErrorToast(context, ref, e);
        }
      }
    } finally {
      if (mounted) setState(() => _subBusy = false);
    }
  }

  void _playEpisodes(List<Episode> episodes, int index) {
    if (episodes.isEmpty) return;
    final songs = episodes.map((e) => e.toSong()).toList();
    play.playAndOpen(ref, context, songs, index);
  }

  @override
  Widget build(BuildContext context) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    final sp = AppSpacing.of(context);
    final detailAsync = ref.watch(podcastDetailProvider(_rid));
    final programs = ref.watch(podcastProgramsProvider(_rid));
    final detail = detailAsync.valueOrNull;
    final podcast = detail?.podcast;
    final subed = _subed ?? detail?.subed ?? false;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Container(
        decoration: BoxDecoration(gradient: style.backgroundGradient),
        child: SafeArea(
          bottom: false,
          child: AppContentColumn(
            child: Column(
              children: [
                Row(
                  children: [
                    IconButton(
                      icon: Icon(Icons.arrow_back_ios_new,
                          color: style.textPrimary, size: 20),
                      onPressed: () => context.pop(),
                    ),
                    const SizedBox(width: AppSpacing.micro),
                    Text('播客',
                        style: TextStyle(
                            color: style.textPrimary,
                            fontSize: 20,
                            fontWeight: FontWeight.w800)),
                  ],
                ),
                Expanded(
                  child: detailAsync.when(
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (e, _) => _errorView(style, e),
                    data: (_) => podcast == null
                        ? _errorView(style, null)
                        : ListView.builder(
                            controller: _scrollCtrl,
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: sp.listPadding,
                            itemCount:
                                1 + programs.episodes.length + (programs.loadingMore ? 1 : 0),
                            itemBuilder: (c, i) {
                              if (i == 0) {
                                return _header(style, podcast, subed,
                                    programs.total, programs);
                              }
                              final idx = i - 1;
                              if (idx >= programs.episodes.length) {
                                return const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 20),
                                  child: Center(
                                    child: SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2),
                                    ),
                                  ),
                                );
                              }
                              final ep = programs.episodes[idx];
                              return Padding(
                                padding: EdgeInsets.only(
                                    bottom: i == 1 ? 0 : sp.inline),
                                child: EpisodeRow(
                                  episode: ep,
                                  onTap: () =>
                                      _playEpisodes(programs.episodes, idx),
                                ),
                              );
                            },
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(AppStyle style, Podcast p, bool subed, int total,
      PodcastProgramsState programs) {
    final sp = AppSpacing.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: sp.block),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CoverImage(
                  url: p.coverUrl,
                  size: 104,
                  radius: BorderRadius.circular(AMTokens.radiusArt)),
              SizedBox(width: sp.block),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: style.textPrimary,
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                            height: 1.3)),
                    SizedBox(height: AppSpacing.xs),
                    Row(
                      children: [
                        if (p.djAvatar.isNotEmpty)
                          ClipOval(
                            child: SafeNetworkImage(
                                url: p.djAvatar, width: 20, height: 20),
                          ),
                        if (p.djAvatar.isNotEmpty)
                          const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: Text(p.djName.isEmpty ? '播客' : p.djName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: style.textSecondary, fontSize: 13)),
                        ),
                      ],
                    ),
                    SizedBox(height: AppSpacing.xs),
                    Text(
                        [
                          if (p.subCount > 0) '${fmtCount(p.subCount)}订阅',
                          if (total > 0) '$total 期',
                        ].join(' · '),
                        style: TextStyle(
                            color: style.textSecondary, fontSize: 12)),
                  ],
                ),
              ),
            ],
          ),
          if (p.description.isNotEmpty) ...[
            SizedBox(height: sp.inline),
            GestureDetector(
              onTap: () => setState(() => _descExpanded = !_descExpanded),
              child: Text(
                p.description,
                maxLines: _descExpanded ? null : 3,
                overflow:
                    _descExpanded ? null : TextOverflow.ellipsis,
                style: TextStyle(
                    color: style.textSecondary, fontSize: 13, height: 1.6),
              ),
            ),
          ],
          SizedBox(height: sp.block),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: programs.episodes.isEmpty
                      ? null
                      : () => _playEpisodes(programs.episodes, 0),
                  style: FilledButton.styleFrom(
                    backgroundColor: style.accent,
                    foregroundColor: style.bgBottom,
                    minimumSize: const Size(0, 46),
                    shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(AMTokens.radiusPill)),
                  ),
                  icon: const Icon(Icons.play_arrow, size: 22),
                  label: const Text('播放全部',
                      style: TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600)),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              OutlinedButton.icon(
                onPressed:
                    _subBusy ? null : () => _toggleSubscribe(p),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 46),
                  foregroundColor:
                      subed ? style.textSecondary : style.accent,
                  side: BorderSide(
                      color: subed ? style.surfaceBorder : style.accent),
                  shape: RoundedRectangleBorder(
                      borderRadius:
                          BorderRadius.circular(AMTokens.radiusPill)),
                ),
                icon: Icon(
                    subed ? Icons.check_rounded : Icons.add_rounded,
                    size: 18),
                label: Text(subed ? '已订阅' : '订阅',
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600)),
              ),
            ],
          ),
          SizedBox(height: sp.block),
          Row(
            children: [
              Text('全部节目',
                  style: TextStyle(
                      color: style.textPrimary,
                      fontSize: AMTokens.sectionTitle,
                      fontWeight: FontWeight.w700)),
              const Spacer(),
              TextButton.icon(
                onPressed: programs.loading
                    ? null
                    : () => ref
                        .read(podcastProgramsProvider(_rid).notifier)
                        .toggleOrder(),
                style: TextButton.styleFrom(
                  foregroundColor: style.textSecondary,
                  minimumSize: const Size(0, 24),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                  textStyle: const TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
                icon: Icon(Icons.swap_vert_rounded,
                    size: 16, color: style.textSecondary),
                label: Text(programs.asc ? '最早优先' : '最新优先'),
              ),
            ],
          ),
          SizedBox(height: sp.inline),
          if (programs.loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (programs.error != null)
            Padding(
              padding: EdgeInsets.symmetric(vertical: sp.block),
              child: Center(
                child: Text(programs.error!,
                    style: TextStyle(
                        color: style.textSecondary, fontSize: 13)),
              ),
            )
          else if (programs.episodes.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: sp.block),
              child: Center(
                child: Text('暂无节目',
                    style: TextStyle(
                        color: style.textSecondary, fontSize: 13)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _errorView(AppStyle style, Object? e) {
    final sp = AppSpacing.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(e is ApiException ? e.userMessage : '播客加载失败',
              style: TextStyle(color: style.textSecondary, fontSize: 13)),
          SizedBox(height: sp.block),
          OutlinedButton(
            onPressed: () =>
                ref.invalidate(podcastDetailProvider(_rid)),
            child: Text('重试', style: TextStyle(color: style.textSecondary)),
          ),
        ],
      ),
    );
  }
}