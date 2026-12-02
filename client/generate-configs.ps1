[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$RenderDomain,

    [Parameter(Mandatory = $false)]
    [string]$TargetCidr = "",

    [Parameter(Mandatory = $false)]
    [string]$WsPath = "/ws",

    [Parameter(Mandatory = $false)]
    [string]$ReverseDomain = "reverse.bridge.internal"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($RenderDomain)) {
    $RenderDomain = Read-Host "Render host (e.g. app.onrender.com)"
}

$RenderDomain = $RenderDomain.Trim()
$RenderDomain = $RenderDomain -replace '^https?://', ''
$RenderDomain = ($RenderDomain -split '/')[0].TrimEnd('/')

if ([string]::IsNullOrWhiteSpace($RenderDomain) -or $RenderDomain -notmatch '^[a-zA-Z0-9.-]+$') {
    throw "invalid RenderDomain: '$RenderDomain'"
}

$TargetCidr = $TargetCidr.Trim()
if (-not [string]::IsNullOrWhiteSpace($TargetCidr) -and $TargetCidr -notmatch '^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$') {
    throw "invalid TargetCidr: '$TargetCidr' (expected e.g. 10.0.0.0/24)"
}

$WsPath = $WsPath.Trim()
if ($WsPath -notmatch '^/[a-zA-Z0-9/_-]+$' -or $WsPath -eq "/health") {
    throw "invalid WsPath: '$WsPath'"
}

$ReverseDomain = $ReverseDomain.Trim()
if ($ReverseDomain -notmatch '^[a-zA-Z0-9.-]+$') {
    throw "invalid ReverseDomain: '$ReverseDomain'"
}

$BridgeUuid = [guid]::NewGuid().ToString()
$ClientUuid = [guid]::NewGuid().ToString()
while ($ClientUuid -eq $BridgeUuid) {
    $ClientUuid = [guid]::NewGuid().ToString()
}

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = Split-Path -Parent $ScriptDir
$EnvOutputPath = Join-Path $RepoRoot "host\.env"
$TemplatePath = Join-Path $ScriptDir "client-config.json"
$ClientOutputPath = Join-Path $ScriptDir "client-local.json"

if (-not (Test-Path $TemplatePath)) {
    throw "missing template: $TemplatePath"
}

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# UTF-8 no-BOM + LF for Linux bash/systemd
$EnvLines = @(
    "RENDER_DOMAIN=$RenderDomain"
    "BRIDGE_UUID=$BridgeUuid"
    "WS_PATH=$WsPath"
    "REVERSE_DOMAIN=$ReverseDomain"
    "HEARTBEAT_MIN_MIN=5"
    "HEARTBEAT_MAX_MIN=10"
    "RECONNECT_MIN_MIN=30"
    "RECONNECT_MAX_MIN=60"
    "LOG_LEVEL=warning"
)
$EnvContent = ($EnvLines -join "`n") + "`n"
[System.IO.File]::WriteAllText($EnvOutputPath, $EnvContent, $Utf8NoBom)

$ConfigObj = Get-Content -Path $TemplatePath -Raw -Encoding UTF8 | ConvertFrom-Json
$PortalOutbound = $ConfigObj.outbounds | Where-Object { $_.tag -eq "ub-portal" } | Select-Object -First 1
if ($null -eq $PortalOutbound) {
    throw "outbound 'ub-portal' not found in $TemplatePath"
}

$PortalOutbound.settings.vnext[0].address = $RenderDomain
$PortalOutbound.settings.vnext[0].users[0].id = $ClientUuid
$PortalOutbound.streamSettings.tlsSettings.serverName = $RenderDomain
$PortalOutbound.streamSettings.wsSettings.path = $WsPath
$PortalOutbound.streamSettings.wsSettings.host = $RenderDomain

if (-not [string]::IsNullOrWhiteSpace($TargetCidr)) {
    $IpRule = $ConfigObj.routing.rules | Where-Object { $_.PSObject.Properties['ip'] -and $_.outboundTag -eq "ub-portal" } | Select-Object -First 1
    if ($null -ne $IpRule -and ($IpRule.ip -notcontains $TargetCidr)) {
        $IpRule.ip += $TargetCidr
    }
}

$JsonContent = ($ConfigObj | ConvertTo-Json -Depth 16) -replace "`r`n", "`n"
if (-not $JsonContent.EndsWith("`n")) {
    $JsonContent += "`n"
}
[System.IO.File]::WriteAllText($ClientOutputPath, $JsonContent, $Utf8NoBom)

$EncodedPath = [System.Uri]::EscapeDataString($WsPath)
$VlessUri = "vless://${ClientUuid}@${RenderDomain}:443?encryption=none&security=tls&sni=${RenderDomain}&type=ws&host=${RenderDomain}&path=${EncodedPath}#UB-Portal"

Write-Host "wrote $EnvOutputPath"
Write-Host "wrote $ClientOutputPath"
Write-Host ""
Write-Host "render env:"
[PSCustomObject]@{
    BRIDGE_UUID    = $BridgeUuid
    CLIENT_UUID    = $ClientUuid
    WS_PATH        = $WsPath
    REVERSE_DOMAIN = $ReverseDomain
} | Format-List
Write-Host "vless uri:"
Write-Host $VlessUri
