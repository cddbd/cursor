# 程多短剧

iOS 短剧观看客户端，显示名「程多短剧」，Bundle ID `cn.7myz.hongguo`，
版本 1.0.0 (1)，iOS 16+，原生 SwiftUI，签名、解密与播放均在本机完成。

功能：

- 账号登录（扫码 / 手机验证码 / 网页登录）
- 云端与本机历史记录、断点续播、收藏同步
- 单集点赞、评论查看与发表、弹幕查看与发送
- 集间无缝连播（提前预加载下一集）、下载离线观看、投屏

构建：GitHub Actions `Build unsigned IPA`（macos-latest）产出无签名 IPA，
用自己的证书签名安装。本地 macOS 也可运行 `bash scripts/build-unsigned.sh`。

本应用为非官方客户端，与内容平台无隶属关系。

1.0.8：点赞修复、预约上线提醒与下一季预约、缓存自动清理。
