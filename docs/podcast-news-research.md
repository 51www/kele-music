# 播客 / 新闻播放：开源接口方案调研

> 调研时间：2026-12-13 · 面向 `kele-music`（Flutter，六端，后端自建 api-enhanced 网关）
> 结论先行：**播客有事实标准（RSS），不需要自建内容库；新闻没有"音频接口"，播放必须自己合成（TTS）或接音频节目源。** 两条线共用现有 `just_audio + audio_service` 播放链路，只新增一个极薄的网关能力。

---

## 0. 一句话结论

| 需求 | 推荐路径 | 是否需要新服务 | 改动量 |
| --- | --- | --- | --- |
| 播客（最快验证） | 复用 api-enhanced 的网易云电台 `djradio` 接口 | 不需要 | 小，1–2 天出页面 |
| 播客（长期正解） | iTunes/PodcastIndex 搜索 + RSS 直连播放 + 自建 feed 代理 | 需要 1 个代理接口 | 中，3–5 天 |
| 新闻（听新闻） | RSSHub/NewsNow 取条目 → edge-tts 合成 mp3 → 交给现有播放器 | 需要 TTS 服务 | 中，3–5 天 |
| 新闻（音频节目） | 等同播客，走 RSS / 电台 | 不需要 | 小 |

---

## 1. 播客

### 1.1 内容协议层：只有 RSS

播客行业没有中心化开放 API 可供播放，**内容载体就是 RSS 2.0 + iTunes 命名空间**，音频在 `<enclosure url>` 里，直接是 mp3/m4a 直链，支持 Range 请求。所以"播放播客"在客户端等于：拉 XML → 解析条目 → 把直链丢给播放器。现成的 `just_audio` 可以直接流播，`audio_service` 的后台播放 / 锁屏控制 / 断点续播全部复用，不需要改造播放内核。

Dart 侧解析选型：

- `webfeed` / `webfeed_plus`：老牌 RSS/Atom 解析，支持 iTunes 与 media 命名空间（`webfeed` 已停更，优先 `webfeed_plus`）。
- `dart_rss`：更轻，RSS1.0/2.0/Atom 够用。
- `podcast_search`：直接封装了 iTunes + PodcastIndex 搜索 + RSS 解析（含章节/字幕），可以照抄它的模型层，省掉发现层适配。

### 1.2 发现 / 搜索层选型

| 方案 | 开源 | 授权 | Key | 中文覆盖 | 适合做什么 | 注意 |
| --- | --- | --- | --- | --- | --- | --- |
| **Apple Podcasts 公开 JSON**（`itunes.apple.com/search?media=podcast&entity=podcast`） | 服务不开源，接口公开 | 免费 | 无 | 好，国内播客大多同步在 Apple | 搜索、榜单入口、拿 `feedUrl` | 官方限制约 20 req/min，需服务端缓存；返回体字段老旧 |
| **Podcast Index**（podcastindex.org） | 是，MIT | 免费 | 需申请（免费） | 一般，中文节目收录偏少 | 全球搜索、分类、趋势、按 feedUrl 反查 | 要签 `X-Auth-Key/Date/Authorization`（sha1）；可下载全量 sqlite 快照自建查询 |
| **XYZ Rank 中文播客榜** | 是 | 开源数据 | 无 | 很好，7000+ 档按小宇宙订阅数排名 | "热门播客"推荐位、分类浏览 | 只解决"发现"，**不提供播放**；部分小宇宙节目没有公开 RSS |
| 小宇宙 / 喜马拉雅 / 荔枝 逆向接口 | 否 | — | — | 全 | — | 无公开 API，接口随时失效且有合规风险，不建议做主干 |
| gpodder.net API | 是（rpodder 可自建） | 免费 | 账号 | — | 跨设备订阅与播放进度同步 | 二期再考虑 |

**建议组合**：搜索走 Apple（免 key、中文好）→ 拿 `feedUrl` → 自己解析 RSS 播放；Podcast Index 作为补充与兜底；首页"热门播客"用 XYZ Rank 数据做静态/定时同步。

### 1.3 播放层能力清单（复用现有基建）

- 直链流播：RSS `enclosure` → `just_audio`，无需转码。
- 倍速 / 快进 15s / 睡眠定时：播放器已有，直接复用。
- 断点续听：把 `QueueSnapshotStore` 的 key 扩展到 `episodeId`（RSS guid）。
- 订阅与已听：本地存储即可（`shared_preferences` 存 feed 列表 + episode 已听表）；多端同步二期接 gpodder。
- 封面/时长：RSS 的 `itunes:image`、`itunes:duration` 常常缺失，需要兜底（用 feed 封面、播放器回填时长）。

### 1.4 务实路线：网易云电台（最快上线）

`api-enhanced` 是 Binaryify 项目的维护分支，**已内置整套电台/播客接口**：

| 接口 | 用途 |
| --- | --- |
| `/dj/hot`、`/dj/recommend` | 热门/推荐电台 |
| `/djradio/detail?rid=` | 电台详情 |
| `/dj/program?rid=&limit=&offset=` | 节目列表 |
| `/dj/program/detail?id=` | 单集详情（含封面、简介、时长） |
| `/song/url?id=<mainTrackId>` | 取节目音频直链（`program` 返回的 `mp3Url` 已失效，必须走这个） |
| `/comment/dj` | 节目评论 |

优点：零新服务、登录态与播放链路全复用、有推荐和评论、中文内容量大。
风险：非官方接口，字段与可用性随网易云策略变化；内容版权与"新闻"合规不适用；不能作为唯一内容源。

### 1.5 必须自建的那一层：feed 代理

不要六个端各自直连 RSS，Web 端会直接被 CORS 挡掉，很多国内 feed 还有 UA / Referer / 防盗链限制。在现有网关加一个接口即可：

```
GET /podcast/feed?url=https://feed.xyzfm.space/xxxx
```

职责：统一 UA 与超时 → 跟随重定向 → **URL 白名单 / 私网地址拦截（防 SSRF）** → 10 分钟缓存 → 输出精简 JSON（`show` + `episodes[]`），把 XML 解析集中在服务端，六端只吃 JSON。

---

## 2. 新闻

### 2.1 先分清"播放新闻"是哪一种

- **A. 听音频新闻节目**：本质是播客/电台，走第 1 节方案，没有额外工作量。
- **B. 听新闻内容（朗读标题/正文）**：没有现成"新闻音频 API"，必须 TTS。下面按 B 展开。

### 2.2 内容源（全部开源可自建）

| 方案 | 说明 | 形态 | 授权 | 适合 |
| --- | --- | --- | --- | --- |
| **RSSHub** | 把几乎所有站点转成 RSS，路由覆盖澎湃、财新、36氪、知乎、微博等 | Docker 一行起，输出 XML | MIT | 订阅制新闻流，最通用 |
| **NewsNow**（ourongxing/newsnow） | 45+ 平台实时热榜聚合，自带缓存与自适应抓取间隔（最快 2 分钟） | TypeScript，可部署 Cloudflare/Vercel，提供 `/api/s?id=`，含 MCP server | MIT | "热点/热榜"信息流 |
| **DailyHotApi**（imsyy） | 统一 JSON 热榜接口（B站/微博/知乎/百度/抖音…） | Docker / Vercel，`/xxx` 单源、`/all` 全量 | MIT | 首页热榜卡片 |
| **FreshRSS / Miniflux** | 自建 RSS 服务端，带 Google Reader API 与 Fever API | 需要数据库，接口成熟 | AGPL/ Apache | 需要多设备"已读同步"时 |
| 天行数据 / 聚合数据 | 商业新闻 API，有免费额度 | REST | 闭源 | 不想自建、能接受限流与实名 |

**建议**：热点用 NewsNow 或 DailyHotApi（拿标题+链接足够朗读）；想按栏目订阅就用 RSSHub + 自建 feed 代理（与播客共用同一个代理，只是输出字段不同）。

### 2.3 TTS 选型

| 方案 | 优点 | 缺点 |
| --- | --- | --- |
| **edge-tts**（rany2/edge-tts，12k+ star） | 免费无 key，微软 Edge 在线神经语音，`zh-CN-YunxiNeural`/`XiaoxiaoNeural` 等自然度高，可同时输出 mp3 + SRT 字幕 | 依赖微软在线服务，无 SLA；长文需分段 |
| `flutter_tts`（端上系统 TTS） | 零后端、离线可用 | 无法进 `just_audio` 队列 → 没有锁屏控制、进度条、倍速、断点续听；音色机械 |
| Azure / 火山 / 讯飞 商业 TTS | 稳定、可商用 | 要钱、要 key |

**推荐**：网关加 `POST /news/tts`，入参 `{id, title, text}`，用 edge-tts 合成 mp3，按文章 id 做磁盘缓存（同一篇只合成一次），返回可播放 URL。这样新闻朗读走的是**同一条播放链路**：后台播放、锁屏、倍速、继续收听全都自动具备。

```dart
// 统一播放模型，播客 / 新闻 / 电台共用
class PlayableEpisode {
  final String id;
  final String title;
  final String? coverUrl;
  final String audioUrl;      // RSS enclosure 或 TTS 产物
  final Duration? duration;
  final EpisodeKind kind;     // podcast | news | radio
}
```

### 2.4 版权与合规（务必提前想清楚）

- **朗读范围**：只朗读标题 + 摘要（可跳原文），比全文朗读风险低一个量级；全文朗读属于复制+表演，转载授权需自行确认。
- **新闻资质**：在中国大陆，App 内聚合、编辑、发布新闻信息需要《互联网新闻信息服务许可证》。个人/小团队项目的安全做法是把产品定位成**"RSS 阅读器 / 播客播放器"**，内容源由用户自行添加，不自建新闻频道、不做编辑推荐位——这一条会直接影响上架审核。
- **音频源**：网易云电台、喜马拉雅等非官方接口属于灰色地带，建议只做"技术验证 / 自用"，不放进商店版本的默认内容。

---

## 3. 落地顺序建议（MVP → 完整）

1. **第 1 步（1–2 天）**：播客 Tab 接 `djradio`（热门电台 + 节目列表 + `/song/url` 播放），验证"播客在现有播放器里跑通"这件事。
2. **第 2 步（3–5 天）**：feed 代理 + Apple/PodcastIndex 搜索 + RSS 订阅、单集播放、已听标记；XYZ Rank 数据做首页推荐。
3. **第 3 步（3–5 天）**：NewsNow/DailyHotApi 热榜页 + `edge-tts` 朗读接口，做"听今日热点"列表。
4. **第 4 步（可选）**：gpodder 同步、FreshRSS 已读同步、章节/字幕、离线下载。

## 4. 风险清单

| 风险 | 影响 | 应对 |
| --- | --- | --- |
| feed 代理 SSRF / 滥用 | 高（服务端可被探测内网） | 协议与私网 IP 黑名单、域名白名单、限流、超时 5s、响应体大小上限 |
| 小宇宙部分节目无 RSS | 中 | 用 Apple 的 `feedUrl` 兜底；仍无则展示"暂不支持播放" |
| Apple 接口限流 | 中 | 服务端缓存搜索结果 24h，客户端不做直连 |
| TTS 依赖第三方 | 中 | 合成失败降级到端上 `flutter_tts`；缓存已合成音频 |
| 版权 / 新闻资质 | 高 | 定位 RSS 阅读器，用户自添源；商店版不内置新闻频道；只朗读标题+摘要 |
| 接口变更（网易云） | 中 | 抽象 `PodcastSource` 接口，RSS 与 djradio 两套实现可切换 |

## 5. 参考项目

- Podcast Index：https://podcastindex-org.github.io/docs-api/
- Apple Podcasts 公开 JSON：https://itunes.apple.com/search?term=播客&media=podcast&entity=podcast&country=cn&limit=5
- XYZ Rank 中文播客榜：https://xyzrank.top/rankings
- RSSHub：https://docs.rsshub.app/ （Docker：`diygod/rsshub`）
- NewsNow：https://github.com/ourongxing/newsnow
- DailyHotApi：https://github.com/imsyy/DailyHotApi
- FreshRSS Google Reader API：https://freshrss.github.io/FreshRSS/en/developers/06_GoogleReader_API.html
- edge-tts：https://github.com/rany2/edge-tts
- Tsacdop（Flutter 播客客户端，可参考 UI 与订阅模型）：https://github.com/tsacdop/tsacdop
- AntennaPod（Android，RSS 解析与同步逻辑参考）：https://github.com/AntennaPod/AntennaPod