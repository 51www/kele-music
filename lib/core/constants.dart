// 全局常量：后端地址与本地存储键。
// 默认后端地址（kBaseUrl）已置空：未配置时不回退到写死的主机，而是提示用户
// 在登录页/设置页自行填写网关地址（如 WorkBuddy 分享链接）。
const String kBaseUrl = '';
const String kCookieKey = 'ncm_cookie';
const String kStyleIndexKey = 'ncm_style_index';
// 收藏的两条存储路径（双轨，按登录态切换）：
// - 已登录：走云端接口（/like、/playlist/subscribe），数据归属账号，
//   由 LikedSongsNotifier / SubscribedPlaylistsNotifier 从服务端拉取与回写；
// - 未登录：数据仅存本机 LocalStore 下述两个键，无需登录即可收藏，
//   登录后两者各自独立保留（登录态展现云端集合，登出回落本机集合）。
const String kLocalFavoriteSongsKey = 'ncm_local_favorite_songs';
const String kLocalFavoritePlaylistsKey = 'ncm_local_favorite_playlists';
const String kLocalFavoriteAlbumsKey = 'ncm_local_favorite_albums';
const String kPlayModeKey = 'ncm_play_mode';
const String kSearchHistoryKey = 'ncm_search_history';
// 本地歌单（「本地」页签）：内嵌曲目（含 file:// 本地路径）的歌单集合。
const String kLocalPlaylistsKey = 'ncm_local_playlists';
// 「扫描文件夹导入」记住的目录（Android 为 SAF tree uri，iOS/桌面为绝对路径），
// 用于下次从同一目录增量导入；目录读取权限由系统侧持久化。
const String kLocalFolderUriKey = 'ncm_local_folder_uri';
const String kLocalFolderNameKey = 'ncm_local_folder_name';
// 用户创建的歌单（「创建」页签，未登录时）：内嵌在线曲目的歌单集合。
// 已登录时该页签数据走云端账号（/playlist/create 等），本机集合独立保留。
const String kLocalUserPlaylistsKey = 'ncm_user_playlists';
// 播放历史（本地持久化）：最新在前、按歌曲去重、最多保留 kHistoryMax 条。
const String kHistoryKey = 'ncm_history';
const int kHistoryMax = 100;
// 断点续听：播放队列快照 {songs, index, positionMs}，App 启动时恢复为暂停态。
const String kQueueSnapshotKey = 'ncm_queue_snapshot';
// 「继续收听」判定容差：断点距曲目结尾不足该值即视为已播完，
// 不再提示、不再恢复，也不再作为快照落盘。
const int kResumeTailToleranceMs = 1000;
// 冷启动自动播放（设置 → 播放）：开关持久化键。
// 打开后每次冷启动都会出声：断点足够新则续播，否则播今日推荐。
const String kAutoPlayOnLaunchKey = 'ncm_auto_play_on_launch';
// 断点有效期：超过该时长的断点视为过期，冷启动改播今日推荐。
// 取 6 小时——「刚听完切走再打开」仍续播，「隔了半天/第二天」则换新内容。
const Duration kAutoPlayResumeWindow = Duration(hours: 6);
// 收听统计（本地）：按天累计的 {秒数, 起播次数, 曲目 id}，周/月/累计口径读取时推导。
const String kListenStatsKey = 'ncm_listen_stats';
// 登录页设置面板保存的 API 地址覆盖（AppConfig.load 时作为最高优先级读回）。
const String kApiBaseUrlKey = 'ncm_api_base_url';
// WorkBuddy 托管网关的分享码：完整链接形如
// https://xxx.app.workbuddy.host/?sharecode=XXXX，网关要求每个请求都带
// sharecode 查询参数，否则返回 403「链接不完整」。客户端会把粘贴进地址栏
// 的完整链接解析出 sharecode，自动附加到后续所有 API 请求上。
const String kShareCode = '';

// 离线 Mock 开发模式：--dart-define=USE_MOCK=true 时所有请求不出网（含登录 QR），
// 日常开发用这个模式，避免高频调用官方接口触发风控（见 data/mock_interceptor.dart）。
// 注意：bool.fromEnvironment 只认字面 "true"，传 1 不生效！
const bool kUseMock = bool.fromEnvironment('USE_MOCK');

// 歌曲音质等级（传给 /song/url/v1 的 level 参数）。
const List<String> kQualityLevels = [
  'standard',
  'higher',
  'exhigh',
  'lossless',
  'hires'
];
// 音质档位展示文案与码率说明（与 kQualityLevels 一一对应）。
const List<(String, String)> kQualityLabels = [
  ('标准', '128K'),
  ('较高', '192K'),
  ('极高', '320K'),
  ('无损', 'FLAC'),
  ('Hi-Res', '192K/24bit'),
];
// 播放设置持久化键：在线播放音质 / 下载音质。
const String kPlayQualityKey = 'ncm_play_quality';
const String kDownloadQualityKey = 'ncm_download_quality';

// 播放页视觉模式：两项设置与持久化键、枚举值、顺序均保持不变，
// 仅呈现改为 Apple Music 的静态封面 / 轻微取色氛围封面。
const String kNowPlayingVisualKey = 'ncm_now_playing_visual';
const String kVisualVinylWave = 'vinylWave';
const String kVisualClassic = 'classic';
const List<String> kNowPlayingVisuals = [kVisualVinylWave, kVisualClassic];
// 与 kNowPlayingVisuals 一一对应的展示文案（名称, 描述）。
const List<(String, String)> kNowPlayingVisualLabels = [
  ('标准封面', '静态专辑封面'),
  ('氛围封面', '静态封面 + 轻微取色光晕'),
];

/// 二维码本地有效时长（毫秒）。平台 qr/key 默认 TTL 约 180s，
/// 客户端再叠加一道本地超时兜底：到点无论服务端是否返回 800 都强制失效。
const int kQrValidityMs = 180000; // 3 分钟

/// 合成「每日推荐」歌单 id（「个人专属」板块首卡，点击直接起播每日推荐歌曲）。
/// 用负 id 避免与真实歌单 id 冲突；/recommend/resource 需登录，
/// 接口拉不到时由 discovery 用此 id 合成一个始终可见的入口（封面借首张真实歌单）。
const int kDailyRecommendId = -1001;
