# 音理 iOS（NeriPlayer-iOS）

一个精简的 iOS 版「音理音理（NeriPlayer）」，核心是 **和安卓/桌面端互通的「一起听」**，并补齐网易云的完整使用体验（对齐原项目 README 的功能设计）。

这是一份**未签名源码工程**，需自行编译、签名、侧载。当前为 0.2.1，GitHub Actions 云端编译。已生成原生 AppIcon（红橙渐变 + 音符声波）。

## 功能（对齐原项目平台现状）

**网易云（在线主音源）：**
- 登录：手机号验证码 / 二维码扫码 / 手动 Cookie
- 发现页：推荐歌单、排行榜、新歌速递
- 歌单 / 排行榜详情，一键播放全部
- 搜索：单曲 / 歌单 / 专辑 / 歌手分类
- 播放音质：标准 / 极高 / 无损 / Hi-Res（会员音质受账号权限约束）
- LRC / YRC 逐字歌词 + 翻译
- 账号信息（昵称 / UID）

**哔哩哔哩（在线音源）：**
- 在「搜索」页切换到哔哩哔哩，搜索视频并播放其音频流
- wbi 签名（对齐安卓原版），DASH 纯音频轨，无需登录
- 支持多 P 视频（自动取第一个分 P 的 cid）

**其他：**
- 一起听（对接 NeriPlayer-LTW 官方协议，可与安卓端、桌面端进同一房间）
- 本地音乐播放（从「文件」App 导入）
- 10 段均衡器界面
- 原生 AppIcon + 红色主题色

**砍掉（iOS 上做不了或难度过高，同原项目差异）：**
- USB 独占输出 / DLNA / UPnP
- 悬浮窗歌词 / 状态栏歌词 / CarPlay / Shizuku 厂商隐藏 API
- 卡拉 OK 人声分离
- YouTube Music 音源（需 player.js 签名模块，暂未接入）

## 架构

```
App/            App 入口 + 主 Tab + 全屏播放器
Core/
  Models/       Track / RoomState / PlaybackState 等（严格对齐 LTW 服务端 JSON）
  ListenTogether/  LTWClient — HTTP 建/入房 + WebSocket 同步 + 控制事件 + 心跳 + 时间校正
  Netease/      明文 /api 接口（实测稳定）+ 搜索/发现/歌单/排行榜/登录/播放地址/歌词/音质
                （旧 weapi 加密接口已被网易云风控返回空响应，故改用明文接口）
  Bilibili/     wbi 签名 + 搜索 + pagelist + DASH 纯音频流解析
  Playback/     AVPlayer 播放引擎 + EQ
  Lyrics/       LRC / YRC 歌词解析
  Local/        本地音乐（安全作用域书签）
  AppCoordinator  把播放、同步、歌词串起来的中枢（处理回声抑制、远端状态应用）
Features/       发现 / 搜索 / 歌单详情 / 排行榜详情 / 登录 / 音乐库 / 一起听 / 设置 / 播放器 / 迷你播放条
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
2. 部署好 LTW 服务端（[一键部署到 Cloudflare Workers](https://github.com/TheSmallHanCat/NeriPlayer-LTW)），拿到 `https://xxx.workers.dev`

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
2. 发现页浏览推荐歌单 / 排行榜 / 新歌；点歌单进详情，点「播放全部」
3. 搜索页按单曲 / 歌单 / 专辑 / 歌手分类搜索
4. 设置 → 播放音质选标准 / 极高 / 无损 / Hi-Res（无损/Hi-Res 需会员）
5. 设置 → 一起听身份填昵称
6. 一起听页填入你的 Workers 地址
7. 房主：点「创建房间」，邀请链接自动复制到剪贴板，发给朋友
8. 听众：粘贴邀请链接，点「加入」

## 已知限制

- **网易云 weapi 加密**用 CommonCrypto（AES-CBC + PKCS7）+ Security（RSA）原生实现，网易云接口变动可能导致失效；接口路径已按 2026-12 实测校准（推荐歌单 `/weapi/personalized/playlist`、歌单详情 `/weapi/v3/playlist/detail` 等）
- **播放地址需登录**：网易云现在要求登录态才返回 URL，未登录时搜索/歌单能看但点播放会提示检查登录
- **EQ 界面** adjusts 参数但当前 AVPlayer 输出未接入 AVAudioUnitEQ 处理链（需改成 AVAudioEngine 播放才能生效）
- 本地歌曲无法在房间分享（服务端明确拒绝 `channelId == "local"`）
- 未做歌单云同步、听歌统计、评论、Bilibili / YouTube Music 音源等周边功能
- 一起听房间仅支持在线歌曲（云端房间限制）

## 免责声明

非官方项目，仅供学习交流。不提供任何音乐资源，音源来自你自己的网易云账号授权。请遵守网易云用户协议与当地法律。
