import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import '../core/constants.dart';
import '../core/errors.dart';
import 'app_config.dart';
import 'mock_interceptor.dart';
import 'models.dart';
import 'throttle_interceptor.dart';

/// 类型化音乐平台 API 客户端，封装 Dio、cookie 注入与错误归一化。
/// 仅做 HTTP 与 JSON 层，不持有业务状态。
class NcmApi {
  final Dio _dio;
  String? _cookie;

  /// 登录态失效回调：当 checkCode=true 的接口返回 301（需要登录）时触发，
  /// 由认证层注册，用于统一把全局登录态翻成「未登录」并跳登录页。
  void Function()? onUnauthorized;

  /// 参数缺省时读取 AppConfig（main 在任何请求前已 load 完成），
  /// 支持通过配置文件 / --dart-define 灵活切换 API 地址与密钥。
  /// [useMock] 优先级高于编译期 kUseMock：单测无法吃 --dart-define，
  /// 显式传 true 即可在测试中启用 mock；默认跟随 dart-define USE_MOCK。
  NcmApi(
      {String? baseUrl,
      String? apiKey,
      int? connectTimeoutMs,
      int? receiveTimeoutMs,
      bool useMock = kUseMock})
      : _dio = Dio(BaseOptions(
          baseUrl: baseUrl ?? AppConfig.instance.baseUrl,
          connectTimeout: Duration(
              milliseconds:
                  connectTimeoutMs ?? AppConfig.instance.connectTimeoutMs),
          receiveTimeout: Duration(
              milliseconds:
                  receiveTimeoutMs ?? AppConfig.instance.receiveTimeoutMs),
          headers: {
            'User-Agent': 'Mozilla/5.0 (Flutter ncm-client)',
            // 网关鉴权预留：apiKey 非空时自动附加。
            if ((apiKey ?? AppConfig.instance.apiKey).isNotEmpty)
              'X-API-Key': apiKey ?? AppConfig.instance.apiKey,
          },
        )) {
    // 拦截器顺序即执行顺序：
    // 1) MockInterceptor（仅 USE_MOCK=1）：命中即短路，绝不拖慢/出网；
    // 2) ThrottleInterceptor：真实模式的频率闸门，防调试高频触发风控；
    // 3) LogInterceptor：日志。
    if (useMock) _dio.interceptors.add(MockInterceptor());
    _dio.interceptors.add(ThrottleInterceptor());
    _dio.interceptors.add(LogInterceptor(
      requestBody: false,
      responseBody: false,
    ));
  }

  void setCookie(String? c) => _cookie = (c == null || c.isEmpty) ? null : c;
  String? get cookie => _cookie;

  /// 运行时切换 API 地址（登录页设置面板保存后调用，立即生效）。
  void setBaseUrl(String url) => _dio.options.baseUrl = url;

  Map<String, dynamic> _params(Map<String, dynamic>? params) {
    final q = <String, dynamic>{};
    // 关键参数必须排在 query 最前：ids 等业务参数可能很长（批量歌曲详情），
    // 个别网关对超长 query 截断时会丢弃尾部参数——sharecode/cookie 若排在
    // 后面被截掉，网关直接 403/未登录。所以鉴权类参数永远在前。
    // WorkBuddy 托管网关分享码：非空时每个请求都带上，否则网关 403。
    // 读 AppConfig 单例而非构造时快照，登录页保存新地址后立即生效。
    if (AppConfig.instance.shareCode.isNotEmpty) {
      q['sharecode'] = AppConfig.instance.shareCode;
    }
    if (_cookie != null) q['cookie'] = _cookie;
    if (params != null) q.addAll(params);
    return q;
  }

  /// [checkCode] 为 false 时不把非 200 code 当异常抛出，
  /// 用于二维码登录轮询等有「中间状态码」的端点（801/802/800/803）。
  /// [bustCache] 为 true 时附带 timestamp 破除 HTTP 缓存——服务端部署在
  /// Vercel，GET 响应带 Cache-Control: max-age=120，同一 URL 会被浏览器/
  /// 边缘节点缓存。仅「必须实时」的端点需要破缓存（如二维码 key、播放
  /// 地址）；内容类接口（发现页/歌单/搜索等）不带 timestamp，让边缘缓存
  /// 命中，免费服务器不被重复回源拖慢。
  Future<Map<String, dynamic>> get(String path,
      [Map<String, dynamic>? params,
      bool checkCode = true,
      bool bustCache = false]) async {
    final q = _params(params);
    if (bustCache) q['timestamp'] = DateTime.now().millisecondsSinceEpoch;
    try {
      final resp = await _dio.get(path, queryParameters: q);
      return _normalize(resp.data, checkCode: checkCode);
    } on DioException catch (e) {
      throw ApiException(e.response?.statusCode, _serverMessage(e));
    }
  }

  /// api-enhanced 要求 POST 带 timestamp 防止缓存（POST 不走边缘缓存，
  /// 保持恒带即可，量小不是慢的来源）。
  /// [checkCode] 同 get：二维码轮询等中间态端点需传 false。
  Future<Map<String, dynamic>> post(String path,
      [Map<String, dynamic>? params, bool checkCode = true]) async {
    final q = _params(params)
      ..['timestamp'] = DateTime.now().millisecondsSinceEpoch;
    try {
      final resp = await _dio.post(path, queryParameters: q);
      return _normalize(resp.data, checkCode: checkCode);
    } on DioException catch (e) {
      throw ApiException(e.response?.statusCode, _serverMessage(e));
    }
  }

  /// 从 HTTP 层异常里提取服务端返回的业务错误消息（如「验证码错误」），
  /// 提取不到再按状态码给中文兜底——避免 dio 的英文原始文案漏到 UI。
  String _serverMessage(DioException e) {
    final d = e.response?.data;
    if (d is Map) {
      final m = d['message'] ?? d['msg'];
      if (m != null && m.toString().isNotEmpty) return m.toString();
    }
    final status = e.response?.statusCode ?? 0;
    if (status == 400) return '请求参数有误';
    if (status == 401) return '未登录或登录已失效';
    if (status == 429) return '请求过于频繁，请稍后再试';
    if (status >= 500) return '服务暂时不可用，请稍后再试';
    return '网络请求失败';
  }

  Map<String, dynamic> _normalize(dynamic data, {bool checkCode = true}) {
    if (data is! Map<String, dynamic>) {
      throw const ApiException(null, '返回数据格式异常');
    }
    final code = data['code'];
    if (checkCode && code is int && code != 200) {
      if (code == 301) onUnauthorized?.call();
      throw ApiException(code, (data['message'] ?? '请求失败').toString());
    }
    return data;
  }

  // ---- 业务端点（类型化封装） ----

  Future<List<BannerItem>> banners() async {
    final d = await get('/banner', {'type': 0});
    final list = d['banners'] as List? ?? [];
    return list.map((e) => BannerItem.fromJson(e)).toList();
  }

  /// 单曲搜索。必须用 /cloudsearch（新接口）而非旧 /search：
  /// 旧接口的 album 不返回 picUrl（只给一个指向网易云默认灰图的
  /// img1v1Url），导致搜索列表封面全部回退到本地占位图；
  /// /cloudsearch 返回完整 al.picUrl/ar/dt/fee，与 Song.fromJson
  /// 已兼容的 al/ar/dt 命名对齐。
  Future<List<Song>> search(String keyword, {int limit = 30}) async {
    final d = await get('/cloudsearch', {'keywords': keyword, 'limit': limit});
    final list = (d['result']?['songs'] as List? ?? []);
    return list.map((e) => Song.fromJson(e)).toList();
  }

  /// 歌单搜索（/cloudsearch type=1000）：无需登录。
  /// 返回项含 name/coverImgUrl/trackCount/playCount，Playlist.fromJson
  /// 可直接解析；与单曲搜索共用同一个新接口。
  Future<List<Playlist>> searchPlaylists(String keyword, {int limit = 30}) async {
    final d = await get('/cloudsearch', {
      'keywords': keyword,
      'type': 1000,
      'limit': limit,
    });
    final list = d['result']?['playlists'] as List? ?? [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(Playlist.fromJson)
        .toList();
  }

  /// 发现页「推荐歌单」（/personalized）。[bustCache] 供下拉刷新时穿透
  /// 边缘缓存取最新；日常加载不带，走 max-age=120 缓存。
  Future<List<Playlist>> personalizedPlaylists({bool bustCache = false}) async {
    final d = await get('/personalized', null, true, bustCache);
    final list = (d['result'] as List? ?? []);
    return list.map((e) => Playlist.fromJson(e)).toList();
  }

  /// 每日推荐歌单（需登录）：/recommend/resource 返回 recommend[]。
  /// 未登录/失败由调用方容错（301 等）。
  Future<List<Playlist>> recommendPlaylists({bool bustCache = false}) async {
    final d = await get('/recommend/resource', null, true, bustCache);
    final list = (d['recommend'] as List? ?? []);
    return list.map((e) => Playlist.fromJson(e)).toList();
  }

  /// 每日推荐歌曲（需登录）：/recommend/songs 返回 data.dailySongs[]。
  /// 用于「每日推荐」独立页面；未登录会 301（onUnauthorized 触发统一登出）。
  Future<List<Song>> recommendSongs() async {
    final d = await get('/recommend/songs');
    final list = (d['data']?['dailySongs'] as List? ?? []);
    return list.map((e) => Song.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// 全部歌单分类名列表：/playlist/catlist 的 sub[]（无需登录）。
  Future<List<String>> playlistCategories() async {
    final d = await get('/playlist/catlist');
    final subs = d['sub'] as List? ?? [];
    return subs
        .map((e) => (e['name'] ?? '').toString())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  /// 分类下的热门歌单：/top/playlist（order=hot），offset 翻页（无需登录）。
  /// cat 为空 = 全部。
  Future<List<Playlist>> topPlaylists(
      {String? cat, int offset = 0, int limit = 30}) async {
    final d = await get('/top/playlist', {
      'order': 'hot',
      'limit': limit,
      'offset': offset,
      if (cat != null && cat.isNotEmpty) 'cat': cat,
    });
    final list = d['playlists'] as List? ?? [];
    return list.map((e) => Playlist.fromJson(e)).toList();
  }

  Future<List<Ranking>> rankings({bool bustCache = false}) async {
    final d = await get('/toplist', null, true, bustCache);
    final list = (d['list'] as List? ?? []);
    return list.map((e) => Ranking.fromJson(e)).toList();
  }

  /// 新歌速递（无需登录），picUrl 在条目上，艺术家/时长在 song 内。
  Future<List<Song>> newSongs({bool bustCache = false}) async {
    final d = await get('/personalized/newsong', null, true, bustCache);
    final list = (d['result'] as List? ?? []);
    return list.map((e) {
      final song = e['song'] as Map<String, dynamic>? ?? <String, dynamic>{};
      return Song.fromJson(<String, dynamic>{
        'id': e['id'] ?? song['id'] ?? 0,
        'name': e['name'] ?? song['name'] ?? '',
        'album': <String, dynamic>{
          'picUrl': e['picUrl'] ?? song['album']?['picUrl'] ?? ''
        },
        'artists': song['artists'] ?? <dynamic>[],
        'duration': song['duration'] ?? 0,
        'fee': song['fee'] ?? 0,
      });
    }).toList();
  }

  /// 热搜关键词榜。/search/hot/detail 返回 data[].searchWord；
  /// 兼容旧版 /search/hot 的 result.hots[].first 结构。
  Future<List<String>> hotSearch() async {
    final d = await get('/search/hot/detail');
    final list = (d['data'] as List? ?? d['result']?['hots'] as List? ?? []);
    return list
        .map((e) =>
            (e is Map ? (e['searchWord'] ?? e['first'] ?? '') : e).toString())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  /// 当前登录用户资料（未登录返回空 profile）。
  Future<UserProfile> userAccount() async {
    final d = await get('/user/account');
    final p = d['profile'] as Map<String, dynamic>?;
    if (p == null)
      return const UserProfile(userId: 0, nickname: '', avatarUrl: '');
    return UserProfile(
      userId: p['userId'] ?? 0,
      nickname: (p['nickname'] ?? '').toString(),
      avatarUrl: (p['avatarUrl'] ?? '').toString(),
    );
  }

  /// 用户自己创建的歌单：/user/playlist 返回「创建 + 收藏」合集，
  /// 这里过滤 userId == uid 的条目（含「我喜欢的音乐」）。需登录 cookie。
  /// [bustCache]：新建/删除/改名歌单后重拉列表时传 true——否则 GET 命中
  /// 服务端 120 秒边缘缓存，会看到「操作成功但列表没变」的旧数据。
  Future<List<Playlist>> createdPlaylists(int uid,
      {bool bustCache = false}) async {
    final d = await get('/user/playlist', {'uid': uid}, true, bustCache);
    final list = d['playlist'] as List? ?? [];
    return list
        .whereType<Map<String, dynamic>>()
        .where((p) => (p['userId'] ?? p['creator']?['userId']) == uid)
        .map((e) => Playlist.fromJson(e))
        .toList();
  }

  /// 用户收藏（别人创建）的歌单：/user/playlist 中 creator.userId != uid 的条目。
  Future<List<Playlist>> subscribedPlaylists(int uid) async {
    final d = await get('/user/playlist', {'uid': uid});
    final list = d['playlist'] as List? ?? [];
    return list
        .whereType<Map<String, dynamic>>()
        .where((p) {
          final creator = p['creator'];
          final creatorId = p['userId'] ??
              (creator is Map<String, dynamic> ? creator['userId'] : null);
          return creatorId is int && creatorId != uid;
        })
        .map((e) => Playlist.fromJson(e))
        .toList();
  }

  /// 歌单详情：一次拿到元信息（收藏用）与完整曲目。
  Future<PlaylistDetail> playlistDetail(int id) async {
    final d = await get('/playlist/detail', {'id': id});
    final p = d['playlist'] as Map<String, dynamic>? ?? <String, dynamic>{};
    final tracks = p['tracks'] as List? ?? d['songs'] as List? ?? [];
    return PlaylistDetail(
      playlist: Playlist.fromJson(p),
      tracks: tracks.map((e) => Song.fromJson(e)).toList(),
    );
  }

  /// 专辑详情：一次拿到专辑元信息与完整曲目（/album）。
  /// 兼容 songs 字段缺失时回落到 album 内嵌曲目的少数网关实现。
  Future<AlbumDetail> albumDetail(int id) async {
    final d = await get('/album', {'id': id});
    final a = d['album'] as Map<String, dynamic>? ?? <String, dynamic>{};
    final songs = d['songs'] as List? ?? a['songs'] as List? ?? [];
    return AlbumDetail(
      album: AlbumInfo.fromJson(a),
      songs:
          songs.map((e) => Song.fromJson(e as Map<String, dynamic>)).toList(),
    );
  }

  /// 喜欢/取消喜欢歌曲（写入平台「我喜欢的音乐」，需登录）。
  /// like=true 收藏，like=false 取消；成功返回 code 200。
  Future<void> likeSong(int id, {required bool like}) async {
    await post('/like', {'id': id, 'like': like});
  }

  /// 收藏/取消收藏专辑（需登录）。t=1 收藏，t=2 取消。
  /// 端点名为 /album/sub（不是 /playlist/subscribe 那种 /xxx/subscribe）：
  /// 网关无 /album/subscribe 路由，POST 会返回 404 HTML，前端只会看到
  /// 兜底文案「网络请求失败」。
  /// 与歌单收藏同构：重复操作由调用方按 501/502 容忍为幂等成功。
  Future<void> subscribeAlbum(int id, {required bool subscribe}) async {
    await post('/album/sub', {'id': id, 't': subscribe ? 1 : 2});
  }

  /// 收藏的专辑列表（需登录）：/album/sublist 的 data[]。
  /// 重拉时必须破缓存——该端点是 GET，服务端会缓存 120 秒，否则会出现
  /// 「收藏成功但列表没变」。
  Future<List<AlbumInfo>> subscribedAlbums({bool bustCache = false}) async {
    final d = await get('/album/sublist', {'limit': 200}, true, bustCache);
    final list = d['data'] as List? ?? [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(AlbumInfo.fromJson)
        .toList();
  }

  /// 收藏/取消收藏歌单（需登录）。t=1 收藏，t=2 取消。
  /// 业务码：502=已收藏过（重复收藏），501=未收藏过（重复取消）——幂等场景由调用方容忍。
  Future<void> subscribePlaylist(int id, {required bool subscribe}) async {
    await post('/playlist/subscribe', {'id': id, 't': subscribe ? 1 : 2});
  }

  /// 创建歌单（需登录）：POST /playlist/create，成功返回新歌单 id。
  Future<int> createPlaylist(String name, {bool privacy = false}) async {
    final d = await post('/playlist/create', {
      'name': name,
      'privacy': privacy ? 10 : 0,
    });
    final id = d['id'];
    if (id is int) return id;
    final p = d['playlist'];
    if (p is Map<String, dynamic> && p['id'] is int) return p['id'] as int;
    throw const ApiException(null, '创建歌单失败，请稍后重试');
  }

  /// 删除歌单（需登录）：POST /playlist/delete。
  Future<void> deletePlaylist(int id) async {
    await post('/playlist/delete', {'id': id});
  }

  /// 重命名歌单（需登录）：POST /playlist/name/update。
  Future<void> renamePlaylist(int id, String name) async {
    await post('/playlist/name/update', {'id': id, 'name': name});
  }

  /// 添加/移出歌单曲目（需登录）：POST /playlist/tracks。
  /// add=true 添加（op=add），否则移出（op=del）；tracks 为逗号分隔的曲目 id。
  Future<void> updatePlaylistTracks(int pid, List<int> trackIds,
      {required bool add}) async {
    if (trackIds.isEmpty) return;
    await post('/playlist/tracks', {
      'op': add ? 'add' : 'del',
      'pid': pid,
      'tracks': trackIds.join(','),
    });
  }

  /// 当前用户喜欢的歌曲 id 列表（需登录）：/likelist 返回 ids[]。
  Future<List<int>> likeList(int uid) async {
    final d = await get('/likelist', {'uid': uid});
    return (d['ids'] as List? ?? []).whereType<int>().toList();
  }

  /// 批量歌曲详情：/song/detail?ids=a,b,c（供喜欢列表还原 Song 模型）。
  /// ids 过长时分批由调用方控制（URL 长度限制）。
  Future<List<Song>> songsDetail(List<int> ids) async {
    if (ids.isEmpty) return const [];
    final d = await get('/song/detail', {'ids': ids.join(',')});
    return (d['songs'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .map(Song.fromJson)
        .toList();
  }

  /// 获取歌曲播放地址：优先官方音源；非会员播放 VIP 歌曲时官方只返回
  /// null 或试听片段（freeTrialInfo 为对象），此时回退到服务端解灰接口
  /// /song/url/match（api-enhanced 内置多音源匹配，实测可拿到完整 FLAC）。
  ///
  /// 说明：
  /// - 会员/免费歌曲（url 非空且无试听标记）直接走官方源，不产生额外请求；
  /// - 解灰音质由音源方决定，level 档位不生效；
  /// - 兜底是尽力而为——全部音源匹配失败时服务端会因空指针 bug 返回
  ///   code 500（msg 为 "Cannot read properties of null"），这里统一吞掉
  ///   兜底阶段的异常并返回 null，由播放层转成「暂无可用音源」提示，
  ///   官方音源请求阶段的异常仍按原样向上抛。
  /// Web 端页面走 HTTPS：接口返回的 http 音源会被浏览器判为混合内容
  /// 直接拦掉（控制台报 "insecure audio file"），这里统一升级为 https。
  /// 126 CDN 的 https 直链可用，升级不损失音质。
  String _secureAudioUrl(String url) {
    if (!kIsWeb || !url.startsWith('http://')) return url;
    return url.replaceFirst('http://', 'https://');
  }

  Future<String?> songUrl(int id, {String level = 'standard'}) async {
    // 1) 官方音源（播放地址会过期，必须破缓存拿最新）
    final d = await get('/song/url/v1', {'id': id, 'level': level}, true, true);
    final list = (d['data'] as List? ?? []);
    final first = list.isNotEmpty && list.first is Map<String, dynamic>
        ? list.first as Map<String, dynamic>
        : null;
    final url = first?['url'] as String?;
    final isTrial = first?['freeTrialInfo'] is Map; // 试听片段标记
    if (url != null && url.isNotEmpty && !isTrial) return _secureAudioUrl(url);

    // 2) 解灰兜底（仅官方源不可用时触发）
    try {
      final m = await get('/song/url/match', {'id': id}, true, true);
      final data = m['data'];
      // 成功时 data 为直链字符串（api-enhanced）；兼容 data 为对象的变体，
      // 以及 data 为数组的普通网关（复用 /song/url 的 data[] 结构）——
      // 数组形态若仍是试听片段（freeTrialInfo 非空）则视为兜底失败：
      // 播 30 秒又断，比直接提示无音源更糟。
      if (data is String && data.startsWith('http')) {
        return _secureAudioUrl(data);
      }
      if (data is Map) {
        final u = data['url'] as String?;
        if (u != null && u.startsWith('http')) return _secureAudioUrl(u);
      }
      if (data is List &&
          data.isNotEmpty &&
          data.first is Map<String, dynamic>) {
        final item = data.first as Map<String, dynamic>;
        final u = item['url'] as String?;
        if (u != null && u.isNotEmpty && item['freeTrialInfo'] == null) {
          return _secureAudioUrl(u);
        }
      }
    } on ApiException {
      // 匹配失败 / 服务端解灰 bug：视为无可用兜底音源。
    }
    return null;
  }

  Future<Lyric> lyric(int id) async {
    final d = await get('/lyric', {'id': id});
    return Lyric.fromJson(d);
  }

  Future<void> dailySignin({int type = 0}) async {
    await post('/daily_signin', {'type': type});
  }

  /// 歌曲评论（/comment/music，无需登录即可读）：热门与最新两套数据。
  /// [hot]=true 取 hotComments（一次性返回、不分页）；
  /// [hot]=false 取 comments 按 [offset] 翻页，[hasMore] 由响应的 more 决定。
  /// 评论属内容类接口，走边缘缓存（不加 timestamp）。
  Future<CommentPage> songComments(int id,
      {bool hot = false, int limit = 20, int offset = 0}) async {
    final d = await get(
        '/comment/music', {'id': id, 'limit': limit, 'offset': offset});
    final total = d['total'] ?? 0;
    final list = (hot ? d['hotComments'] : d['comments']) as List? ?? [];
    final comments =
        list.whereType<Map<String, dynamic>>().map(Comment.fromJson).toList();
    // 热门评论为固定集合，无 more 翻页；最新评论按 more 字段翻页。
    final hasMore = hot ? false : (d['more'] == true);
    return CommentPage(total: total, comments: comments, hasMore: hasMore);
  }

  // ---- 播客（/dj/*，公开收听内容） ----

  /// 推荐播客：/dj/recommend 的 djRadios[]（无需登录）。
  Future<List<Podcast>> recommendPodcasts({bool bustCache = false}) async {
    final d = await get('/dj/recommend', null, true, bustCache);
    return _podcastList(d['djRadios']);
  }

  /// 热门播客：/dj/hot 的 djRadios[]，支持 limit/offset 翻页（无需登录）。
  Future<List<Podcast>> hotPodcasts(
      {int limit = 30, int offset = 0, bool bustCache = false}) async {
    final d = await get('/dj/hot', {'limit': limit, 'offset': offset}, true,
        bustCache);
    return _podcastList(d['djRadios']);
  }

  /// 播客搜索：/cloudsearch type=1009 的 result.djRadios[]（无需登录）。
  Future<List<Podcast>> searchPodcasts(String keyword,
      {int limit = 30, int offset = 0}) async {
    final d = await get('/cloudsearch', {
      'keywords': keyword,
      'type': 1009,
      'limit': limit,
      'offset': offset,
    });
    return _podcastList(d['result']?['djRadios']);
  }

  /// 播客分类：/dj/catelist 的 categories[]（无需登录，固定 19 个）。
  Future<List<PodcastCategory>> podcastCategories() async {
    final d = await get('/dj/catelist');
    final list = d['categories'] as List? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(PodcastCategory.fromJson)
        .toList();
  }

  /// 分类下的播客：/dj/recommend/type 的 djRadios[]。
  /// 注意：该端点忽略 limit/offset，每个分类固定返回约 10 个，无法翻页。
  Future<List<Podcast>> podcastsByCategory(int type,
      {int limit = 30}) async {
    final d = await get('/dj/recommend/type', {'type': type, 'limit': limit});
    return _podcastList(d['djRadios']);
  }

  /// 播客详情：/dj/detail 的 data（含 subed 订阅态，需登录才有真实值）。
  Future<PodcastDetail> podcastDetail(int rid) async {
    final d = await get('/dj/detail', {'rid': rid});
    final data = d['data'] as Map<String, dynamic>? ?? <String, dynamic>{};
    return PodcastDetail.fromJson(data);
  }

  /// 播客节目列表：/dj/program 的 count + programs[]。
  /// [asc]=false 按最新在前，true 按最早在前。
  Future<EpisodePage> podcastPrograms(int rid,
      {int limit = 30, int offset = 0, bool asc = false}) async {
    final d = await get('/dj/program', {
      'rid': rid,
      'limit': limit,
      'offset': offset,
      'asc': asc,
    });
    final list = d['programs'] as List? ?? [];
    final episodes = list
        .whereType<Map<String, dynamic>>()
        .map((e) => Episode.fromJson(e, fallbackPodcastId: rid))
        .toList();
    return EpisodePage(total: d['count'] ?? 0, episodes: episodes);
  }

  /// 订阅/取消订阅播客（需登录）。t=1 订阅，t=0 取消。
  /// 业务码 501/502 表示服务端状态已一致，由调用方按幂等成功处理。
  Future<void> subscribePodcast(int rid, {required bool subscribe}) async {
    await post('/dj/sub', {'rid': rid, 't': subscribe ? 1 : 0});
  }

  /// 已订阅的播客列表（需登录）：/dj/sublist 的 djRadios[]。
  /// 重拉必须破缓存，否则会「订阅成功但列表没变」。
  Future<List<Podcast>> subscribedPodcasts({bool bustCache = true}) async {
    final d = await get('/dj/sublist', {'limit': 200}, true, bustCache);
    return _podcastList(d['djRadios']);
  }

  List<Podcast> _podcastList(dynamic raw) {
    final list = raw as List? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(Podcast.fromJson)
        .toList();
  }
}
