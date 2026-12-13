import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors.dart';
import '../../core/styles.dart';
import '../../core/widgets.dart';
import '../../data/models.dart';
import '../../providers.dart';
import 'podcast_widgets.dart';

/// 全部播客页：分类浏览（/dj/catelist + /dj/recommend/type）。
/// 第一个分类「热门推荐」走 /dj/hot，可滚动翻页；其余分类接口固定返回
/// 约 10 个且忽略 offset，不做翻页。页面不提供搜索——搜索统一收敛在
/// 搜索页的「播客」页签。
class AllPodcastsScreen extends ConsumerStatefulWidget {
  const AllPodcastsScreen({super.key});

  @override
  ConsumerState<AllPodcastsScreen> createState() => _AllPodcastsScreenState();
}

class _AllPodcastsScreenState extends ConsumerState<AllPodcastsScreen> {
  static const _pageSize = 30;

  List<PodcastCategory> _categories = [];
  List<Podcast> _podcasts = [];
  int? _selected; // null = 热门推荐（全部）
  bool _loadingCats = true;
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;

  /// 并发去重：连续切分类时只让最后一次的响应落地。
  int _loadSeq = 0;

  final _scrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _init();
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_hasMore || _loadingMore || _loading) return;
    if (_scrollCtrl.position.pixels >
        _scrollCtrl.position.maxScrollExtent - 400) {
      _loadMore();
    }
  }

  Future<void> _init() async {
    try {
      final cats = await ref.read(apiProvider).podcastCategories();
      if (!mounted) return;
      setState(() => _categories = cats);
    } catch (_) {
      // 分类加载失败不阻塞主列表，仅隐藏 chips。
      if (mounted) setState(() => _categories = const []);
    } finally {
      if (mounted) setState(() => _loadingCats = false);
    }
    await _load();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    final api = ref.read(apiProvider);
    try {
      final list = _selected == null
          ? await api.hotPodcasts(limit: _pageSize, offset: 0)
          : await api.podcastsByCategory(_selected!);
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _podcasts = list;
        // 分类接口忽略 offset，只能一次性给约 10 个，不做翻页。
        _hasMore = _selected == null && list.length >= _pageSize;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _error = e is ApiException ? e.userMessage : '播客加载失败';
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _selected != null) return;
    setState(() => _loadingMore = true);
    try {
      final list = await ref.read(apiProvider).hotPodcasts(
            limit: _pageSize,
            offset: _podcasts.length,
          );
      if (!mounted) return;
      setState(() {
        // 按 id 去重，防止接口忽略 offset 时无限追加同一批。
        final ids = _podcasts.map((p) => p.id).toSet();
        final fresh = list.where((p) => !ids.contains(p.id)).toList();
        _podcasts.addAll(fresh);
        _hasMore = list.length >= _pageSize && fresh.isNotEmpty;
      });
    } catch (_) {
      // 翻页失败静默，下次滚动重试。
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _selectCat(int? cat) {
    if (cat == _selected) return;
    setState(() {
      _selected = cat;
      _podcasts = const [];
      _hasMore = true;
      _scrollCtrl.jumpTo(0);
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    final sp = AppSpacing.of(context);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Container(
        decoration: BoxDecoration(gradient: style.backgroundGradient),
        child: SafeArea(
          bottom: false,
          child: AppContentColumn(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IconButton(
                      icon: Icon(Icons.arrow_back_ios_new,
                          color: style.textPrimary, size: 20),
                      onPressed: () => context.pop(),
                    ),
                    const SizedBox(width: AppSpacing.micro),
                    Text('全部播客',
                        style: TextStyle(
                            color: style.textPrimary,
                            fontSize: 20,
                            fontWeight: FontWeight.w800)),
                  ],
                ),
                SizedBox(height: sp.micro),
                if (!_loadingCats && _categories.isNotEmpty)
                  SizedBox(
                    height: 40,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      padding: sp.pagePadding,
                      itemCount: _categories.length + 1,
                      separatorBuilder: (_, __) =>
                          SizedBox(width: sp.inline),
                      itemBuilder: (c, i) {
                        final cat = i == 0 ? null : _categories[i - 1];
                        final catId = cat?.id;
                        final name =
                            i == 0 ? '热门推荐' : _categories[i - 1].name;
                        final selected = catId == _selected;
                        return ChoiceChip(
                          label: Text(name),
                          selected: selected,
                          selectedColor: style.accent,
                          backgroundColor: style.surface,
                          side: BorderSide(
                              color: selected
                                  ? style.accent
                                  : style.surfaceBorder),
                          labelStyle: TextStyle(
                              color: selected
                                  ? style.bgBottom
                                  : style.textPrimary,
                              fontSize: 12.5),
                          showCheckmark: false,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => _selectCat(catId),
                        );
                      },
                    ),
                  ),
                SizedBox(height: sp.block),
                Expanded(child: _buildBody(style)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(AppStyle style) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(height: AppSpacing.of(context).section * 3),
          Center(
            child: Text(_error!,
                style: TextStyle(color: style.textSecondary, fontSize: 13)),
          ),
          const SizedBox(height: AppSpacing.block),
          Center(
            child: OutlinedButton(
              onPressed: _load,
              child:
                  Text('重试', style: TextStyle(color: style.textSecondary)),
            ),
          ),
        ],
      );
    }
    if (_podcasts.isEmpty) {
      return Center(
        child: Text('该分类暂无播客',
            style: TextStyle(color: style.textSecondary, fontSize: 13)),
      );
    }
    final sp = AppSpacing.of(context);
    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(builder: (context, constraints) {
        final usable = constraints.maxWidth - sp.gutter * 2;
        final columns = sp.gridColumns(usable, maxColumns: 5);
        final size = sp.gridCardSize(usable, columns);
        return GridView.builder(
          controller: _scrollCtrl,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: sp.listPadding,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: PodcastCard.cardHeight(size),
            crossAxisSpacing: sp.inline,
            mainAxisSpacing: sp.block,
          ),
          itemCount: _podcasts.length + (_hasMore ? 1 : 0),
          itemBuilder: (c, i) {
            if (i >= _podcasts.length) {
              return Center(
                child: Padding(
                  padding: EdgeInsets.all(sp.inline),
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: _loadingMore
                        ? const CircularProgressIndicator(strokeWidth: 2)
                        : null,
                  ),
                ),
              );
            }
            final p = _podcasts[i];
            return PodcastCard(
              podcast: p,
              size: size,
              onTap: () => context.push('/podcast/${p.id}'),
            );
          },
        );
      }),
    );
  }
}