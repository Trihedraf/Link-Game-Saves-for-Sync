param(
    [switch]$All,
    [string]$GameName,
    [switch]$Check,
    [switch]$Help,
    [string]$DatabasePath = ".\db.json"
)

if ($Help) {
    Write-Host "Usage: sgl.ps1 [-All] [-Check] [-GameName <name>] [-Help] [-DatabasePath <path>]"
    Write-Host ""
    Write-Host "  (no args)         List all games"
    Write-Host "  -All              Process all games"
    Write-Host "  -GameName <name>  Process a specific game"
    Write-Host "  -Check            Check all (or specific game with -GameName) links without making changes"
    Write-Host "  -Help             Show help"
    Write-Host "  -DatabasePath     Path to database file (default: .\db.json)"
    exit 0
}

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not [System.IO.Path]::IsPathRooted($DatabasePath)) {
    $DatabasePath = Join-Path $ScriptDir $DatabasePath
}
$DatabasePath = [System.IO.Path]::GetFullPath($DatabasePath)

$EnvFile = Join-Path $ScriptDir ".env"
if (Test-Path $EnvFile) {
    foreach ($line in Get-Content $EnvFile) {
        $line = $line.Trim()
        if ($line -eq "" -or $line.StartsWith("#")) { continue }
        $idx = $line.IndexOf("=")
        if ($idx -le 0) { continue }
        $key = $line.Substring(0, $idx).Trim()
        $val = $line.Substring($idx + 1).Trim()
        if ($val.Length -ge 2 -and $val.StartsWith('"') -and $val.EndsWith('"')) {
            $val = $val.Substring(1, $val.Length - 2)
        }
        if ($val -ne "") { Set-Item -Path "env:$key" -Value $val }
    }
}

if (-not (Test-Path $DatabasePath)) {
    Write-Error "Database not found at $DatabasePath"
    exit 1
}

$db = Get-Content $DatabasePath -Raw | ConvertFrom-Json

function Resolve-AbsolutePath {
    param([string]$Path)
    $expanded = [System.Environment]::ExpandEnvironmentVariables($Path)
    $expanded = [regex]::Replace($expanded, '\$env:(\w+)', { param($m) [Environment]::GetEnvironmentVariable($m.Groups[1].Value) })
    $expanded = $expanded.Replace('/', '\')
    if (-not [System.IO.Path]::IsPathRooted($expanded)) {
        $expanded = Join-Path $ScriptDir $expanded
    }
    return [System.IO.Path]::GetFullPath($expanded)
}

function New-Symlink {
    param(
        [string]$LinkPath,
        [string]$TargetPath,
        [string]$Label,
        [string]$Type = "dir"
    )

    $target = Resolve-AbsolutePath $TargetPath
    $link = Resolve-AbsolutePath $LinkPath
    $isFile = $Type -eq "file"

    if (Test-Path $link) {
        $item = Get-Item $link -Force
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            $actualTarget = [System.IO.Path]::GetFullPath($item.Target)
            if ($actualTarget -eq $target) {
                Write-Host " - $Label = OK" -ForegroundColor Green
                return
            }
            Write-Host " - $Label = WRONG TARGET" -ForegroundColor Red
            if ($Check) { return }
            Remove-Item $link -Force
        } else {
            Write-Host " - $Label = NOT A LINK" -ForegroundColor Yellow
            if ($Check) { return }
            $backup = "$link.bak"
            Move-Item $link $backup -Force
        }
    } else {
        Write-Host " - $Label = MISSING" -ForegroundColor Red
        if ($Check) { return }
    }

    if (-not $isFile -and -not (Test-Path $target)) {
        try {
            New-Item -ItemType Directory -Path $target -Force -ErrorAction Stop | Out-Null
        } catch {
            Write-Host " - $Label = FAILED(create origin)" -ForegroundColor Red
            return
        }
    }

    try {
        $type = if ($isFile) { 'SymbolicLink' } else { 'Junction' }
        New-Item -ItemType $type -Path $link -Target $target -ErrorAction Stop | Out-Null
        Write-Host " - $Label = CREATED" -ForegroundColor Green
    } catch {
        Write-Host " - $Label = FAILED(create link)" -ForegroundColor Red
    }
}

if (-not $All -and -not $Check -and -not $GameName) {
    foreach ($g in $db.games) { Write-Host "$($g.name)" }
    exit 0
}

if ($GameName) {
    $games = $db.games | Where-Object { $_.name -eq $GameName }
    if (-not $games) { Write-Error "Game '$GameName' not found"; exit 1 }
} else {
    $games = $db.games
}

foreach ($game in $games) {
    Write-Host "$($game.name)" -ForegroundColor Magenta

    if ($game.paths) {
        foreach ($entry in $game.paths.PSObject.Properties) {
            if ($entry.Value.linkWindows) {
                New-Symlink -LinkPath $entry.Value.linkWindows -TargetPath $entry.Value.origin -Label $entry.Name -Type $entry.Value.type
            } else {
                Write-Host " - $($entry.Name) = NO WINDOWS LINK" -ForegroundColor Yellow
            }
        }
    }
}
