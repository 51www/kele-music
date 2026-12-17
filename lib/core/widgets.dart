import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/models.dart';
import '../providers.dart';
import 'errors.dart';
import 'glass.dart';
import 'raw_http.dart' as raw;
import 'styles.dart';

/// 占位封面图（AI 生成），图片缺失/加载失败/解码失败时统一兜底。
const String kPlaceholderCover = 'assets/images/placeholder_cover.png';

/// 带占位与错误兜底的网络图片：
/// 加载中与失败（含 ImageDecoder 格式识别失败等）统一显示本地占位图。
///
/// 协议策略（关键，决定真机封面能否显示）：
/// 平台图床 p*.music.126.net 的 https 在部分 Android 网络出口会被反爬 403，
/// 而原始 http 明文反而可正常加载（Android 侧 Manifest 已开 usesCleartextTraffic）。
/// 因此对 music.126.net 域名**优先用 http**，失败再回退 https；
/// 其余域名优先 https，失败回退 http。
///
/// 性能策略（2026-10-30 起，效率优先：意外情况下允许图片不显示，占位图兜底）：
/// 1. 按显示尺寸分桶解码（cacheWidth，256 阶梯、封顶 2048 设备像素）：
///    小封面不再按原图解码；同 URL 的 33/44/84px 展示落进同一解码缓存
///    （ResizeImage 以尺寸入 key，不分桶则同 URL 每种尺寸都会重复下载）。
/// 2. 回退候选链从最多 6 条收敛到 3 条，并记录实测可出图的「协议://节点」，
///    后续图片直达可用节点：常态 1 次请求出图，失败快速让位给占位图。
/// 3. 加载中用静态占位图替代转圈（原先是每张图一个常驻动画，多图同载持续抢帧）。
/// 4. 裸 Socket 兜底字节缓存加上限（32 条，插入序淘汰），避免长期运行无界增长。
class SafeNetworkImage extends StatefulWidget {
  final String url;
  final BoxFit fit;
  final double? width;
  final double? height;

  /// cover 裁剪时的对齐方向，默认居中。
  final Alignment alignment;

  /// 无 url / 加载中 / 加载失败时的兜底内容；默认黑胶占位图。
  /// 氛围背景这类「只想要真实封面」的场景可传空 Widget，避免占位圆盘外露。
  final Widget? fallback;

  const SafeNetworkImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.alignment = Alignment.center,
    this.fallback,
  });

  Widget get placeholder =>
      fallback ??
      Image.asset(kPlaceholderCover, width: width, height: height, fit: fit);

  @override
  State<SafeNetworkImage> createState() => _SafeNetworkImageState();
}

class _SafeNetworkImageState extends State<SafeNetworkImage> {
  /// 规整后的首选 URL（didUpdateWidget 判等基准；_urls 会被成功学习重排，
  /// 不能拿它的首元素来比较 url 是否变化）。
  late String _base = _normalize(widget.url);
  late List<String> _urls = _candidates(_base);
  int _idx = 0;
  Uint8List? _rawBytes;
  bool _learned = false;

  /// 裸 Socket 兜底抓取成功的字节缓存（键 = 调用方传入的原始 url），
  /// 跨 widget 实例复用；上限 [_rawCacheMax] 条、按插入序淘汰最旧。
  static final Map<String, Uint8List> _rawCache = {};
  static const int _rawCacheMax = 32;

  /// 裸 Socket 兜底进行中的 url（跨实例去重，防同图并发重复抓取）。
  static final Set<String> _rawInFlight = {};

  /// 最近一次成功出图的「协议://节点」（跨实例共享）：候选链把它排到最前，
  /// 后续图片第 1 个请求即命中，不再每次串行试错已知失败的节点/协议。
  static String? _goodOrigin;

  String get _url => _urls[_idx];

  /// 取 URL 的「协议://主机」，用于成功学习与候选排序。
  static String _originOf(String url) {
    final uri = Uri.tryParse(url);
    return uri == null ? '' : '${uri.scheme}://${uri.host}';
  }

  /// 把 URL 规整为首选协议：music.126.net 在真机优先 http，其余优先 https。
  /// Web 端必须全走 https：HTTPS 页面里加载 http 资源属于混合内容，
  /// 浏览器会拦请求并在地址栏提示「并非完全安全」。
  static String _normalize(String url) {
    var u = url;
    if (u.startsWith('//')) u = 'https:$u';
    final host = Uri.tryParse(u)?.host ?? '';
    final preferHttp = !kIsWeb && host.contains('music.126.net');
    if (preferHttp) {
      u = u.replaceFirst('https://', 'http://');
    } else {
      u = u.replaceFirst('http://', 'https://');
    }
    return u;
  }

  /// 构建回退候选链（2026-10-22 真机实测：部分运营商出口下 p1/p2 节点对
  /// 非浏览器请求一律 403，而 p3 节点放行——旧接口返回 p3 时真机封面正常）。
  /// 效率优先（2026-10-30）：链长从最多 6 条收敛到 3 条——原 URL → p3 节点
  /// （http）→ 原域 https；p1/p2 逐节点轮换与 ?param= 变体不再尝试（失败
  /// 快速让位占位图）。配合 [_goodOrigin] 学习重排，常态首请求即命中。
  static List<String> _candidates(String url) {
    final uri = Uri.tryParse(url);
    final host = uri?.host ?? '';
    final List<String> list;
    if (!RegExp(r'^p\d+\.music\.126\.net$').hasMatch(host) || uri == null) {
      list = url.startsWith('https://')
          ? [url, url.replaceFirst('https://', 'http://')]
          : [url, url.replaceFirst('http://', 'https://')];
    } else {
      final path = uri.path;
      final q = uri.hasQuery ? '?${uri.query}' : '';
      list = [
        // 原始 URL（可能自带 ?param= 图片处理参数）。
        url,
        // 实测放行的 p3 节点（p1/p2 常 403，不再逐节点轮换）。
        if (host != 'p3.music.126.net') 'http://p3.music.126.net$path$q',
        // 原域 https 兜底。
        'https://$host$path$q',
      ];
    }
    // Web 端是 HTTPS 页面：http 图链会被浏览器按混合内容拦截并触发安全告警，
    // 直接剔除，省掉必然失败的首轮尝试。
    if (kIsWeb) list.removeWhere((u) => u.startsWith('http://'));
    // 已学习到可用节点/协议：提到最前，后续图片直达（首请求即命中）。
    final good = _goodOrigin;
    if (good != null) {
      final i = list.indexWhere((c) => _originOf(c) == good);
      if (i > 0) {
        list.insert(0, list.removeAt(i));
      }
    }
    return list;
  }

  /// 计算解码宽（设备像素）：按显示尺寸的 256 阶梯分桶、封顶 2048。
  /// - 有显式 width/height（列表封面等）取较大边——BoxFit.cover 需覆盖长边；
  /// - 未限定尺寸（全幅横幅/模糊背景/唱片封面）以屏宽为上限，避免超大原图全尺寸解码。
  ///
  /// 只传 cacheWidth 不传 cacheHeight：ResizeImage 仅给宽时按原图宽高比推导
  /// 高度，不会像双边定死那样拉伸非方图；allowUpscaling 默认 false，原图更
  /// 小时按原图解码不放大。分桶让同 URL 的 33/44/84px 展示共享解码缓存
  /// （ResizeImage 以尺寸入 key），避免每种尺寸重复下载。
  int? _decodeWidth(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final double logical;
    if (widget.width != null || widget.height != null) {
      logical = math.max(widget.width ?? 0.0, widget.height ?? 0.0);
    } else {
      logical = MediaQuery.sizeOf(context).width;
    }
    if (!(logical > 0) || !logical.isFinite) return null;
    final bucket = (logical * dpr / 256).ceil() * 256;
    return math.min(bucket, 2048);
  }

  /// 写入裸 Socket 字节缓存：键统一为调用方原始 url（与读取处一致），
  /// 超出上限按插入序淘汰最旧条目（Map 保序）。
  static void _putRaw(String key, Uint8List bytes) {
    _rawCache.remove(key);
    _rawCache[key] = bytes;
    while (_rawCache.length > _rawCacheMax) {
      _rawCache.remove(_rawCache.keys.first);
    }
  }

  @override
  void didUpdateWidget(covariant SafeNetworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final u = _normalize(widget.url);
    // 判等用 _base（规整后的原始 url）：_urls 会被 [_goodOrigin] 学习重排，
    // 拿它的首元素比较会在"url 未变但学习重排了"时误判为换图。
    if (u != _base) {
      setState(() {
        _base = u;
        _urls = _candidates(u);
        _idx = 0;
        _rawBytes = null; // 换图必须丢弃上一 url 的兜底字节
        _learned = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final u = _url;
    if (u.isEmpty) {
      return widget.placeholder;
    }
    final cw = _decodeWidth(context);
    final cached = _rawBytes ?? _rawCache[widget.url];
    if (cached != null) {
      return Image.memory(cached,
          width: widget.width,
          height: widget.height,
          fit: widget.fit,
          alignment: widget.alignment,
          cacheWidth: cw,
          gaplessPlayback: true);
    }
    return Image.network(
      u,
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      alignment: widget.alignment,
      // 按显示尺寸分桶解码（见 [_decodeWidth]）：省解码内存/耗时，
      // 且让同 URL 不同展示尺寸尽量共享解码缓存。
      cacheWidth: cw,
      // 按手机 Chrome <img> 子资源请求的完整形态伪装（含 client hints 与
      // Sec-Fetch 系列），2026-10-22 真机对照：浏览器可过、缺这些头即 403。
      headers: const {
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 15; SM-G991B) AppleWebKit/537.36 '
                '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
        'Accept':
            'image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9',
        'sec-ch-ua':
            '"Not_A Brand";v="8", "Chromium";v="120", "Google Chrome";v="120"',
        'sec-ch-ua-mobile': '?1',
        'sec-ch-ua-platform': '"Android"',
        'Sec-Fetch-Dest': 'image',
        'Sec-Fetch-Mode': 'no-cors',
        'Sec-Fetch-Site': 'cross-site',
      },
      // 首帧到达 = 当前「协议://节点」实测可出图：学习之，后续图片直达。
      frameBuilder: (c, child, frame, sync) {
        if ((frame != null || sync) && !_learned) {
          _learned = true;
          _goodOrigin = _originOf(u);
        }
        // 首帧还没出来（含「一个字节都没到」和「下完未解码」两种情况）先顶占位图，
        // 避免快速滚动时列表里出现白块。Web 端 chunk 恒为 null，只有这里可靠。
        if (frame == null && !sync) return widget.placeholder;
        return child;
      },
      loadingBuilder: (c, child, chunk) {
        // 注意：Web 端不产生 chunk 事件，chunk 恒为 null（即使图已下完），
        // 所以这里的 null 不能当成「还没开始加载」，占位逻辑交给 frameBuilder。
        final expected = chunk?.expectedTotalBytes;
        if (expected == null || chunk!.cumulativeBytesLoaded >= expected) {
          return child;
        }
        // 加载中：仅静态占位图（不再放转圈——每张图一个常驻动画，
        // 列表多图同载时持续抢帧，效率优先改为静态）。
        return widget.placeholder;
      },
      errorBuilder: (c, error, stackTrace) {
        // 排查入口：logcat 过滤 SafeNetworkImage 可见具体失败原因（release 也打）。
        debugPrint('[SafeNetworkImage] load failed: $u -> $error');
        if (_idx < _urls.length - 1) {
          // 依次尝试候选链的下一个（节点/协议轮换）。
          _idx++;
          scheduleMicrotask(() {
            if (mounted) setState(() {});
          });
        } else if (_rawInFlight.add(widget.url)) {
          // 候选链耗尽：裸 Socket 兜底（Web 桩恒 null，自动跳过）。
          // _rawInFlight 跨实例去重：同 url 多实例只发一次兜底抓取。
          raw.rawHttpGet(_base).then((b) {
            debugPrint('[SafeNetworkImage] raw fetch ${_base}: '
                '${b != null ? 'ok ${b.length} bytes' : 'failed'}');
            // 键与读取处统一为 widget.url（原先写 origin、读 widget.url
            // 键不一致，跨实例兜底缓存几乎不命中）。
            if (b != null) _putRaw(widget.url, b);
            if (mounted && b != null) setState(() => _rawBytes = b);
          }).whenComplete(() => _rawInFlight.remove(widget.url));
        }
        return widget.placeholder;
      },
    );
  }
}

/// 安全封面图：url 为空或加载失败时显示占位图，避免 Image.network('') 抛异常。
class CoverImage extends StatelessWidget {
  final String url;
  final double size;
  final BorderRadiusGeometry? radius;
  const CoverImage(
      {super.key, required this.url, required this.size, this.radius});

  @override
  Widget build(BuildContext context) {
    final child = SafeNetworkImage(url: url, width: size, height: size);
    final r = radius;
    if (r != null) return ClipRRect(borderRadius: r, child: child);
    return child;
  }
}

/// 玻璃面板：三套风格统一的半透明卡片容器。
/// 底色/模糊/描边/阴影全部由 [AMGlass] 按当前主题亮度取值。
class GlassPanel extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final BorderRadius? radius;
  final Color? color;
  const GlassPanel({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.radius,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    // 统一走 AMGlass：半透明中性底 + 背景模糊 + 0.5pt hairline + 极轻投影。
    // hover 时底色与描边各抬一档（桌面指针），触屏不触发。
    return AMGlass(
      kind: AMGlassKind.panel,
      margin: margin,
      padding: padding,
      borderRadius: radius,
      tint: color,
      hoverEnabled: true,
      child: child,
    );
  }
}

/// 板块标题：纯文字大标题 + 右侧可选动作（不再使用彩色竖条）。
///
/// 标题行高度固定为 28，保证所有板块的标题基线一致；标题与板块内容的间距由
/// [bottomSpacing] 统一承担，默认为当前断点的 `AppSpacing.block`。
class SectionHeader extends ConsumerWidget {
  final String title;
  final Widget? action;

  /// 标题与下方内容的间距；null = 跟随断点的 `AppSpacing.block`。
  final double? bottomSpacing;
  const SectionHeader({
    super.key,
    required this.title,
    this.action,
    this.bottomSpacing,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    final sp = AppSpacing.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: bottomSpacing ?? sp.block),
      child: SizedBox(
        height: 34,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: style.textPrimary,
                      fontSize: AMTokens.sectionTitle,
                      fontWeight: FontWeight.w700,
                      letterSpacing: AMTokens.trackingSection)),
            ),
            if (action != null)
              // 动作按钮统一压到标题行高度内，否则会撑高标题行、破坏板块节奏。
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 34),
                child: action!,
              ),
          ],
        ),
      ),
    );
  }
}

/// 栏目板块容器：全应用组织「板块」的唯一入口。
///
/// 板块上边距（`AppSpacing.section`）**由板块自己承担**，而不是父级 ListView
/// 里插 SizedBox。这一点是节奏统一的关键：某个板块因游客态 / 空数据缺席时，
/// 父级插入的空档会残留下来，导致相邻两处的留白一宽一窄。
///
/// [title] 为 null 时只提供上边距，用于 Hero 卡、快捷入口这类无标题板块；
/// 需要自定义标题样式时，直接用 `Padding(padding: sp.sectionPadding, ...)`。
class AppSection extends StatelessWidget {
  final Widget child;
  final String? title;
  final Widget? action;
  final EdgeInsetsGeometry? padding;

  const AppSection({
    super.key,
    required this.child,
    this.title,
    this.action,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    final sp = AppSpacing.of(context);
    return Padding(
      padding: sp.sectionPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title != null) SectionHeader(title: title!, action: action),
          Padding(
            padding: padding ?? EdgeInsets.zero,
            child: child,
          ),
        ],
      ),
    );
  }
}

/// 横向滚动条：统一「可鼠标拖拽 + 隐藏滚动条 + 相邻项间距 = `AppSpacing.inline`」。
///
/// [height] 必须显式给定并与子项真实高度一致，否则容器下方会留下一条死白，
/// 视觉上就等于「这一处的板块间距比别处宽」。
class AppHorizontalStrip extends StatelessWidget {
  final double height;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final EdgeInsetsGeometry? padding;
  const AppHorizontalStrip({
    super.key,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.padding,
  });

  @override
  Widget build(BuildContext context) {
    final sp = AppSpacing.of(context);
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(
        dragDevices: const {
          PointerDeviceKind.touch,
          PointerDeviceKind.mouse,
          PointerDeviceKind.stylus,
          PointerDeviceKind.trackpad,
        },
        scrollbars: false,
      ),
      child: SizedBox(
        height: height,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          padding: padding,
          itemCount: itemCount,
          separatorBuilder: (_, __) => SizedBox(width: sp.inline),
          itemBuilder: itemBuilder,
        ),
      ),
    );
  }
}

/// 宽屏内容列封顶 + 居中：屏宽超过当前断点的内容上限后不再把内容
/// 拉成一整行（行长过长不易阅读），改为居中一列、两侧自然留白。
/// 断点内容上限：紧凑 720 / 中等 900 / 宽松 1180，配合 `AppSpacing` 的
/// 断点分档，构成宽屏下的间距策略。
class AppContentColumn extends StatelessWidget {
  final Widget child;
  const AppContentColumn({super.key, required this.child});

  /// 当前断点下的内容列最大宽度。
  static double maxWidthFor(AppSpacingMetrics sp) {
    switch (sp.breakpoint) {
      case AppBreakpoint.compact:
        return 720;
      case AppBreakpoint.medium:
        return 900;
      case AppBreakpoint.expanded:
        return 1180;
    }
  }

  @override
  Widget build(BuildContext context) {
    // 用 Align + heightFactor=1 而不是 Center：本组件同时用在 Scaffold 的
    // bottomNavigationBar（高度无界）里，Center 会把它撑满、把 body 挤成 0 高；
    // heightFactor 让自身高度恒等于子组件高度，在有界/无界两种上下文都稳定。
    final sp = AppSpacing.of(context);
    return Align(
      alignment: Alignment.topCenter,
      heightFactor: 1.0,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidthFor(sp)),
        child: child,
      ),
    );
  }
}

/// 统一空态：图标 + 标题 + 引导文案。
class EmptyState extends ConsumerWidget {
  final IconData icon;
  final String title;
  final String hint;
  const EmptyState(
      {super.key, required this.icon, required this.title, required this.hint});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    final sp = AppSpacing.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon,
              size: 56, color: style.textSecondary.withValues(alpha: 0.7)),
          SizedBox(height: sp.block),
          Text(title, style: TextStyle(color: style.textPrimary, fontSize: 15)),
          SizedBox(height: sp.micro),
          Text(hint,
              style: TextStyle(color: style.textSecondary, fontSize: 12)),
        ],
      ),
    );
  }
}

/// 歌曲行：封面 + 名称/歌手 + VIP 标 + 当前播放高亮（均衡器动效图标）。
/// 全应用（搜索结果 / 歌单详情 / 收藏 / 队列）共用，保证「正在播」识别一致。
/// 可选能力：序号（榜单排序语义，前三名 accent 高亮）、封面与序号同显、
/// 专辑名副行、右侧时长（等宽数字防跳动）。
class SongTile extends ConsumerWidget {
  final Song song;
  final int? index; // 显示序号（歌单/榜单场景），null 则显示封面。
  final bool showCover; // 序号与封面同显（搜索结果场景）。
  final bool showAlbum; // 副行追加「 · 专辑名」。
  final int? durationMs; // 行尾显示时长（mm:ss）。
  final VoidCallback? onTap;
  final VoidCallback? onLongPress; // 长按（多选入口等），null 则无长按手势。
  final bool showVip; // 是否渲染 VIP 角标（下载管理等场景可关闭）。
  // 序号前三名是否用强调色：榜单/搜索是相关性排名，需要；专辑曲目是
  // 真实曲目序列而非排名，传 false 让编号保持中性（见 AlbumDetailScreen）。
  final bool highlightTopRank;
  final Widget? trailing;
  const SongTile({
    super.key,
    required this.song,
    this.index,
    this.showCover = false,
    this.showAlbum = false,
    this.durationMs,
    this.onTap,
    this.onLongPress,
    this.showVip = true,
    this.highlightTopRank = true,
    this.trailing,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    final sp = AppSpacing.of(context);
    final q = ref.watch(queueProvider).valueOrNull;
    final isCurrent = q != null &&
        q.index >= 0 &&
        q.index < q.songs.length &&
        q.songs[q.index].id == song.id;
    final ps = ref.watch(playbackStateProvider).valueOrNull;
    final playing = ps?.playing ?? false;

    // 序号语义：搜索结果是相关性排序，前三名用 accent 强调排名信息。
    final topRank = highlightTopRank && index != null && index! <= 3;
    final Widget? indexWidget = index == null
        ? null
        : SizedBox(
            width: 26,
            child: isCurrent
                ? _EqBars(color: style.accent, animate: playing)
                : Text(
                    '${index! > 99 ? '99+' : index!.toString().padLeft(2, '0')}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: topRank
                            ? style.accent
                            : style.textSecondary.withValues(alpha: 0.75),
                        fontSize: 12.5,
                        fontWeight: topRank ? FontWeight.w700 : FontWeight.w500,
                        fontFeatures: const [FontFeature.tabularFigures()])),
          );

    // Apple Music 列表规格：48pt 方形缩略封面 + 4pt 圆角，行高约 56pt。
    const coverSize = 48.0;
    final coverRadius = BorderRadius.circular(AMTokens.radiusThumb);
    final Widget? coverWidget = !showCover
        ? (index == null
            ? CoverImage(
                url: song.coverUrl, size: coverSize, radius: coverRadius)
            : null)
        : CoverImage(url: song.coverUrl, size: coverSize, radius: coverRadius);

    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: coverRadius,
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.micro, vertical: AppSpacing.micro),
        child: Row(
          children: [
            if (indexWidget != null) indexWidget,
            if (coverWidget != null) ...[
              if (indexWidget != null) SizedBox(width: sp.inline),
              coverWidget,
            ],
            SizedBox(width: sp.inline),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(song.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: isCurrent ? style.accent : style.textPrimary,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(height: AppSpacing.xxs),
                  Row(
                    children: [
                      if (showVip && song.isVip)
                        Padding(
                          padding: const EdgeInsets.only(right: AppSpacing.xxs),
                          child: Text('VIP',
                              style: TextStyle(
                                  color: style.textSecondary,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500)),
                        ),
                      Expanded(
                        child: Text(
                            showAlbum && song.album.name.isNotEmpty
                                ? '${song.artistName} · ${song.album.name}'
                                : song.artistName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: style.textSecondary, fontSize: 13)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (durationMs != null) ...[
              SizedBox(width: sp.inline),
              Text(fmtDurationMs(durationMs!),
                  style: TextStyle(
                      color: style.textSecondary.withValues(alpha: 0.85),
                      fontSize: 12,
                      fontFeatures: const [FontFeature.tabularFigures()])),
            ],
            if (trailing != null) trailing!,
          ],
        ),
      ),
    );
  }
}

/// 时长格式化：毫秒 → mm:ss。
String fmtDurationMs(int ms) {
  final d = Duration(milliseconds: ms);
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  final h = d.inHours;
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}

/// 「正在播放」静态标记：小圆点，播放中更亮、暂停时更淡，无循环动画。
class _EqBars extends StatelessWidget {
  final Color color;
  final bool animate;
  const _EqBars({required this.color, required this.animate});

  @override
  Widget build(BuildContext context) => Center(
        child: Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color.withValues(alpha: animate ? 1.0 : 0.45),
          ),
        ),
      );
}

/// 歌单封面卡：正方形封面 + 名称 + 播放量副行。
/// 表现力层：首次出现交错淡入上移，hover 轻微放大；均尊重减少动态效果。
class PlaylistCard extends ConsumerStatefulWidget {
  final Playlist playlist;
  final double size;
  final VoidCallback? onTap;
  const PlaylistCard(
      {super.key, required this.playlist, this.size = 150, this.onTap});

  static const double coverGap = AppSpacing.sm;
  static const double titleBlockHeight = 42;
  static double cardHeight(double size) => size + coverGap + titleBlockHeight;

  @override
  ConsumerState<PlaylistCard> createState() => _PlaylistCardState();
}

class _PlaylistCardState extends ConsumerState<PlaylistCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final style = kStyles[ref.watch(styleIndexProvider)];
    final reduce = AMTokens.reduceMotion(context);
    // 用歌单 id 派生稳定的 0~180ms 交错量，不给无序内容编造序号。
    final delayMs = reduce
        ? 0
        : widget.playlist.id.hashCode.abs() % 4 * AMTokens.motionStagger;
    final total = reduce ? 0 : AMTokens.motionReveal + delayMs;

    Widget card = GestureDetector(
      onTap: widget.onTap,
      child: SizedBox(
        width: widget.size,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CoverImage(
                url: widget.playlist.coverImgUrl,
                size: widget.size,
                radius: BorderRadius.circular(AMTokens.radiusArt)),
            const SizedBox(height: PlaylistCard.coverGap),
            SizedBox(
              height: PlaylistCard.titleBlockHeight,
              width: widget.size,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: style.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          height: 1.3)),
                  Text(fmtCount(widget.playlist.playCount),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: style.textSecondary,
                          fontSize: 13,
                          height: 1.3)),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: Duration(milliseconds: total),
      curve: Curves.easeOutCubic,
      builder: (c, v, child) {
        double local = 1.0;
        if (total > 0) {
          local = ((v * total - delayMs) / (total - delayMs))
              .clamp(0.0, 1.0)
              .toDouble();
        }
        return Opacity(
          opacity: local,
          child: Transform.translate(
            offset: Offset(0, 16 * (1 - local)),
            child: child,
          ),
        );
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: AnimatedScale(
          scale: _hover && !reduce ? 1.03 : 1.0,
          duration: reduce
              ? Duration.zero
              : const Duration(milliseconds: AMTokens.motionPop),
          curve: Curves.easeOutCubic,
          child: card,
        ),
      ),
    );
  }
}

/// 播放量格式化：亿 / 万。
String fmtCount(int n) {
  if (n >= 100000000) {
    final v = (n / 100000000).toStringAsFixed(1);
    return '${v.endsWith('.0') ? v.substring(0, v.length - 2) : v}亿';
  }
  if (n >= 10000) {
    final v = (n / 10000).toStringAsFixed(1);
    return '${v.endsWith('.0') ? v.substring(0, v.length - 2) : v}万';
  }
  return '$n';
}

/// 播放模式图标（沿用现有图标资源，枚举语义与文案完全不变）。
IconData playModeIcon(PlayMode m) {
  switch (m) {
    case PlayMode.sequential:
      return Icons.list_alt_outlined; // 顺序播放
    case PlayMode.loop:
      return Icons.repeat_outlined;
    case PlayMode.repeatOne:
      return Icons.repeat_one_outlined;
    case PlayMode.shuffle:
      return Icons.shuffle_outlined;
  }
}

/// 播放模式文案。
String playModeLabel(PlayMode m) {
  switch (m) {
    case PlayMode.sequential:
      return '顺序播放';
    case PlayMode.loop:
      return '列表循环';
    case PlayMode.repeatOne:
      return '单曲循环';
    case PlayMode.shuffle:
      return '随机播放';
  }
}

/// 通用「确认」弹窗：中性底色 + 大圆角 + 品牌红文字按钮。返回 true 表示确认。
Future<bool> showConfirmDialog(
  BuildContext context, {
  required AppStyle style,
  required String title,
  required String message,
  String confirmText = '确定',
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
      child: AMGlass(
        kind: AMGlassKind.sheet,
        animateAppearance: true,
        padding: const EdgeInsets.fromLTRB(24, 22, 24, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: TextStyle(
                    color: style.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: 10),
            Text(message,
                style: TextStyle(color: style.textSecondary, fontSize: 13)),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                    onPressed: () => Navigator.of(ctx).pop(false),
                    child: Text('取消',
                        style: TextStyle(color: style.textSecondary))),
                TextButton(
                    onPressed: () => Navigator.of(ctx).pop(true),
                    child: Text(confirmText,
                        style: TextStyle(
                            color: style.accent,
                            fontSize: 13,
                            fontWeight: FontWeight.w600))),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  return ok == true;
}

/// 轻量操作反馈浮层（规则见 AGENT.md）：floating SnackBar、无手动关闭按钮，
/// 成功约 2.6s / 失败约 3.6s 后自动平滑消失。
/// 中性底 + 主色文字，成功/失败仅以图标颜色区分；文案规则与时长不变。
SnackBar buildAppSnackBar(AppStyle style, String msg, {bool success = true}) {
  return SnackBar(
    // SnackBar 自身透明，玻璃材质由 content 内的 AMGlass 承担：
    // Theme 无法塞进 BackdropFilter，只有自定义 widget 能真正模糊背景。
    content: AMGlass(
      kind: AMGlassKind.card,
      animateAppearance: true,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Icon(
              success
                  ? Icons.check_circle_rounded
                  : Icons.error_outline_rounded,
              color: success ? style.accent : Colors.red.shade400,
              size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(msg,
                style: TextStyle(
                    color: style.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    ),
    behavior: SnackBarBehavior.floating,
    backgroundColor: Colors.transparent,
    elevation: 0,
    duration: Duration(milliseconds: success ? 2600 : 3600),
  );
}

void showAppToast(BuildContext context, WidgetRef ref, String msg,
    {bool success = true}) {
  final style = kStyles[ref.read(styleIndexProvider)];
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(buildAppSnackBar(style, msg, success: success));
}

/// 异常 → 失败提示：ApiException 展示服务端业务文案，其余给通用兜底。
void showErrorToast(BuildContext context, WidgetRef ref, Object e) =>
    showAppToast(context, ref, e is ApiException ? e.userMessage : '操作失败，请稍后重试',
        success: false);
