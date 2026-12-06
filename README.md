# Windows Cloudflare DDNS

Windows 上的无界面 DDNS：以 SYSTEM 身份在后台定时运行，取本机所在网络的真实公网 IPv4，变了就更新 Cloudflare 的 A 记录。只用系统自带的 PowerShell 5.1，不装任何第三方程序。

## 特性

- **系统级运行**：计划任务以 SYSTEM 身份运行，开机即生效，不需要登录，电池供电也照常跑。
- **不会把代理 IP 写进解析**：默认用国内的查 IP 服务（规则模式下走直连），至少两家结果一致才采信；只有一家有结果或互相不一致时，本轮什么都不改。
- **省请求**：IP 没变时不访问 Cloudflare；每 6 小时强制核对一次，防止解析在别处被改掉。
- **多条记录**：`RecordName` 可以写一个域名，也可以写一组。
- **令牌只有管理员能读**：安装时把目录权限收紧到 SYSTEM 和管理员。
- **日志安静**：没变化不写日志；超过 1MB 自动轮换，保留上一份。

## 安装

1. 在 Cloudflare 创建 API 令牌：模板选"编辑区域 DNS"，区域资源只选要用的那个域名。
2. 在 Cloudflare 里先手动建好那条 A 记录（内容随便填一个 IP，建议关闭代理小云朵）。
3. 下载本仓库（Code → Download ZIP）并解压。
4. 用**管理员** PowerShell 进入解压目录，运行：

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

5. 按提示填写配置：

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

6. 试跑（只显示、不修改）：

```powershell
powershell -ExecutionPolicy Bypass -File C:\ProgramData\CloudflareDDNS\cloudflare-ddns.ps1 -Test
```

看到 `Public IPv4 confirmed: x.x.x.x` 且这个 IP 是你的宽带公网 IP，就可以了。之后任务每 5 分钟自动运行。

从 v1 升级：直接重新运行第 4 步即可，原来的 `config.json` 会保留，旧任务会被替换。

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

```powershell
# 看日志
Get-Content C:\ProgramData\CloudflareDDNS\ddns.log -Tail 20
# 立即强制同步一次
powershell -ExecutionPolicy Bypass -File C:\ProgramData\CloudflareDDNS\cloudflare-ddns.ps1 -Force
# 看任务上次运行结果（0 正常，1 出错，2 公网 IP 未确认）
Get-ScheduledTaskInfo -TaskName CloudflareDDNS
# 卸载（保留目录和配置）
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall
# 彻底清除（连目录、配置、令牌、日志一起删）
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall -Purge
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
- 宽带没有公网 IP（运营商大内网）时，解析到的地址从外面连不进来，这不是脚本能解决的。
