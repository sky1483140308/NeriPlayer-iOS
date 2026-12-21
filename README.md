# 音理 iOS（NeriPlayer-iOS）

一个精简的 iOS 版「音理音理（NeriPlayer）」，核心是 **和安卓/桌面端互通的「一起听」**，并补齐网易云的完整使用体验（对齐原项目 README 的功能设计）。

这是一份**未签名源码工程**，需自行编译、签名、侧载。当前为 0.6.0，GitHub Actions 云端编译。已生成原生 AppIcon（红橙渐变 + 音符声波）。

## 功能（对齐原项目平台现状）

**网易云（在线主音源）：**
- 登录：网页登录（内置网页手机号验证码 / 一键登录，对齐安卓原版）/ 二维码扫码 / 手动 Cookie
  - 网易云 2026-12 已拦截明文验证码接口（401 ENC）与加密登录（8821 风控），因此与安卓原版一致改用内嵌网页登录 + 扫码登录
- 首页：问候与日期、搜索入口、继续播放（最近播放持久化）、每日推荐（登录后）、私人漫游、雷达歌单（时光/宝藏/新歌/乐迷/神秘雷达）、推荐歌单、热门榜单、新歌速递
- 探索页：搜索框 + 音源切换（网易云 / 哔哩哔哩 / YouTube Music / 链接）+ 搜索历史 + 分类歌单卡片瀑布流（全部/流行/影视原声/华语/怀旧/摇滚/民谣/电子/二次元等）
- 搜索：单曲 / 歌单 / 专辑 / 歌手分类（cloudsearch 带封面），链接解析支持网易云歌曲/歌单、B站视频与 YouTube 视频（watch / youtu.be / music.youtube.com / 11 位 ID）
- 歌单 / 排行榜详情，一键播放全部
- 播放音质：标准 / 极高 / 无损 / Hi-Res（会员音质受账号权限约束）
- LRC / YRC 逐字歌词 + 翻译
- 账号信息（昵称 / UID）
- **多源兜底（对齐安卓原版多源共用队列架构）**：网络/自建库多源共用同一播放队列，网易云歌曲播放失败按「音质逐级降级 → 本地曲库匹配（时长±8s·歌名/歌手一致）→ B 站自动换源（3 组查询 + 评分 ≥70 + 分 P 选择 + 最多 2 个备用流）→ 试听片段兜底」解析；队列中的歌曲保持原平台身份，歌词/封面/一起听 stableKey 不变，仅实际音频来自替代源（播放栏显示「B站音源 / 本地音源 / 共享音源」徽标）；瞬时失败退避重试 5 次，播放中断先刷新地址/切备用流续播，彻底失败自动下一首（连续失败 10 次停止）；设置页「多源兜底」可分别开关 B 站换源与本地匹配；一起听房主换源后会把实际音频链接随房间下发供听众复用；B 站音频流自动注入 Referer/浏览器 UA（登录后含 Cookie）与 MP4 MIME 声明（修复 AVPlayer 无请求头被 CDN 403 拒绝导致换源后无声/秒跳歌），并按 upos → bilivideo → mountaintoys 顺序使用备用 CDN 地址
- **换源提速（0.3.4）**：网易云首选音质只请求一次（无版权时其余音质并发降级，不再 8 档串行）；3 组 B 站「无损」查询并发搜索；候选最多 3 路并发解析，先到先用并取消其余；用明文 `/x/player/pagelist`（~0.09s）快路径替代 `wbi/view` 选分 P；已解析候选与音频流 15 分钟缓存复用、搜索结果 60 秒缓存；启动预热 wbi mixinKey 与设备指纹（并发去重），首次换源少 1~2 次请求延迟

**YouTube Music（在线音源，0.3.4 新增）：**
- 在「探索」页切换到 YouTube，搜索歌曲并播放音频流（InnerTube `music.youtube.com/youtubei/v1/search`，WEB_REMIX 客户端，游客可搜索）
- 播放：`youtubei/v1/player` 多客户端依次尝试（IOS → ANDROID_VR → WEB_REMIX → ANDROID → WEB_CREATOR → TVHTML5），解析 `streamingData.adaptiveFormats` 音频轨，优先 AVPlayer 原生支持的 audio/mp4（m4a/AAC）并按码率取最高；googlevideo 音频流自动带 Referer/Origin/UA
- 登录：内置 Google 登录网页（WebView 抓 Cookie）或手动粘贴 Cookie（需含 SAPISID / __Secure-3PSID 等），自动生成 SAPISIDHASH 授权头并携带 visitorData；设置页与探索页均有账号入口
- 若当前网络出口被 YouTube 判定为人机验证（`LOGIN_REQUIRED`），会提示登录账号或切换网络；链接解析支持 YouTube 链接与视频 ID

**哔哩哔哩（在线音源）：**
- 在「探索」页切换到哔哩哔哩，搜索视频并播放其音频流
- wbi 签名（对齐安卓原版），DASH 纯音频轨，按带宽选最高音质；支持多 P（自动取第一个分 P 的 cid）
- 账号登录：扫码登录（passport 官方二维码接口轮询）/ 手动粘贴 Cookie（JSON 或 `k=v;` 或 SESSDATA）；设置页与搜索页均有入口
- 登录后请求携带 Cookie，音质更好、解析更稳定

**其他：**
- 一起听（对接 NeriPlayer-LTW 官方协议与官方默认服务器 `https://neriplayer.hancat.work`，可与安卓端、桌面端进同一房间）
- 全屏播放器：封面 / 歌词分页，歌词自动居中平滑滚动，进度拖动松手后才 seek；播放队列面板
- **手势适配（0.3.4）**：全屏播放页任意位置（歌词页顶部区域）可跟手下滑收起，封面双击播放/暂停；迷你播放栏左右滑切歌、上滑展开播放页；所有弹窗/登录页/歌单详情/排行榜/队列面板支持左边缘右滑关闭；提示条点击可立即关闭
- 迷你播放栏挂在每个 Tab 内容底部（Tab 栏之上），不遮挡底部 Tab
- 本地音乐播放（从「文件」App 导入）
- 10 段均衡器界面

**0.6.0 严格对标安卓源码（修正 0.5.0 误读）：**
- 评论：对齐安卓 `NowPlayingCoverTopActions`，播放页顶栏为「喜欢 / 评论 / 更多」三个一级按钮，评论按钮（仅网易云曲目有评论来源时显示）点击弹出评论面板；媒体库不再设「评论」分区（安卓评论从来不是媒体库标签）。
- 媒体库一级标签对齐安卓 `LibraryScreen`：本地 / 收藏 / 网易云 / 下载 / 统计 / 自建（可横滑的胶囊标签，对齐 `LibraryMainTabs`）。
  - 本地（`LibraryTab.LOCAL` / `LocalPlaylistList`）：系统歌单「我喜欢的音乐」+ 自建歌单 + 本地导入音乐。
  - 收藏（`LibraryTab.FAVORITE`）：收藏的歌单（取消收藏同步网易云 `/api/playlist/subscribe`）。
  - 网易云（`LibraryTab.NETEASE` / `LibraryScreenNeteaseContent`）：账号「我的收藏」——歌单 / 专辑二级分类、搜索（名称 / ID / 播放数 / 曲目数 / 封面，对齐 `NeteaseLibrarySearch.kt`）、云盘入口行、歌单行「播放数 · 曲目数首」（`formatPlayCount`）、歌单详情与专辑详情播放。
- 网易云接口：`/weapi/user/playlist`（`uid/offset/limit/includeVideo=true`，补 `playCount`/`subscribed`、封面 http→https）、`/weapi/song/like/get`、WEAPI 请求带 `csrf_token` 查询参数；新增 EAPI（AES-ECB + 固定 key `e82ckenh8dichen8`）调用 `/eapi/mine/rn/resource/list` 拉取收藏专辑（解析 `data.mainCollectInfo.mineAllTabDto.dataList`），`/weapi/v1/album/<id>` 拉取专辑歌曲；「我的收藏」三项各自独立容错，一项失败不影响其余展示。
- 首页启动校验登录后自动预拉「我的收藏」，进入网易云标签页/下拉刷新/登录成功/点爱心后都会同步。

**0.5.0 严格按安卓源码对齐：**
- 锁屏 / 控制中心：写入 MPNowPlayingInfoCenter（标题 / 歌手 / 专辑 / 封面 / 时长 / 进度 / 速率 / 队列序号），注册 MPRemoteCommandCenter（播放暂停 / 上下曲 / 拖动进度 / 喜欢），对应安卓 MediaSession metadata + playbackState + 常驻通知。
- 爱心：网易云登录曲目按安卓 `buildSongLikeParams` 调 `/weapi/radio/like`（alg=itembased, trackId, like, time=3），同步到账号「我喜欢的音乐」并本地双写；支持同步到 Spotify 已按赞歌曲。
- 歌单：按 `/weapi/user/playlist` + `/weapi/song/like/get` 拉取网易云收藏歌单与「我喜欢」，按 `specialType==5 && creator.userId==uid` 识别liked歌单，按 `/api/v6/playlist/detail?s=8` 展开曲目。
- Spotify：Client ID + PKCE OAuth（ASWebAuthenticationSession，回调 `neriplayer://spotify-callback`）、搜索 / 我的歌单 / 收藏歌曲、爱心与歌单收藏同步、Web API 播放控制（需 Premium）。

**0.4.1 向安卓看齐：**
- 媒体库分区：本地 / 喜欢 / 歌单 / 下载 / 统计 / 云盘 / 自建服务器，安卓式分段切换
- 本地「我喜欢的音乐」、自建歌单（新建 / 加入 / 删除）、收藏歌单（本地 + 网易云同步）
- 离线下载：完整音源存到 App 沙盒，断网可播；试听片段与付费歌曲拒绝下载
- 播放统计（今日 / 本周 / 总计、最常听歌手与歌曲）、网易云云盘、网易云评论区
- 播放页：睡眠定时（播完本首 / N 分钟）、倍速、下载、加入歌单、AirPlay 输出路由、逐字卡拉 OK 歌词开关
- 通话 / Siri / 闹钟中断自动降音量并在结束后恢复续播（纯本机，不影响一起听房间）
- 自建音乐服务器（Subsonic / Navidrome / Airsonic）：URL / 账号 / 密码设置、搜索、播放、强制转码 MP3
- 首页分区标题改为图标 + 标题 + 右箭头，并新增 B站音乐入口- 原生 AppIcon + 红色主题色

**砍掉（iOS 上做不了或难度过高，同原项目差异）：**
- USB 独占输出 / DLNA / UPnP
- 悬浮窗歌词 / 状态栏歌词 / CarPlay / Shizuku 厂商隐藏 API
- 卡拉 OK 人声分离

## 架构

```
App/            App 入口 + 主 Tab + 全屏播放器
Core/
  Models/       Track / RoomState / PlaybackState 等（严格对齐 LTW 服务端 JSON）
  ListenTogether/  LTWClient — HTTP 建/入房 + WebSocket 同步 + 控制事件 + 心跳 + 时间校正
  Netease/      明文 /api 接口（实测稳定）+ 搜索/发现/歌单/排行榜/登录/播放地址/歌词/音质
                （旧 weapi 加密接口已被网易云风控返回空响应，故改用明文接口）
  Bilibili/     wbi 签名 + 搜索 + 明文 pagelist + DASH 纯音频流解析
  YouTube/      InnerTube 搜索 + 多客户端 player 回退 + Cookie/SAPISIDHASH 登录
  Playback/     AVPlayer 播放引擎 + EQ + 睡眠定时 + 离线下载
  Lyrics/       LRC / YRC 逐字歌词解析
  Local/        本地音乐（安全作用域书签）
  Library/      用户数据层：喜欢 / 歌单 / 收藏 / 下载 / 播放统计
  Subsonic/     Navidrome / Airsonic 相容 REST 客户端
  AppCoordinator  把播放、同步、歌词串起来的中枢（处理回声抑制、远端状态应用）
Features/       发现 / 探索 / 媒体库 / 歌单详情 / 排行榜详情 / 登录 / 一起听 / 设置 / 播放器 / 迷你播放条 / 评论
```

## 一起听协议（关键）

对接 [NeriPlayer-LTW](https://github.com/TheSmallHanCat/NeriPlayer-LTW) 服务端：

- **HTTP**：`POST /api/rooms` 建房、`POST /api/rooms/:id/join` 入房
- **WebSocket**：`welcome` / `room_state_updated` / `control_result` / `np_ping`
- **控制事件**：`PLAY` / `PAUSE` / `SEEK` / `SET_TRACK` / `HEARTBEAT` 等；听众用 `REQUEST_*`
- **身份**：`userUuid` 必须是 UUID v1-v5 小写；昵称 1-24 位（中文/字母/数字）
- **房间号**：6 位大写字母+数字
- **进度同步**：用服务端的 `expectedPositionMs` + `nowMs` 校正本地时间
- **心跳**：每 15 秒（服务端 45 秒超时挂起）

## 编译 IPA

### 前置
1. 一个 GitHub 账号（免费即可）
2. 一起听默认已指向官方服务器 `https://neriplayer.hancat.work`（无需部署）；如想自建，可部署 [NeriPlayer-LTW](https://github.com/TheSmallHanCat/NeriPlayer-LTW) 到 Cloudflare Workers，再在「一起听 → 一起听服务器」里填自定义地址

### 步骤
1. 把本目录推到你的 GitHub 仓库：
   ```bash
   cd NeriPlayer-iOS
   git init
   git add .
   git commit -m "init"
   git remote add origin https://github.com/<你的用户名>/<仓库名>.git
   git push -u origin main
   ```
2. GitHub 仓库 → Actions → 允许 workflow → 等待 `Build NeriPlayer iOS IPA` 跑完
3. 在 Actions 运行页面底部 Artifacts 下载 `NeriPlayer-unsigned-ipa`
4. 解压得到 `NeriPlayer.ipa`（未签名）

### 签名安装
未签名 IPA 需要用工具用自己的 Apple ID 签名侧载（免费账号 7 天有效）：
- **AltStore / SideStore**（推荐，设备端自签）
- **Sideloadly**（电脑端签名）

### 本地编译（有 Mac 的话）
```bash
brew install xcodegen
xcodegen generate --spec project.yml
open NeriPlayer.xcodeproj
```
在 Xcode 里选自己的 Team 签名后编译到真机。

## 使用

1. 设置 → 网易云账号 → 登录（手机号验证码 / 二维码扫码），或高级里手动填 Cookie。**不登录无法获取播放地址**（网易云现状）
2. 设置 → 哔哩哔哩账号 → 登录（扫码 / 粘贴 Cookie）；也可在「搜索」页切到哔哩哔哩后点右上「登录 B站」
3. 发现页浏览推荐歌单 / 排行榜 / 新歌；点歌单进详情，点「播放全部」
4. 搜索页按单曲 / 歌单 / 专辑 / 歌手分类搜索；切到哔哩哔哩可搜视频播放音频
5. 设置 → 播放音质选标准 / 极高 / 无损 / Hi-Res（无损/Hi-Res 需会员）
6. 设置 → 一起听身份填昵称（中文/字母/数字，1-24 位）
7. 房主：先播放一首歌 → 一起听页点「创建房间并复制邀请」，邀请链接自动复制，发给朋友（安卓/桌面/iOS 均可）
8. 听众：把邀请链接粘贴到「加入好友的房间」，点「加入房间」；房间内可看到成员列表与连接状态

## 已知限制

- **网易云接口**：数据接口使用明文 `/api/*`（实测稳定）；登录使用网页登录 / 扫码 / Cookie（明文验证码接口被 401 ENC 拦截，weapi 加密登录被 8821 风控）
- **播放地址需登录**：网易云现在要求登录态才返回 URL，未登录时搜索/歌单能看但点播放会提示检查登录
- **EQ 界面** adjusts 参数但当前 AVPlayer 输出未接入 AVAudioUnitEQ 处理链（需改成 AVAudioEngine 播放才能生效）
- 本地歌曲无法在房间分享（服务端明确拒绝 `channelId == "local"`）
- Spotify / DLNA 投送 / GitHub-WebDAV 歌单同步 / Widget 暂未提供（需外部 Client ID、局域网权限或额外 App Group target）
- 一起听房间仅支持在线歌曲（云端房间限制）

## 免责声明

非官方项目，仅供学习交流。不提供任何音乐资源，音源来自你自己的网易云账号授权。请遵守网易云用户协议与当地法律。
