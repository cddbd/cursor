# 批量 video_tab 资源

本目录只用于维护随应用分发的资源。平时编译、安装和播放使用已提交的文件，
不需要手机安装 Node 或连接电脑。

脚本只导出一个分集的批量 video_tab 请求入口。它没有设备注册、账号、文件、
网络或远程脚本加载能力。原生端提供受限的随机数和摘要函数，并在发送前验证
请求目标、分集、会话和请求头。

## 离线测试

在本目录用 Node.js 22 或 24 运行 `node verify.cjs`。测试使用合成数据，
在缺少网络 API 的独立环境中检查已打包接口。

## 复现构建

将固定版本的源文件检出到独立目录，保持原始字节和换行格式。进入本目录，
将环境变量 `VIDEO_TAB_SOURCE_DIR` 指向该目录，运行：

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm run build -- --check
npm test
```

`--check` 仅核对生成结果。iOS 资源在 `Sources/Networking/VideoTabRequest.js`。
依赖 buffer、base64-js、ieee754 的许可保留在生成文件开头。
