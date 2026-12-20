# 音理 iOS（NeriPlayer-iOS）

一个精简的 iOS 版「音理音理」，核心目标是 **和安卓/桌面端互通的「一起听」**。

这是一份**未签名源码工程**，需自行编译、签名、侧载。当前为 0.1.0 早期版本，第一次云端编译很可能需要根据报错迭代。

## 保留 / 砍掉的功能

**保留：**
- 一起听（对接 NeriPlayer-LTW 官方协议，可与安卓端、桌面端进同一房间）
- 网易云在线播放（搜索、歌单队列、逐字歌词）
- 本地音乐播放（从「文件」App 导入）
- 10 段均衡器界面

**砍掉（iOS 上做不了或难度过高）：**
- USB 独占输出 / DLNA / UPnP
- 悬浮窗歌词 / 状态栏歌词 / CarPlay / Shizuku 厂商隐藏 API
- 卡拉 OK 人声分离

## 架构

```
App/            App 入口 + 主 Tab + 全屏播放器
Core/
  Models/       Track / RoomState / PlaybackState 等（严格对齐 LTW 服务端 JSON）
  ListenTogether/  LTWClient — HTTP 建/入房 + WebSocket 同步 + 控制事件 + 心跳 + 时间校正
  Netease/      weapi 加密（双 AES + RSA）+ 搜索/播放地址/歌词
  Playback/     AVPlayer 播放引擎 + EQ
  Lyrics/       LRC / YRC 歌词解析
  Local/        本地音乐（安全作用域书签）
  AppCoordinator  把播放、同步、歌词串起来的中枢（处理回声抑制、远端状态应用）
Features/       搜索 / 音乐库 / 一起听 / 设置 / 播放器 / 迷你播放条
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

1. 设置页填入网易云 `MUSIC_U` Cookie 和昵称
2. 发现页搜索歌曲，点播放（会填入当前队列）
3. 一起听页填入你的 Workers 地址
4. 房主：点「创建房间」，邀请链接自动复制到剪贴板，发给朋友
5. 听众：粘贴邀请链接，点「加入」

## 已知限制

- **网易云 weapi 加密**用 CommonCrypto（AES-CBC + PKCS7）+ Security（RSA）原生实现，网易云接口变动可能导致失效；如失效可改为自建 NeteaseCloudMusicApi 代理
- **EQ 界面** adjusts 参数但当前 AVPlayer 输出未接入 AVAudioUnitEQ 处理链（需改成 AVAudioEngine 播放才能生效）
- 本地歌曲无法在房间分享（服务端明确拒绝 `channelId == "local"`）
- 未做歌单云同步、听歌统计等周边功能
- 首次编译可能报错，需要把 Actions 日志发回来迭代修复

## 免责声明

非官方项目，仅供学习交流。不提供任何音乐资源，音源来自你自己的网易云账号授权。请遵守网易云用户协议与当地法律。
