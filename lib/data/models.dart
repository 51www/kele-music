// 数据模型。手写 fromJson（不依赖代码生成），保证 clone 后无需 build_runner 即可编译。

int _lastLocalId = 0;

/// 本地资源（「本地」页签的歌单 / 导入曲目）专用 id 生成：负值微秒时间戳，
/// 与云端（网易云）正数 id 空间天然隔离，永不冲突。
///
/// 必须严格单调递减：批量导入会在同一毫秒内连续生成多个 id。旧的
/// 「毫秒 * 10 + 序号 % 10」在一个毫秒内只能给出 10 个不重复值，第 11 个起
/// 与前面的 id 撞车，被 addSongs 的 id 去重静默丢弃——这正是「选 20 多首
/// 只导入 10 首」的根因。
int nextLocalMediaId() {
  final now = -DateTime.now().microsecondsSinceEpoch;
  _lastLocalId = now < _lastLocalId ? now : _lastLocalId - 1;
  return _lastLocalId;
}

class Artist {
  final int id;
  final String name;
  const Artist({required this.id, required this.name});
  factory Artist.fromJson(Map<String, dynamic> j) =>
      Artist(id: j['id'] ?? 0, name: (j['name'] ?? '').toString());
}

class Album {
  final int id;
  final String name;
  final String picUrl;
  const Album({required this.id, required this.name, required this.picUrl});
  factory Album.fromJson(Map<String, dynamic> j) => Album(
        id: j['id'] ?? 0,
        name: (j['name'] ?? '').toString(),
        picUrl: (j['picUrl'] ?? j['blurPicUrl'] ?? '').toString(),
      );
}

class Song {
  final int id;
  final String name;
  final List<Artist> artists;
  final Album album;
  final int duration; // 毫秒
  final int fee;
  final String? url;

  const Song({
    required this.id,
    required this.name,
    required this.artists,
    required this.album,
    required this.duration,
    required this.fee,
    this.url,
  });

  /// 兼容两种字段命名：
  /// 搜索结果用 album/artists/duration；歌单详情用 al/ar/dt。
  factory Song.fromJson(Map<String, dynamic> j) {
    final albumJson =
        (j['album'] ?? j['al']) as Map<String, dynamic>? ?? <String, dynamic>{};
    final artistsJson = (j['artists'] ?? j['ar']) as List? ?? <dynamic>[];
    return Song(
      id: j['id'] ?? 0,
      name: (j['name'] ?? '').toString(),
      artists: artistsJson
          .map((a) => Artist.fromJson(a as Map<String, dynamic>))
          .toList(),
      album: Album.fromJson(albumJson),
      duration: j['duration'] ?? j['dt'] ?? 0,
      fee: j['fee'] ?? 0,
      url: j['url'] as String?,
    );
  }

  String get coverUrl => album.picUrl;
  String get artistName =>
      artists.map((a) => a.name).where((n) => n.isNotEmpty).join(' / ');
  bool get isVip => fee == 1;

  /// 从本地音频文件路径构造 Song（「本地」页签导入用）。
  /// [displayName] 为设备上的原始文件名：目录扫描会把文件复制进应用内并
  /// 用哈希命名，此时必须传原始文件名，否则歌名会显示成哈希串。
  /// 文件名按「标题 - 歌手」惯例解析（无分隔则歌手显示「本地音乐」）。
  /// duration 未知置 0：播放器装载成功后由 handler 用实测时长回填媒体通知。
  factory Song.fromLocalFilePath(String filePath, {String? displayName}) {
    final sourceName = (displayName != null && displayName.isNotEmpty)
        ? displayName
        : filePath.split(RegExp(r'[\\/]')).last;
    var title = sourceName.contains('.')
        ? sourceName.substring(0, sourceName.lastIndexOf('.'))
        : sourceName;
    var artist = '本地音乐';
    final dash = title.indexOf(' - ');
    if (dash > 0 && dash < title.length - 3) {
      final stem = title;
      title = stem.substring(0, dash).trim();
      artist = stem.substring(dash + 3).trim();
    }
    return Song(
      id: nextLocalMediaId(),
      name: title.isEmpty ? sourceName : title,
      artists: [Artist(id: -1, name: artist)],
      album: const Album(id: -1, name: '本地音乐', picUrl: ''),
      duration: 0,
      fee: 0,
      // 统一存 file:// URI：urlResolver 命中后可直接交给 _loadSource。
      url: Uri.file(filePath).toString(),
    );
  }

  /// 序列化（播放历史等本地持久化用）；fromJson 可直接还原。
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'duration': duration,
        'fee': fee,
        'url': url,
        'album': {
          'id': album.id,
          'name': album.name,
          'picUrl': album.picUrl,
        },
        'artists': artists.map((a) => {'id': a.id, 'name': a.name}).toList(),
      };
}

class Playlist {
  final int id;
  final String name;
  final String coverImgUrl;
  final int trackCount;
  final int playCount;

  /// 特殊歌单标记（/user/playlist 返回）：5 = 「我喜欢的音乐」。
  /// 用于把收藏的喜欢列表从「创建」页签中排除、固定展示在「收藏」页签。
  final int specialType;
  const Playlist({
    required this.id,
    required this.name,
    required this.coverImgUrl,
    required this.trackCount,
    required this.playCount,
    this.specialType = 0,
  });
  factory Playlist.fromJson(Map<String, dynamic> j) => Playlist(
        id: j['id'] ?? 0,
        name: (j['name'] ?? '').toString(),
        coverImgUrl: (j['coverImgUrl'] ?? j['picUrl'] ?? '').toString(),
        trackCount: j['trackCount'] ?? 0,
        playCount: j['playCount'] ?? 0,
        specialType: j['specialType'] ?? 0,
      );

  bool get isLikedSongs => specialType == 5;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'coverImgUrl': coverImgUrl,
        'trackCount': trackCount,
        'playCount': playCount,
        'specialType': specialType,
      };
}

/// 歌单详情：元信息 + 完整曲目列表（/playlist/detail 一次返回）。
class PlaylistDetail {
  final Playlist playlist;
  final List<Song> tracks;
  const PlaylistDetail({required this.playlist, required this.tracks});
}

/// 专辑元信息（/album 的 album 字段）。
/// 与歌单不同，专辑是「有发行信息的作品」：艺人、发行日期、厂牌、简介
/// 都是真实元数据，供 Hero 与简介使用；歌单则用播放量口径描述。
class AlbumInfo {
  final int id;
  final String name;
  final String picUrl;
  final String artistName;
  final String company;
  final String description;
  final int publishTime; // 毫秒时间戳；0 = 未知
  final int size; // 曲目数
  final String subType; // 录音室专辑 / EP / 单曲等

  const AlbumInfo({
    required this.id,
    required this.name,
    required this.picUrl,
    required this.artistName,
    required this.company,
    required this.description,
    required this.publishTime,
    required this.size,
    required this.subType,
  });

  factory AlbumInfo.fromJson(Map<String, dynamic> j) {
    // 专辑详情（/album）用单对象 artist，收藏列表（/album/sublist）与
    // 搜索（/cloudsearch type=10）用 artists 数组，两种形态都要能解析。
    final artist = j['artist'] as Map<String, dynamic>?;
    final artists = j['artists'] as List?;
    final firstArtist = (artists != null &&
            artists.isNotEmpty &&
            artists.first is Map)
        ? artists.first as Map
        : null;
    return AlbumInfo(
      id: (j['id'] as num?)?.toInt() ?? 0,
      name: (j['name'] ?? '').toString(),
      picUrl: (j['picUrl'] ?? j['blurPicUrl'] ?? '').toString(),
      artistName: (artist?['name'] ?? firstArtist?['name'] ?? '').toString(),
      company: (j['company'] ?? '').toString(),
      description: (j['description'] ?? '').toString(),
      publishTime: (j['publishTime'] as num?)?.toInt() ?? 0,
      size: (j['size'] as num?)?.toInt() ?? 0,
      subType: (j['subType'] ?? j['type'] ?? '').toString(),
    );
  }

  /// 序列化（本机收藏持久化用）；fromJson 可直接还原。
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'picUrl': picUrl,
        'artist': {'name': artistName},
        'company': company,
        'description': description,
        'publishTime': publishTime,
        'size': size,
        'subType': subType,
      };

  /// 发行日期：字段缺失或异常时给可读兜底，不把原始时间戳漏到 UI。
  String get publishLabel {
    if (publishTime <= 0) return '发行时间未知';
    try {
      final d = DateTime.fromMillisecondsSinceEpoch(publishTime);
      return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';
    } catch (_) {
      return '发行时间未知';
    }
  }
}

/// 专辑详情：元信息 + 完整曲目列表（/album 一次返回）。
class AlbumDetail {
  final AlbumInfo album;
  final List<Song> songs;
  const AlbumDetail({required this.album, required this.songs});
}

/// 本地歌单（「本地」页签）：设备本地音频文件的歌单，仅存本机 LocalStore，
/// 与登录态无关。曲目内嵌 Song 序列化（url 为 file:// 本地路径）。
class LocalPlaylist {
  final int id;
  final String name;
  final List<Song> songs;
  const LocalPlaylist(
      {required this.id, required this.name, required this.songs});
  factory LocalPlaylist.fromJson(Map<String, dynamic> j) => LocalPlaylist(
        id: j['id'] ?? 0,
        name: (j['name'] ?? '').toString(),
        songs: (j['songs'] as List? ?? [])
            .map((e) => Song.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'songs': songs.map((s) => s.toJson()).toList(),
      };
}

class BannerItem {
  final String imageUrl;
  final String? title;
  final String? typeTitle;
  final String? url;
  const BannerItem({
    required this.imageUrl,
    this.title,
    this.typeTitle,
    this.url,
  });
  factory BannerItem.fromJson(Map<String, dynamic> j) => BannerItem(
        imageUrl: (j['imageUrl'] ?? j['pic'] ?? '').toString(),
        title: j['title'] as String?,
        typeTitle: j['typeTitle'] as String?,
        url: j['url'] as String?,
      );
}

class Ranking {
  final int id;
  final String name;
  final String coverImgUrl;
  final String updateFrequency;
  const Ranking({
    required this.id,
    required this.name,
    required this.coverImgUrl,
    required this.updateFrequency,
  });
  factory Ranking.fromJson(Map<String, dynamic> j) => Ranking(
        id: j['id'] ?? 0,
        name: (j['name'] ?? '').toString(),
        coverImgUrl: (j['coverImgUrl'] ?? j['picUrl'] ?? '').toString(),
        updateFrequency: (j['updateFrequency'] ?? '').toString(),
      );

  /// 序列化（发现页本地缓存用）；fromJson 可直接还原。
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'coverImgUrl': coverImgUrl,
        'updateFrequency': updateFrequency,
      };
}

class Lyric {
  final String? text;
  final String? trans;
  const Lyric({this.text, this.trans});
  factory Lyric.fromJson(Map<String, dynamic> j) => Lyric(
        text: (j['lrc']?['lyric'] as String?) ?? (j['lyric'] as String?),
        trans: (j['tlyric']?['lyric'] as String?),
      );
}

/// 评论排序维度：热门（hotComments）/ 最新（comments 时间倒序）。
enum CommentTab { hot, latest }

/// 单条歌曲评论：字段对网易云 /comment/music 响应做容错解析
/// （user.avatarUrl/nickname、content、time 毫秒时间戳、likedCount、
/// replyCount 任意缺失/类型异常都不抛，降级为空值）。
class Comment {
  final int id;
  final String nickname;
  final String avatarUrl;
  final String content;
  final int time; // 毫秒时间戳
  final int likedCount;
  final int replyCount;
  const Comment({
    required this.id,
    required this.nickname,
    required this.avatarUrl,
    required this.content,
    required this.time,
    required this.likedCount,
    required this.replyCount,
  });

  factory Comment.fromJson(Map<String, dynamic> j) {
    final user = j['user'] as Map<String, dynamic>? ?? <String, dynamic>{};
    final content = j['content'];
    // content 有时为 null（被删除评论），统一降级空串，UI 层显示占位。
    return Comment(
      id: j['commentId'] ?? 0,
      nickname: (user['nickname'] ?? '').toString(),
      avatarUrl: (user['avatarUrl'] ?? '').toString(),
      content: content == null ? '' : content.toString(),
      time: j['time'] ?? 0,
      likedCount: j['likedCount'] ?? 0,
      replyCount: j['replyCount'] ?? 0,
    );
  }
}

/// 一页评论（按 Tab 分页）：总数 + 本页条目 + 是否还有更多。
class CommentPage {
  final int total;
  final List<Comment> comments;
  final bool hasMore;
  const CommentPage(
      {this.total = 0, this.comments = const [], this.hasMore = false});
}

/// 登录用户资料（/user/account）。未登录时为空值实例。
class UserProfile {
  final int userId;
  final String nickname;
  final String avatarUrl;
  const UserProfile({
    required this.userId,
    required this.nickname,
    required this.avatarUrl,
  });

  bool get isEmpty => userId == 0 && nickname.isEmpty;
}

/// 播客（网易云「电台」，/dj/* 系列接口）。
/// 注意：这是公开收听内容，与「创作者工作台」的 voicelist 不是一回事。
class Podcast {
  final int id;
  final String name;
  final String coverUrl;
  final String description;
  final String djName;
  final String djAvatar;
  final int programCount;
  final int subCount;
  final int playCount;
  final String? rcmdText;

  const Podcast({
    required this.id,
    required this.name,
    required this.coverUrl,
    this.description = '',
    this.djName = '',
    this.djAvatar = '',
    this.programCount = 0,
    this.subCount = 0,
    this.playCount = 0,
    this.rcmdText,
  });

  /// 兼容三种来源：/dj/hot、/dj/recommend、/cloudsearch type=1009。
  factory Podcast.fromJson(Map<String, dynamic> j) {
    final dj = j['dj'] as Map<String, dynamic>? ?? <String, dynamic>{};
    return Podcast(
      id: j['id'] ?? 0,
      name: (j['name'] ?? '').toString(),
      coverUrl: (j['picUrl'] ?? j['coverUrl'] ?? j['coverImgUrl'] ?? '')
          .toString(),
      description: (j['desc'] ?? j['description'] ?? '').toString(),
      djName: (dj['nickname'] ?? j['djName'] ?? '').toString(),
      djAvatar: (dj['avatarUrl'] ?? '').toString(),
      programCount: j['programCount'] ?? 0,
      subCount: j['subCount'] ?? j['subscriberCount'] ?? 0,
      playCount: j['playCount'] ?? 0,
      rcmdText: (j['rcmdtext'] ?? j['rcmdText'])?.toString(),
    );
  }

  /// 播客卡副行：主播 · N 期。
  String get subtitle {
    final parts = <String>[
      if (djName.isNotEmpty) djName,
      if (programCount > 0) '$programCount 期',
    ];
    return parts.join(' · ');
  }
}

/// 播客分类（/dj/catelist）：id 用于 /dj/recommend/type 筛选。
class PodcastCategory {
  final int id;
  final String name;
  final String picUrl;
  const PodcastCategory(
      {required this.id, required this.name, this.picUrl = ''});

  factory PodcastCategory.fromJson(Map<String, dynamic> j) => PodcastCategory(
        id: j['id'] ?? 0,
        name: (j['name'] ?? '').toString(),
        picUrl: (j['pic96x96Url'] ?? j['pic56x56Url'] ?? '').toString(),
      );
}

/// 播客详情（/dj/detail）：播客元信息 + 当前账号是否已订阅。
class PodcastDetail {
  final Podcast podcast;
  final bool subed;
  const PodcastDetail({required this.podcast, this.subed = false});

  factory PodcastDetail.fromJson(Map<String, dynamic> j) => PodcastDetail(
        podcast: Podcast.fromJson(j),
        subed: j['subed'] == true,
      );
}

/// 播客单集（/dj/program 的 programs[]，本质是「电台节目」）。
///
/// 两个 id 必须区分：
/// - [programId] 只用于节目维度（详情、评论）；
/// - [mainSongId] 是 /song/url 的入参与播放队列主键。
/// 节目自带 mp3Url 已失效，不能用来播放。
class Episode {
  final int programId;
  final int mainSongId;
  final int podcastId;
  final String podcastName;
  final String name;
  final String coverUrl;
  final int duration; // 毫秒
  final int createTime; // 毫秒
  final int listenerCount;

  const Episode({
    required this.programId,
    required this.mainSongId,
    required this.podcastId,
    required this.podcastName,
    required this.name,
    required this.coverUrl,
    required this.duration,
    required this.createTime,
    this.listenerCount = 0,
  });

  factory Episode.fromJson(Map<String, dynamic> j,
      {int fallbackPodcastId = 0, String fallbackPodcastName = ''}) {
    final song = j['mainSong'] as Map<String, dynamic>? ??
        <String, dynamic>{};
    final radio = j['radio'] as Map<String, dynamic>? ?? <String, dynamic>{};
    final album = song['album'] as Map<String, dynamic>? ?? <String, dynamic>{};
    return Episode(
      programId: j['id'] ?? j['programId'] ?? 0,
      mainSongId: song['id'] ?? j['mainTrackId'] ?? 0,
      podcastId: radio['id'] ?? fallbackPodcastId,
      podcastName:
          (radio['name'] ?? fallbackPodcastName).toString(),
      name: (j['name'] ?? song['name'] ?? '').toString(),
      coverUrl: (j['coverUrl'] ??
              j['blurCoverUrl'] ??
              album['picUrl'] ??
              radio['picUrl'] ??
              '')
          .toString(),
      duration: j['duration'] ?? song['duration'] ?? 0,
      createTime: j['createTime'] ?? 0,
      listenerCount: j['listenerCount'] ?? 0,
    );
  }

  /// 播放队列适配：节目转成 Song，直接复用现有播放内核。
  /// album.id 取负的 podcastId，与真实专辑 id 空间天然隔离。
  Song toSong() => Song(
        id: mainSongId,
        name: name,
        artists: [
          Artist(id: 0, name: podcastName.isEmpty ? '播客' : podcastName)
        ],
        album: Album(
            id: -podcastId,
            name: podcastName.isEmpty ? '播客' : podcastName,
            picUrl: coverUrl),
        duration: duration,
        fee: 0,
      );
}

/// 一页节目（/dj/program）：总数用于判断是否还有更多。
class EpisodePage {
  final int total;
  final List<Episode> episodes;
  const EpisodePage({this.total = 0, this.episodes = const []});
}
