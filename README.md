# WeiboIOS

`Android_16_Weibo` 的纯原生 **Swift + SwiftUI（iOS 17+）** 移植工程，通过 **XcodeGen + GitHub Actions（`macos-15`）** 云端编译并产出未签名 `IPA`。

## 已移植核心功能

- **账号与登录**：`WKWebView` 微博网页登录、自动同步 Cookie 与 `X-XSRF-TOKEN`、多账号切换与删除（Cookie 保存在 Keychain）。
- **首页信息流**：最新微博 / 原创 / 好友圈 / 我的收藏 / 我的赞 / 热门频道切换（支持点击顶部标题或长按底栏「首页」切换）、下拉刷新、触底翻页。
- **微博卡片与富文本**：@提及 / `#话题#` / 链接高亮、九宫格图片（GIF / LIVE 标记）、视频封面卡片、转发引用卡片、点赞/评论/转发/收藏。
- **详情与互动**：长文本自动展开、评论 / 转发标签切换、按时间 / 按热度排序、发评论、回复评论、转发（支持同时评论）。
- **媒体查看**：大图左右滑动、双指缩放、双击放大、下拉关闭、保存到相册；`AVPlayer` 视频播放、倍速选择、长按 2x 加速。
- **搜索**：热搜榜、搜索联想、相关用户、微博搜索。
- **个人主页**：我的 / 他人主页、关注/取消关注、微博 / 相册 / 视频 / 赞过标签。
- **消息与设置**：消息页共用登录态 `WKWebView`；主题颜色、深色模式、字号/行距、评论点赞显示、后台音频等设置。

## GitHub Actions 云构建 IPA

1. 在 GitHub 新建一个仓库（建议 Private 私有仓库），将 `iOS_Weibo` 目录内容推送到 `main` 分支：
   ```powershell
   cd d:\Projects\weibo\iOS_Weibo
   git init
   git add .
   git commit -m "Initial iOS SwiftUI port"
   git branch -M main
   git remote add origin https://github.com/<你的用户名>/<仓库名>.git
   git push -u origin main
   ```
2. 推送后，GitHub 会自动触发 `.github/workflows/build-ios.yml`（使用 `macos-15` runner + `xcodegen` + `xcodebuild`）。
3. 构建完成后，在仓库 **Actions → 最新一次运行 → Artifacts** 下载 `WeiboIOS-unsigned-ipa`（解压得到 `WeiboIOS-unsigned.ipa`）。
4. 使用 **TrollStore（巨魔） / AltStore / Sideloadly / 爱思助手** 签名并安装到 iPhone。

## 说明

- 当前环境为 Windows，未在本地执行 Xcode 编译；首次推送到 GitHub Actions 后请观察编译日志，如有任何 Swift 5.9 / iOS 17 API 报错可直接贴回继续修复。
- 本项目仅包含核心 MVP 与常用交互，暂未移植：图片上传发微博、动态照片合成 (`PHLivePhoto`)、画中画自动浮窗、本地时间线离线缓存与表情包本地同步。
