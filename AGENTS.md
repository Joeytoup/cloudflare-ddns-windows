# AGENTS.md — 给接手维护的人或 AI 助手

读完本文件和 README 就能独立维护这个项目，不需要任何对话历史。

## 这是什么

两个 PowerShell 脚本是核心，外加一层 Inno Setup 安装包壳：

- `cloudflare-ddns.ps1`：主脚本。查公网 IPv4 → 与本地缓存比 → 必要时查询并更新 Cloudflare A 记录。
- `install.bat`：双击一键安装，自动提权后调用 install.ps1。
- `install.ps1`：安装、升级、卸载。复制主脚本到 `%ProgramData%\CloudflareDDNS`，保留已有 `config.json`，收紧目录权限，注册计划任务 `CloudflareDDNS`（SYSTEM，开机后 1 分钟 + 每 N 分钟，默认 5）。
- `installer/cloudflare-ddns.iss`：Inno Setup 6 安装包。向导收集令牌（密码框）/区域 ID/记录名/间隔，升级时从已有 `config.json` 预填（可选键 MinAgree/RejectIPs/RecheckHours/IpSources 原样保留），写好 `config.json` 后调用同目录 `install.ps1 -IntervalMinutes N` 完成权限与计划任务——不要在 .iss 里复制任务注册逻辑。卸载调用 `install.ps1 -Uninstall`（保留配置）。界面英文（简体中文语言文件非 Inno 自带，避免编译依赖），版本号 `#define MyAppVersion` 默认 2.1.0，ISCC `/DMyAppVersion=` 可覆盖。
- `.github/workflows/release.yml`：windows-latest + choco 装 Inno Setup 自动打包。推 `v*` 标签 → 编译 exe + 打 zip 并挂到 Release；手动 workflow_dispatch → 只出 artifact。

运行时的全部状态都在安装目录里：`config.json`（含令牌）、`last_ip.txt`（缓存）、`ddns.log` / `ddns.log.1`。除此之外只有一个计划任务。没有服务、注册表项或开机启动项。

## 设计决定（改之前先理解原因）

1. **计划任务而不是 Windows 服务**：真正的服务需要第三方包装程序（NSSM / WinSW），多一个未签名组件。SYSTEM 计划任务效果相同。
2. **默认用国内查 IP 服务，且至少两家一致才采信**（`MinAgree`）：TUN 模式的代理在网卡层接管流量，脚本禁用代理也绕不过。国内服务在规则模式下走直连，能看到真实线路 IP。没有"只有一家就用它"的兜底，宁可本轮不改，也不把代理出口 IP 写进解析。
3. **IP 合法性检查**：私网、CGNAT（100.64/10）、fake-ip（198.18/15）等一律拒绝；`RejectIPs` 是用户自定义黑名单。
4. **缓存只在全部记录确认后才写**；缓存超过 `RecheckHours`（默认 6）就强制与 Cloudflare 核对一次，防止解析在别处被改。
5. **只更新、不创建记录**；更新时只改 `content`，不动 TTL 和代理开关。
6. **退出码**：0 正常 / 无事可做，1 出错，2 公网 IP 未确认。计划任务的 `LastTaskResult` 就是它。
7. **日志安静**：无变化不写；1MB 轮换为 `ddns.log.1`。

## 硬性约束

- **兼容 Windows PowerShell 5.1**（Windows 10 自带）。不要用 PowerShell 7 才有的语法（`??`、`?.`、三元运算符、`-AsHashtable` 等）。HTTP 用 `System.Net.Http.HttpClient`，`UseProxy = $false`。
- **所有 `.ps1` 保持纯 ASCII**。5.1 按系统代码页读无 BOM 文件，中文注释在别的语言系统上会变乱码甚至解析失败。中文说明只写在 Markdown 里。
- **令牌只存在于用户电脑的 `config.json`**。不要写进仓库、日志、屏幕输出或聊天记录。排查时读配置要打码。
- **不要把 `icacls /inheritance:r` 和 `/T` 一起用**。这样会把目录里每个文件自己的权限清空，连管理员都读不了（v2 开发时踩过）。正确做法见 `install.ps1` 第 3 步：只在目录上设规则，再对子项 `icacls <dir>\* /reset /T`。
- 这是公开仓库：不要提交任何人的真实域名、IP、区域 ID。

## 怎么改、怎么验证

1. 改完先做静态检查：语法能解析、文件纯 ASCII。

```powershell
$e = $null; [void][System.Management.Automation.Language.Parser]::ParseFile("$PWD\cloudflare-ddns.ps1", [ref]$null, [ref]$e); $e
Select-String -Path .\*.ps1 -Pattern '[^\x00-\x7F]'
```

2. 在真实 Windows 上验证（PowerShell 7 或 Linux 上通过不算数）：
   - `cloudflare-ddns.ps1 -Test`：只显示不修改，应看到两家服务的 IP 和 `OK <域名> already <IP>`。
   - 用户开着代理 TUN 时再跑一次 `-Test`，IP 应不变。
   - 等一次计划任务自己运行，`Get-ScheduledTaskInfo -TaskName CloudflareDDNS` 的 `LastTaskResult` 应为 0。这一步验证的是 SYSTEM 身份能否读脚本和配置，手动试跑替代不了。
3. 主脚本有 `-ApiBase` 参数，可指向自建的模拟接口做离线测试。
4. 给用户的命令一次给一段，写完整参数名，等对方贴回输出再走下一步。

## 已验证与未验证

- 已在 Windows 10 专业版、PowerShell 5.1 上实测：安装、`-Test`（代理关闭、规则模式 TUN 开启两种情况）、SYSTEM 定时运行、与 Cloudflare 核对。
- **未实测**：Inno Setup 安装包的编译与向导安装/升级预填/卸载（无 Windows 环境，仅静态自查）；修正权限步骤之后的 `install.ps1` 完整重跑（修正用的三条命令本身已在该机手动执行成功）；真实 IP 变化时的更新（PATCH）路径；Windows 11；Smart App Control 开启的机器；全局模式代理。

## 可以考虑的改进（都没做）

- 连续失败时主动通知（例如写 Windows 事件日志或调用 webhook）。
- IPv6（AAAA 记录）。
- 发布带版本号的 Release（v2.0 zip 已备；v2.1 起推标签由 Actions 自动打包 exe + zip）。
