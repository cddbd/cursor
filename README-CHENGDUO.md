# 程多短剧（自有改版）

基于开源项目「有个果」OOIUa/hongguo-ios（GPL-3.0-only）改版的 iOS 客户端，
显示名「程多短剧」，Bundle ID `cn.7myz.hongguo`，版本 1.0.0 (1)，iOS 16+。

与上游的差异：
- 品牌：名称、图标、Bundle ID 改为自有；与上游版是两个独立 App，登录/历史不迁移。
- 新增单集点赞（播放页爱心按钮，登录红果账号后可用）。
- 新增发弹幕（播放页「发弹幕」，带当前播放时间偏移，登录后可用，发送后本地即时显示）。
- 移除指向 上游 的应用内更新与全能签源；关于页保留上游出处与 GPL 许可。

构建：GitHub Actions `Build unsigned IPA`（macos-latest）产出无签名 IPA，
用自己的证书（Feather/ESign 等）签名安装。本地 macOS 也可跑
`bash scripts/build-unsigned.sh`。

许可：GPL-3.0-only，见 LICENSE 与 Resources/ThirdPartyNotices.txt；
分发时须附对应源码。点赞/发弹幕协议参考 PhoenixReadApi（MIT）。
