# iOS 全能媒体终端（影视 + 音乐 + 小说）技术设计规范

> **文档用途**：本规格书专为 AI IDE（Cursor / Windsurf / Copilot）驱动开发编写，包含架构约束、UI 规范、接口契约、核心数据结构及分阶段开发指令。
> **最低系统要求**：iOS 15.0+
> **开发语言与工具链**：Swift 5.9+ / Xcode 15+ / CocoaPods 或 Swift Package Manager (SPM)

---

## 1. 产品定位与 UI/UX 设计约束（Anti-AI 模板化规范）

本应用定位为轻量、克制、内容优先的**个人全能媒体终端**。AI 在生成所有 UI 代码时，必须严格遵守 **Apple Human Interface Guidelines (HIG)**，严禁使用花哨的“AI 审美”元素：

### 1.1 视觉禁令（Strict Prohibitions）
* ❌ **禁止**使用紫蓝霓虹渐变背景、发光边框（Glow Shadows）、多余的波浪装饰线或无意义的仪表盘图表。
* ❌ **禁止**自定义非标准的底部 TabBar 样式或浮夸的异形按钮。
* ❌ **禁止**在列表卡片上堆砌多层投影。

### 1.2 原生规范要求
* **色彩系统**：大面积使用 iOS 系统语义化颜色（`UIColor.systemBackground`、`secondarySystemGroupedBackground`、`label`、`secondaryLabel`），完美适配浅色模式与 OLED 深色模式。全局仅定义单一强调色 `Color.accentColor`（默认 `#007AFF`）。
* **材质与层级**：导航栏、底部栏及悬浮播放器统一使用原生毛玻璃材质（UIKit 中使用 `UIBlurEffect.Style.systemChromeMaterial`，SwiftUI 中使用 `.ultraThinMaterial`）。
* **标准交互组件**：
  * 页面主导航采用系统 `Large Title` 导航栏。
  * 剧集选集、音乐播放队列、小说目录统一使用原生半屏抽屉 `UISheetPresentationController`（支持 `.medium()` 和 `.large()` 档位阻尼拖拽）。
  * 列表项长按统一调用原生 `UIContextMenuConfiguration` / `.contextMenu`。
* **全局架构布局**：
  * **4 个主 Tab**：`影视 (Video)`、`音乐 (Music)`、`阅读 (Reader)`、`设置 (Settings)`。
  * **全局悬浮迷你音频条**：固定悬浮于 `UITabBar` 正上方 `8pt` 处（高度 `52pt`，圆角 `14pt`，左右边距 `12pt`，`.systemChromeMaterial` 背景）。在任意 Tab 均可显示当前播放曲目，支持一键暂停/下一首，点击卡片触发原生 Modal 向上弹出全屏播放器。

---

## 2. 技术栈与系统架构（适配 iOS 15.0+）

为避免 iOS 15 上纯 SwiftUI `NavigationView` 的路由跳转 Bug 及弹窗手势冲突，采用 **UIKit 导航骨架 + SwiftUI 声明式页面** 的混合架构。

| 模块层级 | 选型方案 | 架构说明 |
| :--- | :--- | :--- |
| **导航与生命周期** | UIKit (`UITabBarController` + `UINavigationController`) | 承载底部栏、全局悬浮 MiniPlayer 及页面栈管理 |
| **业务视图层** | SwiftUI (`UIHostingController`) | 列表、设置表单、播放器控制面板等声明式 UI |
| **影视播放内核** | `AVPlayer`（主） + `KSPlayer`（备，SPM 引入） | 默认使用 `AVPlayer` 支持画中画（PiP）与 AirPlay；遇非标编码（MKV/FLV）自动回退至 `KSPlayer` |
| **JS 引擎沙盒** | 原生 `JavaScriptCore` (`JSContext`) | 零外部依赖，用于执行自定义影视源爬虫脚本与网页正文提取脚本 |
| **内置浏览器** | `WKWebView` + `WKContentRuleList` | 小说网页浏览，内置 JSON 内容拦截规则屏蔽弹窗广告 |
| **HTML 解析器** | `SwiftSoup` (SPM 引入) | 用于原生层高效解析 HTML DOM 结构 |
| **本地数据库** | `GRDB.swift` (SPM 引入) | SQLite 封装，存储观看历史、本地歌单、小说书架及离线章节缓存 |
| **网络请求** | 原生 `URLSession` (`async/await`) | 统一封装超时控制、User-Agent 伪装及并发调度 |

---

## 3. 核心业务模块接口与实现细节

### 3.1 影视模块：双模多源聚合引擎

应用本身不包含任何视频数据，通过用户导入「CMS API 地址」或「JS 扩展脚本」获取资源。

#### A. 模式一：标准苹果 CMS (MacCMS v10) JSON 接口
用户仅需输入根 URL（例如 `https://example.com/api.php/provide/vod/`），客户端自动拼接标准查询参数：
* **获取分类与最新列表**：`GET {baseURL}?ac=videolist&pg={page}`
* **按分类筛选**：`GET {baseURL}?ac=videolist&t={typeId}&pg={page}`
* **关键词搜索**：`GET {baseURL}?ac=videolist&wd={keyword}&pg={page}`
* **获取详情与选集**：`GET {baseURL}?ac=videolist&ids={vodId}`
  * 解析 `vod_play_from`（播放源名称，以 `$$$` 分隔）与 `vod_play_url`（剧集列表，组间以 `$$$` 分隔，集间以 `#` 分隔，单集格式为 `集数名$播放直链`）。

#### B. 模式二：自定义 JS 扩展源（`JavaScriptCore` 沙盒）
Swift 端初始化 `JSContext` 时，注入以下全局桥接函数供 JS 脚本调用：
* `httpGet(url: String, headers: [String: String]?) -> String`（同步阻塞封装或通过 `JSValue` Promise 回调）
* `httpPost(url: String, body: String, headers: [String: String]?) -> String`

每个 JS 源脚本必须实现以下 4 个标准函数并返回 JSON 字符串：
```javascript
// 1. 获取分类列表 -> 返回: [{"id": "1", "name": "电影"}, ...]
function getCategories() {}

// 2. 获取分类下视频列表 -> 返回: [{"vodId": "101", "title": "片名", "cover": "url", "remarks": "更新至10集"}, ...]
function getVideoList(categoryId, page) {}

// 3. 搜索视频 -> 返回结构同 getVideoList
function search(keyword, page) {}

// 4. 获取视频详情与播放线路 -> 返回:
// {
//   "vodId": "101",
//   "title": "片名",
//   "cover": "url",
//   "desc": "简介",
//   "playSources": [
//     { "name": "线路1", "episodes": [{"title": "第1集", "url": "https://...m3u8"}] }
//   ]
// }
function getVideoDetail(vodId) {}
```

#### C. 聚合搜索与播放器交互
* **并发搜索**：使用 Swift `withTaskGroup` 并发请求所有已启用的影视源，单源设置 `5.0s` 超时熔断，按返回顺序流式追加至 UI。
* **播放手势**：左侧上下滑调节 `UIScreen.main.brightness`；右侧上下滑调节 `MPVolumeView` 系统音量；左右滑控制 `seek` 进度；长按屏幕触发 `2.0x` 倍速。支持记忆单部剧集的「跳过片头秒数」。

---

### 3.2 音乐模块：Meting API 解析与后台保活

默认对接 `https://api.qijieya.cn/meting/`（在设置页提供输入框允许用户自定义修改 BaseURL）。

#### A. API 请求契约 (`MetingService`)
* **搜索歌曲**：`GET {baseURL}?server={netease|tencent}&type=search&id={keyword}`
* **解析歌单**：`GET {baseURL}?server={netease|tencent}&type=playlist&id={playlistId}`
  * *交互细节*：支持用户粘贴完整分享链接（如 `https://music.163.com/#/playlist?id=123456`），客户端通过正则提取数字 ID 与平台标识。
* **获取音频流直链**：`{baseURL}?server={platform}&type=url&id={trackId}`
* **获取 LRC 歌词**：`GET {baseURL}?server={platform}&type=lrc&id={trackId}`
* **获取专辑封面**：`{baseURL}?server={platform}&type=pic&id={trackId}`

#### B. 关键实现约束
1. **禁止持久化重定向 URL**：Meting 的 `type=url` 返回 `302 Found` 跳转至带时效签名的 CDN 链接（通常 15-30 分钟过期）。数据库仅保存 `server` 和 `trackId`，每次起播或切歌时实时拼接 Meting URL 交给 `AVPlayer` 处理重定向。
2. **后台音频会话**：App 启动时配置 `AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)`，完整注册 `MPRemoteCommandCenter`（播放、暂停、上一首、下一首、进度条拖拽）并实时更新 `MPNowPlayingInfoCenter`（歌曲名、歌手、封面图、总时长、当前进度）。
3. **LRC 歌词解析器**：解析 `[mm:ss.xx]` 时间戳格式，按时间轴二分查找当前高亮行，支持点击任意歌词行反向 `seek` 播放进度。

---

### 3.3 小说阅读模块：内置浏览器 + 智能目录/正文提取

采用**「内置浏览器访问 + 启发式 DOM 嗅探转码」**模式，无需提前配置复杂书源。

#### A. 内置浏览器 (`WKWebView`)
* 顶部为极简地址/搜索栏，底部工具栏包含：后退、前进、刷新、书签收藏、以及核心高亮按钮**「进入阅读 / 加入书架」**。
* 注入基础 `WKContentRuleList` 规则拦截常见悬浮弹窗广告，并在 `decidePolicyFor navigationAction` 中拦截非 `http/https` 的外部 App 跳转 Scheme（防止小说网站恶意唤起第三方应用）。

#### B. 通用启发式提取引擎（JS 注入执行）
当用户在目录页或章节正文页点击「进入阅读」时，向 `WKWebView` 注入提取脚本：
1. **正文提取算法（Readability 变体）**：
   * 遍历页面所有 `<div>`、`<article>`、`<section>` 元素。
   * 计算每个节点的特征分：`Score = 中文字符数 * 1.0 + 中文标点数（，。！？“”） * 3.0 - 内部<a>标签字符数 * 5.0`。
   * 选取得分最高的节点，剔除其中的 `<script>`、`<style>`、`<a>` 广告链接及常见防盗水印词，按 `<p>` 或 `<br>` 分割并清理首尾空白，输出纯净段落文本。
2. **目录识别与回溯算法**：
   * 若当前页是正文页，自动查找页面内包含「目录」「章节列表」「返回书页」字样的 `<a>` 链接，后台静默请求该目录页 HTML。
   * 扫描目录页中所有包含大量同级 `<a>` 标签的容器，过滤掉导航栏与底部链接，匹配章回格式（正则 `/第[零一二三四五六七八九十百千万0-9]+[章回节卷]/` 或连续数字前缀），按 DOM 顺序生成有序章节列表。
3. **高级兜底规则**：允许用户针对特定域名配置简单的 CSS 选择器（如 `tocSelector: "#list dd a"`, `contentSelector: "#content"`），保存后同域名书籍自动复用。

#### C. 原生阅读器与预加载队列
* **预加载机制**：用户打开第 $N$ 章时，后台任务队列（限制最大并发数 `2`）自动抓取第 $N+1$ 至 $N+3$ 章的网页 HTML，运行正文提取逻辑并写入 SQLite 数据库。翻页时优先读取本地缓存，实现零延迟切换。
* **阅读器排版**：支持 4 种背景主题（纯白 `#FFFFFF`、羊皮纸 `#F5EFE0`、护眼绿 `#DCE4DC`、OLED 纯黑 `#000000`），支持调节字号（14pt–28pt）、行距、边距，支持「左右滑动分页」与「上下连续滚动」两种模式。

---

## 4. 数据库 Schema 设计 (`GRDB.swift`)

所有业务数据统一存储在本地 `app_database.sqlite` 中，核心表结构如下：

```swift
import Foundation
import GRDB

// 1. 影视源配置表
struct VideoSourceConfig: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "video_sources"
    var id: String              // UUID
    var name: String            // 源名称
    var type: String            // "cms_json" | "js_script"
    var content: String         // API URL 或 JS 脚本源码
    var isEnabled: Bool
    var sortOrder: Int
}

// 2. 影视收藏与观看历史表
struct VideoRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "video_records"
    var id: String              // "\(sourceId)_\(vodId)"
    var sourceId: String
    var vodId: String
    var title: String
    var coverURL: String
    var isFavorite: Bool
    var lastEpisodeIndex: Int
    var lastPositionSec: Double
    var introSkipSec: Double
    var updatedAt: Date
}

// 3. 音乐曲目与本地歌单表
struct MusicTrack: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "music_tracks"
    var id: String              // "\(server)_\(trackId)"
    var server: String          // "netease" | "tencent"
    var trackId: String
    var name: String
    var artist: String
    var albumPic: String
    var isFavorite: Bool
    var addedAt: Date
}

// 4. 小说书架表
struct NovelBook: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "novel_books"
    var bookId: String          // tocURL 的 SHA256
    var title: String
    var author: String?
    var tocURL: String          // 目录页源地址
    var currentChapterIndex: Int
    var scrollOffset: Double
    var customRuleJSON: String? // 可选自定义 CSS 选择器规则
    var updatedAt: Date
}

// 5. 小说章节与正文缓存表
struct NovelChapter: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "novel_chapters"
    var chapterId: String       // "\(bookId)_\(index)"
    var bookId: String
    var index: Int
    var title: String
    var sourceURL: String
    var content: String?        // 提取清洗后的正文，未缓存时为 nil
}
```

---

## 5. 推荐工程目录结构

```text
MediaHub/
├── App/
│   ├── AppDelegate.swift              # 配置 AVAudioSession、远程控制中心
│   ├── SceneDelegate.swift            # 初始化 MainTabBarController
│   └── MainTabBarController.swift     # 4 Tab 导航骨架 + 全局悬浮 MiniPlayerView
├── Core/
│   ├── Database/
│   │   └── DatabaseManager.swift      # GRDB 初始化、建表迁移 (DatabaseMigrator)
│   ├── Network/
│   │   └── NetworkClient.swift        # 封装 async/await 请求、超时熔断、User-Agent
│   └── JSEngine/
│       └── JSSandboxEngine.swift      # JavaScriptCore 封装，注入 httpGet/httpPost 桥接
├── Modules/
│   ├── Video/
│   │   ├── Engine/                    # CMSParser.swift, JSVideoSource.swift, VideoAggregator.swift
│   │   ├── Player/                    # HybridVideoPlayerView.swift (AVPlayer + KSPlayer 切换与手势)
│   │   └── Views/                     # VideoHomeView.swift, VideoDetailView.swift
│   ├── Music/
│   │   ├── Service/                   # MetingService.swift, AudioPlayerManager.swift (单例播放引擎)
│   │   └── Views/                     # MusicHomeView.swift, MiniPlayerView.swift, FullPlayerView.swift
│   ├── Reader/
│   │   ├── Browser/                   # NovelBrowserViewController.swift (WKWebView + 广告拦截)
│   │   ├── Extractor/                 # ReadabilityExtractor.js, NovelParserService.swift
│   │   └── Views/                     # BookshelfView.swift, NovelReaderView.swift (分页与排版引擎)
│   └── Settings/
│       └── Views/                     # SettingsView.swift (源管理、Meting API 配置、缓存清理)
└── Resources/
    ├── ReadabilityExtractor.js        # 注入浏览器的通用目录与正文提取脚本
    └── AdBlockRules.json              # WKContentRuleList 基础拦截规则
```

---

## 6. 给 AI IDE 的分步执行指令（Prompts）

在 Cursor / Windsurf 中导入本 `.md` 文档后，建议按以下顺序逐步下达开发指令，以确保每个模块编译通过且质量可控：

1. **Step 1：初始化工程骨架与数据库**
   > `@ios_media_hub_spec.md 请根据第 1、2、4、5 节规范，搭建项目的 UIKit + SwiftUI 混合导航骨架（MainTabBarController）、GRDB 数据库建表迁移管理器（DatabaseManager），以及遵循原生 iOS 毛玻璃风格的全局悬浮 MiniPlayerView 占位组件。确保兼容 iOS 15.0+，无任何花哨渐变或自定义异形样式。`
2. **Step 2：实现音乐模块与 Meting 接口**
   > `@ios_media_hub_spec.md 请实现第 3.2 节的音乐模块：编写 MetingService 对接 https://api.qijieya.cn/meting/（支持搜索、歌单导入、歌词获取），实现单例 AudioPlayerManager（处理 302 音频流播放、锁屏信息更新与线控），并完善全屏播放器与同步滚动 LRC 歌词界面。`
3. **Step 3：实现影视双模源引擎与播放器**
   > `@ios_media_hub_spec.md 请实现第 3.1 节的影视模块：编写 CMS 苹果 JSON 解析器与基于 JavaScriptCore 的 JSSandboxEngine（注入 httpGet/httpPost），实现多源并发搜索聚合，并封装支持亮度/音量/倍速手势及片头跳过的播放器视图。`
4. **Step 4：实现内置浏览器与小说阅读器**
   > `@ios_media_hub_spec.md 请实现第 3.3 节的小说模块：构建 WKWebView 内置浏览器，编写注入网页的 ReadabilityExtractor.js（实现正文密度提取与章回目录识别），并完成支持后台预加载 3 章、4 种护眼主题及分页/滚动切换的原生阅读器。`