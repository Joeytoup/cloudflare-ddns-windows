<#
    Cloudflare DDNS for Windows  (v2.0)
    https://github.com/Joeytoup/cloudflare-ddns-windows

    Detects the real public IPv4 of this network and keeps one or more
    Cloudflare A records pointing at it. Meant to run as SYSTEM from a
    scheduled task (see install.ps1). Works on Windows PowerShell 5.1.

    Usage:
      cloudflare-ddns.ps1            normal run (quiet when nothing changed)
      cloudflare-ddns.ps1 -Force     ignore the local cache, compare with Cloudflare now
      cloudflare-ddns.ps1 -Test      show every step on screen, change nothing

    Exit codes: 0 = ok / nothing to do, 1 = error, 2 = public IP not confirmed

    NOTE: this file is plain ASCII on purpose, so it runs the same on any
    Windows language / code page.
#>
[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$Test,
    # for testing only
    [string]$ApiBase = 'https://api.cloudflare.com/client/v4'
)

$ErrorActionPreference = 'Stop'
$ScriptVersion = '2.0'

$BaseDir    = $PSScriptRoot
$ConfigFile = Join-Path $BaseDir 'config.json'
$LogFile    = Join-Path $BaseDir 'ddns.log'
$CacheFile  = Join-Path $BaseDir 'last_ip.txt'

# IP echo services. Defaults are services hosted in mainland China, so that a
# rule-based proxy (Clash / sing-box TUN) sends them DIRECT and they see the
# real line IP. Override with "IpSources" in config.json if needed.
$DefaultIpSources = @(
    'https://ddns.oray.com/checkip',
    'https://ipv4.ddnspod.com',
    'http://ip.3322.net',
    'https://myip.ipip.net',
    'https://4.ipw.cn'
)

Add-Type -AssemblyName System.Net.Http

# .NET Framework may default to old TLS versions; force TLS 1.2 (and 1.3 when available)
try {
    $proto = [System.Net.SecurityProtocolType]::Tls12
    try { $proto = $proto -bor [System.Net.SecurityProtocolType]'Tls13' } catch { }
    [System.Net.ServicePointManager]::SecurityProtocol = $proto
} catch { }

# Never use a system / environment proxy
try { [System.Net.WebRequest]::DefaultWebProxy = New-Object System.Net.WebProxy } catch { }

function Write-Log {
    param([string]$Message)
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Write-Host $line
    if ($Test) { return }
    try {
        # keep one previous log instead of deleting history
        if ((Test-Path -LiteralPath $LogFile) -and ((Get-Item -LiteralPath $LogFile).Length -gt 1MB)) {
            Move-Item -LiteralPath $LogFile -Destination ($LogFile + '.1') -Force
        }
        Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
    } catch { }
}

function Write-Detail {
    # only shown in -Test mode
    param([string]$Message)
    if ($Test) { Write-Host ('    ' + $Message) }
}

function Get-InnerMessage {
    param($ErrorRecord)
    $e = $ErrorRecord.Exception
    while ($e.InnerException) { $e = $e.InnerException }
    return $e.Message
}

function Invoke-DirectRequest {
    param(
        [string]$Uri,
        [string]$Method = 'GET',
        [hashtable]$Headers = @{},
        [string]$Body = $null,
        [int]$TimeoutSec = 10
    )

    $handler = New-Object System.Net.Http.HttpClientHandler
    $handler.UseProxy = $false
    $client = New-Object System.Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSec)
    $request = $null
    try {
        $request = New-Object System.Net.Http.HttpRequestMessage((New-Object System.Net.Http.HttpMethod($Method)), $Uri)
        $null = $request.Headers.TryAddWithoutValidation('User-Agent', ('cloudflare-ddns-windows/{0}' -f $ScriptVersion))
        foreach ($key in $Headers.Keys) {
            $null = $request.Headers.TryAddWithoutValidation($key, [string]$Headers[$key])
        }
        if ($Body) {
            $request.Content = New-Object System.Net.Http.StringContent($Body, [System.Text.Encoding]::UTF8, 'application/json')
        }

        $response = $client.SendAsync($request).GetAwaiter().GetResult()
        $text = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        if (-not $response.IsSuccessStatusCode) {
            if ($text.Length -gt 300) { $text = $text.Substring(0, 300) }
            throw ('HTTP {0}: {1}' -f [int]$response.StatusCode, $text)
        }
        return $text
    }
    finally {
        if ($request) { $request.Dispose() }
        $client.Dispose()
    }
}

function Test-PublicIPv4 {
    param([string]$Ip)
    $addr = $null
    if (-not [System.Net.IPAddress]::TryParse($Ip, [ref]$addr)) { return $false }
    if ($addr.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $false }
    $b = $addr.GetAddressBytes()
    if ($b[0] -eq 0 -or $b[0] -eq 10 -or $b[0] -eq 127 -or $b[0] -ge 224) { return $false }
    if ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127) { return $false }   # CGNAT
    if ($b[0] -eq 169 -and $b[1] -eq 254) { return $false }
    if ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) { return $false }
    if ($b[0] -eq 192 -and $b[1] -eq 168) { return $false }
    if ($b[0] -eq 198 -and ($b[1] -eq 18 -or $b[1] -eq 19)) { return $false }   # fake-ip range
    return $true
}

function Get-PublicIPv4 {
    # Returns the IP only when at least $MinAgree different services report the same one.
    param([string[]]$Sources, [int]$MinAgree, [string[]]$RejectIPs)

    $votes = @{}
    $notes = @()
    foreach ($url in $Sources) {
        try {
            $text = Invoke-DirectRequest -Uri $url -TimeoutSec 6
            $m = [regex]::Match($text, '(?<![\d.])(\d{1,3}\.){3}\d{1,3}(?![\d.])')
            if (-not $m.Success -or -not (Test-PublicIPv4 $m.Value)) {
                $notes += ('{0} -> no usable IPv4' -f $url)
                Write-Detail $notes[-1]
                continue
            }
            $ip = $m.Value
            $notes += ('{0} -> {1}' -f $url, $ip)
            Write-Detail $notes[-1]
            if ($votes.ContainsKey($ip)) { $votes[$ip]++ } else { $votes[$ip] = 1 }
            if ($votes[$ip] -ge $MinAgree) {
                if ($RejectIPs -contains $ip) {
                    Write-Log ('Detected IP {0} is on the RejectIPs list (proxy exit?). Skip.' -f $ip)
                    return $null
                }
                return $ip
            }
        }
        catch {
            $notes += ('{0} -> failed: {1}' -f $url, (Get-InnerMessage $_))
            Write-Detail $notes[-1]
        }
    }

    Write-Log ('Public IP NOT confirmed (need {0} services to agree). Nothing changed.' -f $MinAgree)
    if (-not $Test) { foreach ($n in $notes) { Write-Log ('  ' + $n) } }
    return $null
}

function Invoke-Main {
    if (-not (Test-Path -LiteralPath $ConfigFile)) {
        throw ('Config file not found: {0}' -f $ConfigFile)
    }
    $config = Get-Content -LiteralPath $ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json

    $apiToken = ([string]$config.ApiToken).Trim()
    $zoneId   = ([string]$config.ZoneId).Trim()
    $records  = @($config.RecordName | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() })
    if (-not $apiToken -or -not $zoneId -or $records.Count -eq 0) {
        throw 'config.json: ApiToken, ZoneId and RecordName are required.'
    }
    if ($apiToken -like 'YOUR_*' -or $zoneId -like 'YOUR_*') {
        throw 'config.json still contains the example placeholders. Fill it in first.'
    }

    $sources = @($config.IpSources | Where-Object { $_ })
    if ($sources.Count -eq 0) { $sources = $DefaultIpSources }
    $minAgree = 2
    if ($config.MinAgree) { $minAgree = [int]$config.MinAgree }
    if ($minAgree -lt 1) { $minAgree = 1 }
    $rejectIPs = @($config.RejectIPs | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() })
    $recheckHours = 6
    if ($null -ne $config.RecheckHours) { $recheckHours = [double]$config.RecheckHours }

    # 1. real public IP
    $publicIp = Get-PublicIPv4 -Sources $sources -MinAgree $minAgree -RejectIPs $rejectIPs
    if (-not $publicIp) { return 2 }
    Write-Detail ('Public IPv4 confirmed: {0}' -f $publicIp)

    # 2. local cache: skip Cloudflare when the IP is unchanged, but still do a
    #    full comparison every $recheckHours so a record changed elsewhere gets fixed
    if (-not $Force -and -not $Test -and (Test-Path -LiteralPath $CacheFile)) {
        $cacheItem = Get-Item -LiteralPath $CacheFile
        $cachedIp  = ([string](Get-Content -LiteralPath $CacheFile -Raw)).Trim()
        $ageHours  = ((Get-Date) - $cacheItem.LastWriteTime).TotalHours
        if ($cachedIp -eq $publicIp -and $ageHours -ge 0 -and $ageHours -lt $recheckHours) {
            return 0
        }
    }

    # 3. Cloudflare
    $headers = @{ 'Authorization' = ('Bearer {0}' -f $apiToken); 'Accept' = 'application/json' }
    $allOk = $true
    foreach ($name in $records) {
        try {
            $getUri = '{0}/zones/{1}/dns_records?type=A&name={2}' -f $ApiBase, $zoneId, [Uri]::EscapeDataString($name)
            $resp = (Invoke-DirectRequest -Uri $getUri -Headers $headers -TimeoutSec 15) | ConvertFrom-Json
            if (-not $resp.success) { throw 'Cloudflare returned success=false on lookup.' }
            $found = @($resp.result)
            if ($found.Count -eq 0) {
                throw 'A record not found in this zone. Create it once in the Cloudflare dashboard.'
            }
            foreach ($rec in $found) {
                $current = [string]$rec.content
                if ($current -eq $publicIp) {
                    Write-Log ('OK   {0} already {1}' -f $name, $publicIp)
                    continue
                }
                if ($Test) {
                    Write-Log ('TEST {0}: would change {1} -> {2}' -f $name, $current, $publicIp)
                    continue
                }
                $patchUri = '{0}/zones/{1}/dns_records/{2}' -f $ApiBase, $zoneId, [string]$rec.id
                $body = @{ content = $publicIp } | ConvertTo-Json -Compress
                $patch = (Invoke-DirectRequest -Uri $patchUri -Method 'PATCH' -Headers $headers -Body $body -TimeoutSec 15) | ConvertFrom-Json
                if (-not $patch.success) { throw 'Cloudflare returned success=false on update.' }
                Write-Log ('UPDATED {0}: {1} -> {2}' -f $name, $current, $publicIp)
            }
        }
        catch {
            $allOk = $false
            Write-Log ('ERROR {0}: {1}' -f $name, (Get-InnerMessage $_))
        }
    }

    if (-not $allOk) { return 1 }
    if (-not $Test) {
        # only remember the IP when every record is confirmed, so failures retry next run
        Set-Content -LiteralPath $CacheFile -Value $publicIp -Encoding ASCII
    }
    return 0
}

$code = 1
try {
    $code = Invoke-Main
}
catch {
    Write-Log ('ERROR: {0}' -f (Get-InnerMessage $_))
    $code = 1
}
exit $code
