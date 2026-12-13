# 播客功能实现说明（V1 已落地）

> 更新：2026-12-13 · 依据接口文档 + 网关实测 + 当前实现
> 关联：`docs/podcast-news-research.md`（RSS 长期方案，未采用）

---

## 1. 最终形态

不改底部导航（不新增「播客」Tab），全部挂在现有「现在听」页上：

| 位置 | 内容 |
| --- | --- |
| 发现页「推荐歌单」 | 由纵向玻璃横条改为**横向卡片**，向左滑动浏览，右上角「更多」不变 |
| 发现页「推荐播客」 | 新增板块，横滑展示 8 个推荐播客，右上角「更多」进分类列表 |
| 全部播客页 `/all-podcasts` | 分类浏览：顶部「热门推荐 / 19 个分类」chips，网格分页（无搜索框） |
| 播客详情页 `/podcast/:id` | 头部信息 + 订阅 + 播放全部 + 节目分页列表 |
| 播放 | 复用现有播放器：节目列表转成 Song 队列，点任意一期即播 |

交互约定：播客只做**订阅**（网易云的 `订阅电台`），不做单集收藏。

补充（V1.1 调整）：
- 搜索页在「单曲 / 歌单」之外增加「播客」页签，走 `/cloudsearch?type=1009`，点击进详情。
- 播放页音源加载态不再画圆形底板，只留 spinner + 「正在获取音源…」文字（带阴影保证浅色封面可读）。
- 分类浏览的取舍：`/dj/recommend/type` 每类固定约 10 个且忽略 `limit/offset`，所以「全部播客」= 热门可翻页 + 各分类固定 10 个；要无限流式浏览只能换内容源（RSS）或走搜索。

---

## 2. 接口选型

| 能力 | 接口 | 登录 |
| --- | --- | --- |
| 推荐播客 | `/dj/recommend` → `djRadios[]` | 否 |
| 热门播客 | `/dj/hot?limit=&offset=` | 否 |
| 播客搜索 | `/cloudsearch?type=1009` → `result.djRadios[]` | 否 |
| 播客详情 | `/dj/detail?rid=` → `data`（含 `subed`） | 否（`subed` 需登录才准） |
| 节目列表 | `/dj/program?rid=&limit=&offset=&asc=` → `count + programs[]` | 否 |
| 订阅/取消 | `/dj/sub?rid=&t=1/0` | **是** |
| 已订阅列表 | `/dj/sublist` → `djRadios[]` | **是** |
| 音频直链 | `/song/url/v1?id=<mainSongId>` | 否 |

**没采用的**：`voicelist/*`（创作者工作台，作用域只覆盖自己名下的播客）、分类频道页（推荐 + 热门已够覆盖发现）、单集评论、单集续听。

---

## 3. 关键实现

### 3.1 两个 id 不能混

`/dj/program` 每条节目同时有 `programId` 和 `mainSong.id`：

- `programId`：节目维度（详情、评论、排序）；
- `mainSong.id`：`/song/url` 入参、播放队列主键。

节目自带的 `mp3Url` 已失效，不能用来播放。

### 3.2 Episode → Song 适配器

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

`album.id` 取负的 podcastId，与真实专辑 id 空间隔离：锁屏、通知、播放页、队列快照、播放历史都能自然区分播客与歌曲，**播放内核零改动**。

### 3.3 新增 / 修改文件

**新增**

```
lib/features/podcast/podcast_widgets.dart        播客卡 / 单集行 / 时长与日期格式化
lib/features/podcast/all_podcasts_screen.dart    全部播客：分类 chips + 热门分页
lib/features/podcast/podcast_detail_screen.dart  详情 + 订阅 + 节目分页
```

**修改**

| 文件 | 改动 |
| --- | --- |
| `lib/data/models.dart` | `Podcast`、`PodcastDetail`、`Episode`、`EpisodePage` |
| `lib/data/api_client.dart` | 7 个播客接口 + 统一的 `_podcastList` 解析 |
| `lib/providers.dart` | `podcastHomeProvider`、`podcastDetailProvider`、`podcastProgramsProvider`、`podcastSearchProvider` |
| `lib/app/router.dart` | `/all-podcasts`、`/podcast/:id`（均在 ShellRoute 内） |
| `lib/features/discover/discover_screen.dart` | 推荐歌单改横滑；新增「推荐播客」板块 |
| `lib/data/mock_interceptor.dart` | `/dj/*`、`/cloudsearch type=1009` 的离线 mock（含 45 期分页数据） |

### 3.4 分页与排序

`PodcastProgramsNotifier`：首屏 30 条，滚动到距底 360px 追加，按 `programId` 去重；`total` 判断 `hasMore`；切换「最新优先 / 最早优先」时清空重拉（`asc` 参数）。

### 3.5 订阅

- 详情页按钮：未登录 → 提示 + 跳登录（带 `next` 回跳）；已登录 → 乐观更新 + `/dj/sub`；
- 业务码 501/502（服务端状态已一致）按成功处理，不回滚；
- 连接失败回滚按钮态并提示。

---

## 4. 验证

```
flutter analyze        # No issues found
flutter test           # 35 项全通过（mock / 断点恢复 / 升级 / 时长统计）
```

离线联调：

```
flutter run -d macos --dart-define=USE_MOCK=1
```

Mock 覆盖：推荐 6 个播客、每个 45 期节目（跨 3 页）、默认订阅 5001，可验证横滑、搜索、分页、订阅态。

真机自测清单：

1. 发现页推荐歌单能横滑，点卡片进歌单；
2. 「推荐播客」横滑，右上角「更多」进全部播客；
3. 全部播客页切换分类 chips 有内容，热门下滑可加载更多，点卡片进详情；
4. 详情页可订阅/取消订阅（登录态），节目滚动能翻页；
5. 点任意一期起播，锁屏显示「单集名 / 播客名」，可切上下集。

---

## 5. 已知边界

1. 单集不能收藏（接口不提供），只有播客级订阅。
2. 播客会混入现有「听歌时长」统计，二期可按 `album.id < 0` 单列。
3. **付费节目实测结论（2026-12-13）**：播客节目在 `/dj/program` 里的 `mainSong.fee` 恒为 0，抽样了标着「付费 / 会员」的电台（含「消失的节目（付费节目预览）」）也全是 0——付费内容在接口层不暴露，只以完整预览片段形式存在。真正 `fee=1` 的 VIP 歌曲才会返回 45 秒试听，此时 `/song/url/match` 能拿到完整音源（实测 FLAC 238.098s / 31MB，与曲目时长一致），可以完整播放。
4. **但播客不要开解灰**：用播客节目 `mainSongId` 调 `/song/url/match` 会匹到另一段音频（官方 354KB/22s，兜底返回 886KB/约 55s，明显不是同一段）。播客拿不到官方音源时应直接提示「暂不可播放」，即给 `songUrl` 加 `allowUnblock: false`。
5. `/dj/hot`、`/dj/recommend` 偶发空数组，板块独立降级（当前表现为显示「暂无推荐播客」）。
6. 非官方接口稳定性有限，商店版建议切 RSS 内容源（见调研文档）。