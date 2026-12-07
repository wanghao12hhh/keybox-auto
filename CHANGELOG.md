# Changelog

## v2.0.0
- 新增通用 WebUI 桥接层 `webroot/bridge.js`，自动探测五种执行接口签名
  （`cbname` / `sync` / `cbfunc` / `cb2` / `spawn`），适配 KernelSU、
  KernelSU-Next、SukiSU、APatch、MMRL WebUI
- 修复桥接层把自身当候选对象导致的栈溢出
- 新增「环境诊断」按钮，可导出桥对象与探测记录便于排障

## v1.1.1
- 新增下载代理与自定义索引地址
- 无网络时 4 秒快速失败，不再长时间卡住
- 修复清空配置写入字面量 `""` 的问题

## v1.1.0
- 新增 Google 官方 CRL 吊销检测
- 新增轻量模式（默认开启，无常驻进程）

## v1.0.2
- 修复 zip 内多套一层目录导致安装器报 `specified file not found in archive`
- 补齐 META-INF 安装入口

## v1.0.0
- 首个版本
