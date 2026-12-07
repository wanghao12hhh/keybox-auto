# Keybox Auto

![banner](assets/banner.png)

自动 / 手动更新 TEE keybox 的 Root 模块，带完整 WebUI。

**解决的问题**：解锁 Bootloader 后 TEE 证明失效，靠 keybox 伪装是常见做法，但公开 keybox 有两个硬伤 —— **有效期通常只有 1～2 周**，且**会被 Google 吊销**（没到期也可能已经不可信）。本模块负责把这两件事变成自动的。

---

## 特性

| 能力 | 说明 |
|---|---|
| 自动更新 | 开机检查一次，之后按间隔（默认 24h，可调）轮询索引 |
| 手动更新 | WebUI 一键操作，或管理器里点模块「操作」按钮 |
| 来源透明 | 每份证书标注文件名、更新日期、剩余天数、三绿评级 |
| 双重校验 | SHA256 与索引声明比对 + XML 结构检查（≥3 张证书、含私钥） |
| 吊销检测 | 对接 Google 官方 CRL，逐张核对当前证书序列号 |
| 自动备份 | 每次替换前备份，保留最近 8 份，可一键恢复 |
| 立即生效 | 更新后可选自动重启 `keystore2`，无需重启手机 |
| 轻量模式 | 默认开启，**无常驻进程** |

## 支持的平台

| 管理器 | WebUI | 说明 |
|---|---|---|
| KernelSU | ✅ | 官方 `ksu.exec(cmd, opts, "回调函数名")` |
| KernelSU-Next | ✅ | 兼容同步返回式 `exec(cmd)` |
| SukiSU / SukiSU-Next | ✅ | 桥对象可能是 `sukisu` 或 `ksud` |
| APatch | ✅ | 桥对象 `apatch` |
| Magisk | ⚠️ 部分 | 需配 KsuWebUI 类应用打开 WebUI，脚本功能不受影响 |
| MMRL WebUI | ✅ | 已纳入候选桥对象 |

WebUI 打开时自动探测以下五种调用方式，副标题显示实际使用的模式：

```
cbname  → exec(cmd, opts, "全局回调函数名")   ← KernelSU 官方
sync    → exec(cmd) 同步返回字符串
cbfunc  → exec(cmd, opts, function)
cb2     → exec(cmd, function)
spawn   → spawn(cmd, args, opts) 返回 Promise
```

## 安装

1. 从 [Releases](../../releases) 下载 `keybox_auto-v2.0.0.zip`
2. Root 管理器 → 模块 → 从本地安装
3. 重启
4. 从模块页打开 WebUI

首次安装**不会自动替换**现有证书，需手动点「立即更新」或等待自动更新触发。

## 证书来源

索引：`https://evoker.qzz.io/keys.json`（[Evokerr](https://github.com/evoker) 维护）

下载条件（五条全满足）：

```
green == 3          三绿评级
red == 0            无红项
chain_ok == true    证书链完整可验证
key_match == true   私钥与叶证书配对
expires_at > now    未过期
```

下载后本地再验两道：SHA256 一致、结构合法。任一失败则中止，不动现有证书。

> 模块只信任「索引元数据 + 本地文件校验」，不执行下载内容中的任何脚本。

## WebUI

| 区域 | 内容 |
|---|---|
| 当前证书 | 来源 DeviceID、到期倒计时、证书张数、SHA256 前 16 位、上次更新 |
| 操作 | 查吊销 / 查更新 / 立即更新 |
| 可用来源 | 索引中前 20 条合格证书，可单独选用 |
| 备份 | 历次替换前的旧证书，可回滚 |
| 设置 | 自动更新、间隔、轻量模式、重启 keystore、下载代理、索引地址 |
| 日志 | 最近 60 行，含「环境诊断」导出 |

## 命令行

```sh
CTL=/data/adb/modules/keybox_auto/core/kbctl.sh

sh $CTL status          # 当前证书状态（JSON）
sh $CTL list 20         # 可用来源（JSON）
sh $CTL check           # 检查更新
sh $CTL update          # 更新到最新合格条目
sh $CTL use <sha256>    # 使用指定条目
sh $CTL crl             # 吊销检测（force 强制刷新）
sh $CTL backups         # 备份列表
sh $CTL restore <文件>   # 恢复备份
sh $CTL log 40          # 日志
sh $CTL set interval_h 12
sh $CTL set proxy http://127.0.0.1:7890
sh $CTL set auto 0
```

## 目录

```
/data/adb/modules/keybox_auto/     模块本体（升级会覆盖）
├── module.prop
├── customize.sh
├── service.sh
├── action.sh
├── core/kbctl.sh                  核心逻辑
└── webroot/                       WebUI
    ├── bridge.js                  通用桥接层
    ├── index.html
    ├── style.css
    └── app.js

/data/adb/keybox_auto/             数据（升级保留）
├── config.conf                    配置
├── keybox_auto.log                日志
├── keys.json                      索引缓存
├── backup/                        证书备份
└── tmp/

/data/adb/tricky_store/keybox.xml  实际生效的证书
```

## 注意事项

1. **有效期很短**：RKP 类证书通常只有 1～2 周，自动更新不是可选项。
2. **可能被吊销**：公开 keybox 会进 Google 的 CRL。被吊销 ≠ 过期，模块内置检测就是为了区分这两种情况。
3. **不保证三绿**：索引的 green=3 是它自己算的，能否通过还取决于 ROM、内核与其他模块。
4. **网络**：索引在 Cloudflare 上，部分网络环境会连不上。可在设置里填代理（如 `http://127.0.0.1:7890`）或更换索引地址；断网时自动回退本地缓存。
5. **检测风险**：模块不挂载任何文件、不改系统属性，无挂载与属性痕迹；轻量模式无常驻进程。常驻模式会有一个 `sh /data/adb/modules/keybox_auto/service.sh` 进程。
6. **功耗**：轻量模式开机一次（约 2 秒 CPU + 250 KB 网络），之后零占用；常驻模式内存 1～2 MB，sleep 期间 CPU 为 0。
7. **改动范围**：只改 `/data/adb/tricky_store/keybox.xml` 一个文件，不动 `target.txt`、不动安全补丁、不改属性。
8. **卸载**：不会删除 `/data/adb/keybox_auto/`，日志与备份保留。

## 排障

| 现象 | 处理 |
|---|---|
| WebUI 打不开 | 确认从管理器模块页打开；Magisk 需配 KsuWebUI |
| 一直「正在连接…」 | 点右上刷新；点「环境诊断」导出信息反馈 |
| 「执行接口不可用」 | 诊断里会列出实际可用的桥对象与探测记录 |
| 下载失败 | 网络问题，配代理或换索引地址；无网时走本地缓存 |
| 吊销检测「不可达」 | Google 域名在部分网络不可直连，需代理 |
| 更新后没生效 | 确认「更新后重启 keystore2」开启，或手动重启 |

## 交流群

QQ 群：**1139481814**

用遇到的问题、更新通知、使用讨论都在群里。反馈时请附上 WebUI「环境诊断」导出的内容，能省掉来回问的步骤。

## 许可

MIT。证书来源于第三方公开索引，其可用性与合法性由使用者自行判断承担。
