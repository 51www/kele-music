# 播客功能实现方案（V1：搜索 + 推荐 + 收听 + 收藏）

> 依据：api-enhanced 接口文档 + 对现有网关 `https://37otdxlfc97vl1rnget.traesite.cn` 的实测（2026-12-13）
> 关联：`docs/podcast-news-research.md`（RSS 长期方案，本期不做）

---

## 0. 本期范围

**做**：播客推荐列表、播客搜索、播客详情 + 节目列表、点进去收听、收藏播客。

**不做**（明确砍掉）：创作者工作台（`voicelist/*`）、上传声音、声音排序/删除、评论、单集歌词、下载离线、分类频道页、RSS 源。

| 判断 | 内容 |
| --- | --- |
| 用哪套接口 | `/dj/*`（公开收听）+ `/cloudsearch?type=1009`（搜索）。匿名可用，登录后多出收藏 |
| 播放层改动 | 不加。写 `Episode → Song` 适配器，节目直接进现有 `just_audio + audio_service` 队列 |
| 收藏语义 | 网易云只有「订阅电台」这一个动作（`/dj/sub`），UI 上按你的说法叫「收藏」。**单集没有收藏接口**，所以收藏粒度是播客 |
| 改动量 | 约 1–1.5 天；3 个新文件 + 6 处修改 |

---

## 1. 页面与入口

### 入口

底部导航加「播客」：现在听 / **播客** / 资料库 / 我的（搜索仍由 AppShell 顶部入口进入，dock 里继续隐藏）。

> `app_shell.dart` 的 `_items`、`paths`、`_indexFor()` 三处按索引对应，加 tab 必须同步改；dock 里用 `if (i != 1)` 隐藏搜索项，插入后要改成新的隐藏索引，否则会把播客项藏掉。

### 1.1 播客首页 `/podcasts`

从上到下，每块独立加载、单块失败不影响整页：

1. **搜索框**：输入即切到搜索结果（同一页面内切换，不新增路由）
2. **我的收藏**：`/dj/sublist`，横滑卡片；未登录整块隐藏，给一条「登录后可收藏」轻提示
3. **推荐播客**：`/dj/recommend`，横滑大卡（封面 + 名称 + 主播 + 一句推荐语）
4. **热门播客**：`/dj/hot`，两列网格（封面 + 名称 + 期数/订阅数）

搜索态：`/cloudsearch?type=1009&keywords=`，结果复用同一个播客卡；空结果给中性空态 + 「换个关键词试试」。

### 1.2 播客详情 `/podcast/:rid`

- 头部：封面、名称、主播头像 + 昵称、订阅数、节目数、简介（3 行折叠）
- **收藏按钮**：`/dj/sub?rid=&t=1/0`，登录才可点；未登录点击引导登录
- **播放全部**：取当前节目列表 → 转 Song → `playQueue`
- 节目列表：56pt 方形封面 + 标题两行 + `12-08 · 48 分钟 · 2.3 万播放`
- 分页：`limit=30`，滚动到底加载更多，用返回的 `count` 判断 `hasMore`
- 点击单集：直接起播并打开播放页（复用 `playAndOpen`），整个节目列表作为队列

> 详情页放在 `ShellRoute` 内（保留播放条）。V1 不做单集详情页。

---

## 2. 数据层

### 2.1 模型（`lib/data/models.dart` 追加）

```dart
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
}

class Episode {
  final int programId;   // /dj/program 的 id
  final int mainSongId;  // /song/url 与播放队列用这个
  final int podcastId;
  final String name;
  final String coverUrl;
  final int duration;    // 毫秒
  final int createTime;  // 毫秒
  final int listenerCount;
}
```

**两个 id 不能混**：`programId` 只用于节目维度（以后做评论/详情）；`mainSongId` 才是 `/song/url/v1` 的入参和播放队列主键。节目对象里的 `mp3Url` 已失效，不能用。

### 2.2 `Episode → Song`

```dart
Song toSong() => Song(
  id: mainSongId,
  name: name,
  artists: [Artist(id: 0, name: podcastName)],
  album: Album(id: -podcastId, name: podcastName, picUrl: coverUrl),
  duration: duration,
  fee: 0,
);
```

`Song.album.id` 取负的 podcastId，与真实专辑 id 天然隔离；播放页、锁屏、通知自然显示「单集名 / 播客名」。

### 2.3 `NcmApi` 新增（`lib/data/api_client.dart`）

| 方法 | 端点 | 用途 |
| --- | --- | --- |
| `recommendPodcasts()` | `/dj/recommend` | 推荐列表 |
| `hotPodcasts({limit})` | `/dj/hot` | 热门列表 |
| `searchPodcasts(keyword, {limit, offset})` | `/cloudsearch?type=1009` | 搜索，解析 `result.djRadios[]` |
| `podcastDetail(rid)` | `/dj/detail?rid=` | 详情（含 `subed` 收藏态） |
| `podcastPrograms(rid, {limit, offset, asc})` | `/dj/program?rid=` | 返回 `count + programs[]` |
| `subscribePodcast(rid, {required bool subscribe})` | `/dj/sub?rid=&t=1/0` | 收藏/取消 |
| `subscribedPodcasts({bustCache})` | `/dj/sublist` | 我的收藏 |

约定：内容类不吃 `bustCache`；收藏后重拉收藏列表必须 `bustCache: true`，否则命中网关 120s 缓存会「收藏成功但列表没变」。重复收藏的业务码按现有 `subscribePlaylist` 的做法容忍为幂等成功。

### 2.4 Providers（`lib/providers.dart`）

| Provider | 类型 | 说明 |
| --- | --- | --- |
| `podcastHomeProvider` | `FutureProvider.autoDispose` | 并行拉 recommend + hot，单点失败降级隐藏该块 |
| `podcastDetailProvider` | `FutureProvider.family<PodcastDetail,int>` | 详情 + 收藏态 |
| `podcastProgramsProvider` | `StateNotifierProvider.autoDispose.family` | 分页 + `hasMore` + 追加 |
| `podcastSearchProvider` | `FutureProvider.autoDispose.family<List<Podcast>,String>` | 搜索 |
| `favoritePodcastsProvider` | `StateNotifierProvider` | 登录走 `/dj/sublist`；未登录返回空并标记 `needLogin`（本期不做本地收藏） |

收藏按钮交互沿用现有歌单收藏：点击立即翻转本地态 → 调接口 → 失败回滚 + 轻提示（`buildAppSnackBar`）。

---

## 3. 播放

零改造：`playQueue(ref, episodes.map((e) => e.toSong()).toList(), index)`。

- 队列里歌曲与播客混排不会出错（Song 结构一致）。
- 长音频时长格式化补一个 `h:mm:ss` 分支。
- V1 不做单集续听进度，冷启动恢复沿用现有 `QueueSnapshotStore`（队列快照会带上这一集和断点）。

---

## 4. 路由

```dart
GoRoute(path: '/podcasts', builder: (c, s) => const PodcastScreen()),
GoRoute(path: '/podcast/:rid',
    builder: (c, s) => PodcastDetailScreen(rid: s.pathParameters['rid'] ?? '')),
```

两条都在 `ShellRoute` 内，保留播放条与底部导航。

---

## 5. 文件清单

**新增**

```
lib/features/podcast/podcast_screen.dart          首页（推荐/热门/搜索/我的收藏）
lib/features/podcast/podcast_detail_screen.dart   详情 + 节目列表
lib/features/podcast/podcast_widgets.dart         播客卡 / 单集行 / 空态
```

**修改**

| 文件 | 改动 |
| --- | --- |
| `lib/data/models.dart` | `Podcast`、`Episode`、`Episode.toSong()` |
| `lib/data/api_client.dart` | 7 个方法 |
| `lib/providers.dart` | 5 个 provider |
| `lib/app/router.dart` | 2 条路由 |
| `lib/features/player/app_shell.dart` | 新 tab（`_items`/`paths`/隐藏索引/`_indexFor`） |
| `lib/data/mock_interceptor.dart` | `/dj/recommend`、`/dj/hot`、`/dj/detail`、`/dj/program`、`/cloudsearch type=1009` 的 mock |

---

## 6. 视觉规范

- 全部走 `AMGlass` / `AppSection` / `AMTokens`，不新造颜色和圆角。
- 播客卡：16pt 圆角方形封面 + 两行名称 + 「主播名 · N 期」。
- 单集行：56×56 封面、标题两行、元信息一行；行内不放播放按钮，点整行即播。
- `AMTokens.signal` 只用于「正在播放」的单集与收藏主 CTA，其余中性灰。
- 加载态用骨架占位，不用整屏 spinner；错误态在板块内给「重试」。

---

## 7. 验收清单

1. 未登录打开播客 Tab：能看到推荐与热门，点进播客能播，收藏按钮提示登录。
2. 登录后收藏一个播客 → 返回首页，「我的收藏」出现该播客；取消收藏后消失。
3. 搜索「故事」「商业」等关键词有结果，点结果进详情能播。
4. 任一单集播放 → 锁屏显示单集名 / 播客名，可暂停、下一集。
5. 节目列表 30 条之后能继续加载，不重复、不丢条。
6. 播客与歌曲在同一队列里混排，切歌、上一首、播放模式都正常。
7. `flutter analyze` 无新增告警。

---

## 8. 风险与注意

1. **收藏是播客级**：单集没有收藏接口。若你要「收藏某一期」，需要本地另存 id 列表，可二期加。
2. **付费/下架节目**：`/song/url/v1` 返回空时，播客场景建议**不走解灰兜底**（现有 `songUrl` 会兜），直接提示「该节目暂不可播放」。实现上给 `songUrl` 加 `allowUnblock: false` 参数。
3. **统计口径**：播客会混进现有「听歌时长」。V1 先不处理，二期按 `album.id < 0` 区分单列。
4. **接口波动**：`/dj/hot`、`/dj/recommend` 偶发空数组，板块独立降级，不要整页报错。
5. **合规**：非官方接口属灰色地带，商店版建议默认内容源切 RSS（见调研文档），本期仅自用/技术验证。

---

## 9. 接口字段速查

```
/dj/recommend | /dj/hot → djRadios[]: id,name,picUrl,programCount,subCount,
                          playCount,rcmdtext,dj{nickname,avatarUrl}
/cloudsearch?type=1009   → result.djRadios[]
/dj/detail?rid=          → data: id,name,desc,picUrl,programCount,subCount,
                            subed,dj{nickname,avatarUrl}
/dj/program?rid=         → count, programs[]:
                            id(programId), name, coverUrl, duration, createTime,
                            listenerCount, mainSong{id(mainSongId),fee,duration}
/dj/sub?rid=&t=          → 200；t=1 收藏，t=0 取消
/dj/sublist              → djRadios[]
/song/url/v1?id=         → data[0].url
```