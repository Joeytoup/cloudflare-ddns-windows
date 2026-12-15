# Windows Cloudflare DDNS

Windows 上的无界面 DDNS：以 SYSTEM 身份在后台定时运行，取本机所在网络的真实公网 IPv4，变了就更新 Cloudflare 的 A 记录。只用系统自带的 PowerShell 5.1，不装任何第三方程序。

## 特性

- **系统级运行**：计划任务以 SYSTEM 身份运行，开机即生效，不需要登录，电池供电也照常跑。
- **不会把代理 IP 写进解析**：默认用国内的查 IP 服务（规则模式下走直连），至少两家结果一致才采信；只有一家有结果或互相不一致时，本轮什么都不改。
- **省请求**：IP 没变时不访问 Cloudflare；每 6 小时强制核对一次，防止解析在别处被改掉。
- **多条记录**：`RecordName` 可以写一个域名，也可以写一组。
- **令牌只有管理员能读**：安装时把目录权限收紧到 SYSTEM 和管理员。
- **日志安静**：没变化不写日志；超过 1MB 自动轮换，保留上一份。

## 安装 / 升级

准备（只需一次）：

1. 在 Cloudflare 创建 API 令牌：模板选"编辑区域 DNS"，区域资源只选要用的那个域名。
2. 在 Cloudflare 里先手动建好那条 A 记录（内容随便填一个 IP，关闭代理小云朵）。脚本只更新、不创建记录。

### 方法一：安装包 exe（推荐）

到 [Releases](https://github.com/Joeytoup/cloudflare-ddns-windows/releases) 下载 `cloudflare-ddns-windows-setup.exe`，双击运行。向导会依次让你填：

1. **Cloudflare API token**（上面第 1 步创建的令牌，密码框显示）
2. **Zone ID**（Cloudflare 域名概述页右下角的区域 ID）
3. **Record name(s)**：要更新的记录名，如 `ddns.example.com`；多条用逗号分隔
4. **Check interval**：检查间隔分钟数，默认 5

填完点安装即可：配置写入 `C:\ProgramData\CloudflareDDNS\config.json`，目录权限收紧到只有 SYSTEM 和管理员，计划任务自动注册并试跑一次。升级时直接运行新版 exe，已有配置会自动预填，改不改都行；`MinAgree`、`RejectIPs` 等可选配置会原样保留。

> exe 没有代码签名，Windows SmartScreen 可能提示"未知发布者"：点「更多信息」→「仍要运行」。开启了 Smart App Control 的电脑可能直接拦截未签名程序，这种情况用下面的 zip 方法。

### 方法二：zip / 命令行（兜底）

下载 Release 里的 zip，解压后双击 `install.bat`（会自动申请管理员权限）；或手动 Code → Download ZIP，解压后运行 `powershell -ExecutionPolicy Bypass -File .\install.ps1`。也可以用管理员 PowerShell 整段粘贴：

```powershell
$t = Join-Path $env:TEMP 'cfddns'
Remove-Item $t -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory $t | Out-Null
curl.exe -L -s -o "$t\src.zip" https://github.com/Joeytoup/cloudflare-ddns-windows/archive/refs/heads/main.zip
Expand-Archive "$t\src.zip" $t
powershell -ExecutionPolicy Bypass -File (Get-ChildItem $t -Recurse -Filter install.ps1).FullName
Remove-Item $t -Recurse -Force
```


- **zip 方法首次安装**：安装后按提示填配置，再试跑（exe 方法已在向导里填好，跳过这步）：

```powershell
notepad C:\ProgramData\CloudflareDDNS\config.json
```

```json
{
  "ApiToken": "你的 Cloudflare API 令牌",
  "ZoneId": "域名概述页右下角的区域 ID",
  "RecordName": "ddns.example.com"
}
```

```powershell
powershell -ExecutionPolicy Bypass -File C:\ProgramData\CloudflareDDNS\cloudflare-ddns.ps1 -Test
```

看到 `Public IPv4 confirmed: x.x.x.x` 且这个 IP 是你的宽带公网 IP，就可以了。`-Test` 只显示、不修改。

- **升级 / 重装 / 从 v1 升级**：运行新版 exe，或还是上面那段命令。原来的 `config.json` 会保留，旧任务被替换，装完自动试跑一次。

安装位置是系统的 `%ProgramData%\CloudflareDDNS`（一般是 `C:\ProgramData\CloudflareDDNS`）：这是 Windows 给全机后台程序放数据的标准目录，安装时权限收紧到只有 SYSTEM 和管理员。不建议改到 `Program Files`（默认所有用户可读，令牌会暴露）。

## 可选配置

| 项 | 默认 | 说明 |
| --- | --- | --- |
| `RecordName` | 必填 | 字符串或数组，如 `["a.example.com", "b.example.com"]` |
| `MinAgree` | 2 | 至少几家查 IP 服务结果一致才采信 |
| `RejectIPs` | 空 | 永不写入的 IP 列表，建议填上自己代理节点的出口 IP 作为兜底 |
| `RecheckHours` | 6 | 每隔多少小时强制与 Cloudflare 核对一次 |
| `IpSources` | 4 个国内服务 | 自定义查 IP 的地址列表 |

## 同步间隔

默认 5 分钟，另外开机后 1 分钟会跑一次。换间隔：

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -IntervalMinutes 10
```

## 代理环境说明

- 以 SYSTEM 运行时，用户设置的"系统代理"本来就不生效；脚本内也显式禁用了代理。
- **TUN 模式**是在网卡层接管流量，脚本无法绕过。规则模式下默认的国内查 IP 服务会走直连，结果是对的；**全局模式**下查到的会是代理出口 IP。所以请把节点出口 IP 填进 `RejectIPs`，或者不要长期开全局模式。

## 日常

都在**管理员** PowerShell 里运行，不需要保留安装包。

```powershell
# 看日志（IP 变了有 UPDATED；每 6 小时一行 OK；其余时间不写是正常的）
Get-Content C:\ProgramData\CloudflareDDNS\ddns.log -Tail 20
# 看任务上次运行结果（0 正常，1 出错，2 公网 IP 未确认）
Get-ScheduledTaskInfo -TaskName CloudflareDDNS | Select-Object LastRunTime, LastTaskResult, NextRunTime
# 试跑：显示每一步，不修改任何东西
powershell -ExecutionPolicy Bypass -File C:\ProgramData\CloudflareDDNS\cloudflare-ddns.ps1 -Test
# 立即强制同步一次
powershell -ExecutionPolicy Bypass -File C:\ProgramData\CloudflareDDNS\cloudflare-ddns.ps1 -Force
# 换令牌 / 换域名：改配置后试跑一次
notepad C:\ProgramData\CloudflareDDNS\config.json
```

## 卸载

```powershell
# 只停用：删除计划任务，保留目录和配置
Stop-ScheduledTask -TaskName CloudflareDDNS -ErrorAction SilentlyContinue
Unregister-ScheduledTask -TaskName CloudflareDDNS -Confirm:$false
# 彻底清除：再删目录（配置、令牌、日志全部删除，不可恢复）
Remove-Item C:\ProgramData\CloudflareDDNS -Recurse -Force
```

用 exe 装的，也可以在 Windows「设置 → 应用」里卸载（删计划任务，保留配置和日志）。手里有安装包时，等价命令是 `install.ps1 -Uninstall` 和 `install.ps1 -Uninstall -Purge`。彻底不用了，记得到 Cloudflare 把那个 API 令牌也删掉。

## 排错

先跑一次 `-Test`，对照输出：

| 现象 | 原因和处理 |
| --- | --- |
| `Public IP NOT confirmed` | 查 IP 的服务不足两家一致。断网、服务暂时不通、或代理开了全局模式。恢复后下一轮自动正常，不会写错解析。 |
| `... is on the RejectIPs list` | 查到的是你列入黑名单的代理出口 IP，已拒绝。把代理切回规则模式。 |
| 查到的 IP 不是宽带 IP 而是节点 IP | 代理把国内查 IP 服务也代理了。改回规则模式，并把该 IP 填进 `RejectIPs`。 |
| `A record not found in this zone` | 记录不存在或 `ZoneId` 填错。到 Cloudflare 手动建好 A 记录。 |
| `ERROR ...` 带 401 / 403 / Authentication | 令牌失效或权限不够。重新建"编辑区域 DNS"令牌，填进 `config.json`。 |
| `config.json still contains the example placeholders` | 配置还没填。 |
| "对路径…的访问被拒绝" | 没用管理员 PowerShell；或目录权限坏了，用下面的命令修复。 |
| `LastTaskResult` 是 267009 | 任务正在运行，过一会儿再看。 |

修复目录权限（只有 SYSTEM 和管理员可读写）：

```powershell
takeown.exe /F C:\ProgramData\CloudflareDDNS /R /A /D Y | Out-Null
icacls.exe C:\ProgramData\CloudflareDDNS /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F'
icacls.exe 'C:\ProgramData\CloudflareDDNS\*' /reset /T /C
```

## 文件

```text
C:\ProgramData\CloudflareDDNS\
├── cloudflare-ddns.ps1   # 主脚本
├── config.json           # 配置（含令牌，仅 SYSTEM 和管理员可读）
├── last_ip.txt           # 上次确认的 IP（自动生成）
└── ddns.log              # 日志（自动生成，ddns.log.1 为上一份）
```

## 限制

- 只处理 IPv4（A 记录）。
- 没有失败提醒：连续失败只会记在 `ddns.log` 和任务的 `LastTaskResult` 里，不会主动通知。
- 电脑关机或睡眠期间不运行；开机 1 分钟后补跑。
- 宽带没有公网 IP（运营商大内网）时，解析到的地址从外面连不进来，这不是脚本能解决的。

## 版本

- **v2.1.0**（2026-12-15）：Inno Setup 安装包 exe，向导引导填令牌/区域 ID/记录名/间隔，升级自动预填；GitHub Actions 推标签自动打包 exe + zip 并发布 Release。Actions 编译验证通过；向导安装未在真实 Windows 上实测。
- **v2.0**（2026-12）：重写。SYSTEM 计划任务 + 安装脚本、国内查 IP 服务且两家一致才采信、定期与 Cloudflare 核对、多条记录、目录权限收紧、`-Test` 试跑、日志轮换。已在 Windows 10 专业版（PowerShell 5.1）实测：规则模式 TUN 开和关都取到真实 IP，SYSTEM 定时运行正常。
- **v1**（2026-09）：初版，单脚本 + 手动 `schtasks`。

维护和二次开发说明见 [AGENTS.md](AGENTS.md)。
