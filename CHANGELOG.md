# Changelog

## v2.2.0
- **新增 OMK / CMK 支持**：自动识别 Oh My Keymint / Custom My Keymint，写入
  `/data/misc/keystore/omk/keybox.xml`；原子替换，保留属主 `1017:1017`、0600 权限与
  SELinux 上下文，OMK watcher 自动热加载（不重启 keystore2）
- **修复「快到期了还显示正常/已是最新」**：
  - 索引筛选补上 `status` 与 `crl_revoked`：不再选入 revoked / banned 条目
  - 当前证书元数据持久化到 `current.meta`，索引删条目后仍能显示到期与厂商
  - 状态徽标区分已过期 / 已吊销 / 评级异常，并给出提示
- **修复厂商不一致**：按 `ro.product.manufacturer` 优先匹配索引里的 manufacturer
  （prefer / strict / off 三档），减少「密钥证明厂商信息不一致」检测
- **修复「可用来源」与描述不符**：list 只返回真正通过校验的条目，显示厂商与是否匹配本机
- **修复自动更新策略**：仅在当前证书缺失 / 失效 / 临期（`renew_days`，默认 3 天）/ 厂商不符时替换；
  更新失败不再误报成功，未成功不写间隔戳
- **修复**：条目与当前一致时返回 `unchanged`，不重复写文件、不刷备份
- **修复**：`use` 指定条目同样执行完整校验；strict 模式拒绝跨厂商，prefer 模式允许但标记
- **修复**：`update` / `list` / `auto` 的 JSON 字段与日志；备份按目标区分并可各自恢复
- **修复**：无证书时 `certs` 计数输出异常（`0\n0`）导致 JSON 失效
- **修复**：索引探测失败时无限制使用过期缓存，改为最多 7 天；失败提示更明确
- **UX**：CRL 不可达提示明确「不代表证书被吊销」；WebUI 新增更新目标、厂商匹配、提前续期设置
- 新增配置项：`target`（auto/tricky/omk/both）、`manufacturer_filter`、`renew_days`


## v2.1.1
- **修复更新后新证书不生效**：`kill` 用的是 SIGTERM，keystore2 常忽略；
  改为 SIGKILL 并轮询等待新进程起来（已验证 init 会自动拉起）
- 更新结果里返回 `ks_running`，能看出 keystore2 是否真的在跑
- 重启失败会写日志提示「请手动重启手机」


## v2.1.0
- **响应速度**：`status` 从 18 秒降到 0.23 秒，`check`/`list`/`crl` 全部 250 ms 内
  - 索引解析从「每条记录 9 次 sed」改为单次 awk
  - 到期时间查询改为只匹配命中的那一条
- **网络超时**：下载从 20 秒压到 6 秒，失败立即返回，不再逐个尝试多个下载器
- **探测缓存**：WebUI 记住上次成功的 exec 模式，重开面板不再重复探测
- **离线容错**：网络失败时保留上次的来源列表与备份列表，不再清空
- **脚本兜底**：WebView 过旧导致脚本未加载时，页面给出明确提示
- 索引 5 分钟内不重复下载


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
