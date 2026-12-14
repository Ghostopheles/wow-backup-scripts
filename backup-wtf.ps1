#Requires -Version 5.1
<#
.SYNOPSIS
    Backs up World of Warcraft WTF folders to timestamped zip archives.

.DESCRIPTION
    A script for backing up WoW data. Each selected flavor's WTF folder is zipped to the specified destination
    as <flavor>_WTF_<timestamp>.zip.

.PARAMETER InstallPath
    WoW root folder (the one containing _retail_, _classic_, ...). Auto-detected when omitted.

.PARAMETER Destination
    Folder to write backups to. Prompted for when omitted.

.PARAMETER Flavors
    Flavors to back up, e.g. retail, classic_era or _retail_. Prompted for when omitted.

.PARAMETER All
    Back up every flavor without prompting.

.EXAMPLE
    .\Backup-WTF.ps1

.EXAMPLE
    .\Backup-WTF.ps1 -Destination D:\Backups\WoW -Flavors retail,classic
#>
[CmdletBinding()]
param(
    [string]$InstallPath,
    [string]$Destination,
    [string[]]$Flavors,
    [switch]$All
)

$ErrorActionPreference = 'Stop'

function Write-Step([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
function Write-Info([string]$Message) { Write-Host "    $Message" }
function Write-Warn([string]$Message) { Write-Host "    ! $Message" -ForegroundColor Yellow }

function Get-WowFlavors([string]$Root) {
    @(Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^_.+_$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'WTF') -PathType Container) } |
        Sort-Object Name)
}

function Resolve-WowRoot([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $Path = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"'))
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return $null }

    $dir = Get-Item -LiteralPath $Path
    # Some sources point at a flavor folder (e.g. ...\_retail_\) rather than the root.
    if ($dir.Name -match '^_.+_$') { $dir = $dir.Parent }

    if ((Get-WowFlavors $dir.FullName).Count -gt 0) { return $dir.FullName }
    return $null
}

function Find-FromRegistry {
    $keys = @(
        @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\Blizzard Entertainment\World of Warcraft'; Value = 'InstallPath' },
        @{ Path = 'HKLM:\SOFTWARE\Blizzard Entertainment\World of Warcraft'; Value = 'InstallPath' },
        @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\World of Warcraft'; Value = 'InstallLocation' }
    )
    foreach ($key in $keys) {
        $props = Get-ItemProperty -LiteralPath $key.Path -ErrorAction SilentlyContinue
        if (-not $props) { continue }
        $root = Resolve-WowRoot $props.($key.Value)
        if ($root) { return $root }
    }
    return $null
}

function Get-AgentPorts {
    $procs = @(Get-Process -Name 'Agent' -ErrorAction SilentlyContinue |
        Where-Object { -not $_.Path -or $_.Path -like '*Battle.net*' })
    if ($procs.Count -eq 0) { return @() }
    $ids = @($procs.Id)

    $ports = @()
    if (Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue) {
        $ports = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
            Where-Object { $ids -contains $_.OwningProcess } |
            ForEach-Object { [int]$_.LocalPort })
    }
    if ($ports.Count -eq 0) {
        # A zero remote endpoint marks a listening socket without relying on the localized state column.
        foreach ($line in (netstat.exe -ano -p TCP)) {
            if ($line -match '^\s*TCP\s+\S+:(\d+)\s+(?:0\.0\.0\.0:0|\[::\]:0)\s+\S+\s+(\d+)\s*$' -and $ids -contains [int]$Matches[2]) {
                $ports += [int]$Matches[1]
            }
        }
    }
    return @($ports | Sort-Object -Unique)
}

function Invoke-Agent([int]$Port, [string]$Route, [hashtable]$Headers = @{}) {
    $response = Invoke-RestMethod -Uri "http://127.0.0.1:$Port/$Route" -UserAgent 'phoenix-agent/1.0' -Headers $Headers -TimeoutSec 5 -UseBasicParsing
    if ($response -is [string]) { $response = $response | ConvertFrom-Json }
    return $response
}

function Find-FromAgent {
    $ports = Get-AgentPorts
    if ($ports.Count -eq 0) {
        Write-Warn 'Battle.net Agent is not running or has no listening ports.'
        return $null
    }

    foreach ($port in $ports) {
        try { $agent = Invoke-Agent $port 'agent' } catch { continue }
        if (-not $agent.authorization) { continue }
        Write-Info "Connected to Battle.net Agent on port $port."
        $headers = @{ Authorization = [string]$agent.authorization }

        try { $games = Invoke-Agent $port 'game' $headers } catch {
            Write-Warn "Failed to list installed games: $($_.Exception.Message)"
            continue
        }

        # Retail's product id is wow_<locale> (e.g. wow_enus); scan the raw JSON so the response shape doesn't matter.
        $json = $games | ConvertTo-Json -Depth 10 -Compress
        $uids = @([regex]::Matches($json, '\bwow_(?!beta\b)[a-z]{4}\b') | ForEach-Object { $_.Value } | Sort-Object -Unique)
        if ($uids.Count -eq 0) {
            Write-Warn 'No retail WoW product found in Agent game list.'
            continue
        }

        foreach ($uid in $uids) {
            try { $game = Invoke-Agent $port "game/$uid" $headers } catch { continue }
            $root = Resolve-WowRoot $game.install_dir
            if ($root) {
                Write-Info "Product $uid installed at $($game.install_dir)"
                return $root
            }
        }
    }
    return $null
}

function Read-WowRoot {
    while ($true) {
        $answer = Read-Host 'Enter WoW install folder (contains _retail_ etc.), or blank to quit'
        if ([string]::IsNullOrWhiteSpace($answer)) { return $null }
        $root = Resolve-WowRoot $answer
        if ($root) { return $root }
        Write-Warn 'No flavor folders with a WTF folder found there.'
    }
}

function Resolve-FlavorToken([string]$Token, [object[]]$Available) {
    $Token = $Token.Trim()
    if ($Token -match '^\d+$') {
        $index = [int]$Token - 1
        if ($index -ge 0 -and $index -lt $Available.Count) { return $Available[$index] }
        return $null
    }
    $name = '_' + $Token.Trim('_') + '_'
    return $Available | Where-Object { $_.Name -eq $name } | Select-Object -First 1
}

function Select-Flavors([object[]]$Available) {
    for ($i = 0; $i -lt $Available.Count; $i++) {
        Write-Info "[$($i + 1)] $($Available[$i].Name)"
    }
    while ($true) {
        $answer = Read-Host 'Flavors to back up (blank = all, or e.g. 1,3 or retail,classic)'
        if ([string]::IsNullOrWhiteSpace($answer)) { return $Available }

        $selected = @()
        $bad = @()
        foreach ($token in ($answer -split '[,\s]+' | Where-Object { $_ })) {
            $match = Resolve-FlavorToken $token $Available
            if ($match) { $selected += $match } else { $bad += $token }
        }
        if ($bad.Count -eq 0) { return @($selected | Sort-Object Name -Unique) }
        Write-Warn "Unknown flavor(s): $($bad -join ', ')"
    }
}

function Read-Destination {
    $default = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'WoW WTF Backups'
    $answer = Read-Host "Backup destination folder (blank = $default)"
    if ([string]::IsNullOrWhiteSpace($answer)) { return $default }
    return $answer
}

function Format-Size([long]$Bytes) {
    if ($Bytes -ge 1GB) { return '{0:N2} GB' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N1} MB' -f ($Bytes / 1MB) }
    return '{0:N0} KB' -f ($Bytes / 1KB)
}

Write-Step 'Locating World of Warcraft'
$root = $null
if ($InstallPath) {
    $root = Resolve-WowRoot $InstallPath
    if (-not $root) { throw "'$InstallPath' is not a WoW install folder." }
}
if (-not $root) {
    Write-Info 'Checking registry...'
    $root = Find-FromRegistry
}
if (-not $root) {
    Write-Info 'Registry lookup failed, asking Battle.net Agent...'
    $root = Find-FromAgent
}
if (-not $root) {
    Write-Warn 'Could not detect the install automatically.'
    $root = Read-WowRoot
}
if (-not $root) {
    Write-Warn 'No install folder given. Nothing backed up.'
    # When run from a downloaded scriptblock, exit would close the user's PowerShell window.
    if ($PSCommandPath) { exit 1 }
    return
}
Write-Info "Install: $root"

$available = Get-WowFlavors $root
Write-Step "Found $($available.Count) flavor(s) with a WTF folder"
if ($All) {
    $selected = $available
}
elseif ($Flavors) {
    $selected = @()
    foreach ($token in ($Flavors -split ',' | Where-Object { $_.Trim() })) {
        $match = Resolve-FlavorToken $token $available
        if (-not $match) { throw "Flavor '$token' not found. Available: $(($available.Name) -join ', ')" }
        $selected += $match
    }
    $selected = @($selected | Sort-Object Name -Unique)
}
else {
    $selected = Select-Flavors $available
}
Write-Info "Selected: $(($selected.Name) -join ', ')"

if (-not $Destination) { $Destination = Read-Destination }
$Destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath([Environment]::ExpandEnvironmentVariables($Destination.Trim().Trim('"')))
if (-not (Test-Path -LiteralPath $Destination -PathType Container)) {
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
}

if (Get-Process | Where-Object { $_.Name -match '^Wow(Classic)?[TB]?$' }) {
    Write-Warn 'WoW is running. SavedVariables are only written on logout or /reload, so recent changes may be missing.'
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
$stamp = Get-Date -Format 'yyyy-MM-dd_HHmmss'
$failed = 0

Write-Step "Backing up to $Destination"
foreach ($flavor in $selected) {
    $source = Join-Path $flavor.FullName 'WTF'
    $zipPath = Join-Path $Destination ("{0}_WTF_{1}.zip" -f $flavor.Name.Trim('_'), $stamp)
    $files = @(Get-ChildItem -LiteralPath $source -Recurse -File -Force -ErrorAction SilentlyContinue)
    $rawSize = ($files | Measure-Object Length -Sum).Sum

    Write-Info ("{0}: {1} files, {2}..." -f $flavor.Name, $files.Count, (Format-Size $rawSize))
    $timer = [Diagnostics.Stopwatch]::StartNew()
    try {
        [IO.Compression.ZipFile]::CreateFromDirectory($source, $zipPath, [IO.Compression.CompressionLevel]::Optimal, $true)
        $zipSize = (Get-Item -LiteralPath $zipPath).Length
        Write-Info ("  -> {0} ({1}, {2:N1}s)" -f (Split-Path $zipPath -Leaf), (Format-Size $zipSize), $timer.Elapsed.TotalSeconds)
    }
    catch {
        $failed++
        Write-Warn "Failed: $($_.Exception.Message)"
        if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    }
}

if ($failed -gt 0) {
    Write-Step "Done with $failed failure(s)."
    if ($PSCommandPath) { exit 1 }
    return
}
Write-Step "Done. $($selected.Count) backup(s) written."
