# run.ps1 (vanilla, any version) - launches Minecraft offline from the folder this script lives in (portable).
# Everything must already be downloaded by download.ps1.
# Java: uses .\java\bin\java.exe if it exists, otherwise java from PATH (or pass -Java).
# Usage: .\run.ps1 -Version 1.19.2   (or)  .\run.ps1 -Version 1.21.11 -Ram 4G -User Dummy
# -Login signs in with a Microsoft account (needs a Mojang-approved client ID in .\auth\client_id.txt) to join online servers.
# -jw starts the game with javaw (no console window left open); logs go to .\logs. runw.bat uses it.
# If Fabric was installed by download.ps1 (-Fabric), it is used automatically; add -Vanilla to start without it.
param(
    [string]$User = "Random_User001",
    [string]$Ram = "3G",
    [string]$Version = "1.21.11",
    [string]$Forge = "",
    [switch]$Vanilla,
    [switch]$Login,
    [switch]$jw,
    [string]$ClientId = "",
    [string]$Java = "",
    [switch]$NoLaunch
)

$ErrorActionPreference = "Stop"

$root      = $PSScriptRoot
Set-Location $root
$verDir    = Join-Path $root "versions\$Version"
$jsonPath  = Join-Path $verDir "$Version.json"
$jarPath   = Join-Path $verDir "$Version.jar"
$nativeDir = Join-Path $verDir "natives"
$libDir    = Join-Path $root "libraries"
$assetsDir = Join-Path $root "assets"

if (-not $Java) {
    $localJava = Join-Path $root "java\bin\java.exe"
    if (Test-Path $localJava) { $Java = $localJava } else { $Java = "java" }
}

$JavaCli = $Java    # java.exe is used for version checks; javaw has no console output
if ($jw) {
    if ($Java -match '(?i)java\.exe$') { $Java = $Java -replace '(?i)java\.exe$', 'javaw.exe' }
    elseif ($Java -eq "java") { $Java = "javaw" }
}

function Stop-Missing($what) {
    Write-Host "[ERROR] Missing $what. Run .\download.ps1 first (same -Version / -Forge / -Fabric options)." -ForegroundColor Red
    exit 1
}

if (-not (Test-Path $jsonPath)) { Stop-Missing "versions\$Version\$Version.json" }
if (-not (Test-Path $jarPath))  { Stop-Missing "versions\$Version\$Version.jar" }
if (-not (Get-Command $Java -ErrorAction SilentlyContinue)) {
    Write-Host "[ERROR] Java not found ('$Java'). Run .\setup.ps1 -GetJava, or pass -Java <path to java.exe>." -ForegroundColor Red
    exit 1
}

$meta = Get-Content -Raw -Path $jsonPath | ConvertFrom-Json

# Java version check
function Get-JavaMajor($exe) {
    $old = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $line = "$(& $exe -version 2>&1 | Select-Object -First 1)"
    } catch { $line = "" }
    $ErrorActionPreference = $old
    if ($line -match '"1\.(\d+)') { return [int]$Matches[1] }
    if ($line -match '"(\d+)') { return [int]$Matches[1] }
    return 0
}
$needJava = 8
if ($meta.javaVersion -and $meta.javaVersion.majorVersion) { $needJava = [int]$meta.javaVersion.majorVersion }
$haveJava = Get-JavaMajor $JavaCli
if ($haveJava -gt 0 -and $haveJava -lt $needJava) {
    Write-Host "[ERROR] Minecraft $Version needs Java $needJava but '$Java' is Java $haveJava. Run .\download.ps1 -Version $Version to fetch the right Java into .\java." -ForegroundColor Red
    exit 1
}

function Test-Rules($rules) {
    if (-not $rules) { return $true }
    $allowed = $false
    foreach ($r in $rules) {
        $match = $true
        if ($r.features) { $match = $false }
        if ($r.os) {
            if ($r.os.name -and $r.os.name -ne "windows") { $match = $false }
            if ($r.os.arch) { $match = $false }
        }
        if ($match) { $allowed = ($r.action -eq "allow") }
    }
    return $allowed
}

function Get-MavenPath($name) {
    $p = $name.Split(":")
    $g = $p[0].Replace(".", "/")
    $cls = ""
    if ($p.Count -gt 3) { $cls = "-" + $p[3] }
    return "$g/$($p[1])/$($p[2])/$($p[1])-$($p[2])$cls.jar"
}

# Classpath (Forge libraries first, duplicates of the same artifact are skipped)
$cp = New-Object System.Collections.Generic.List[string]
$seen = @{}
function Add-Cp([string]$key, [string]$path) {
    if (-not $seen.ContainsKey($key)) {
        $seen.Add($key, $true)
        $cp.Add($path)
    }
}

$fmeta = $null
if ($Forge) {
    if ($meta.arguments) { Write-Host "[ERROR] Forge support in this script is for 1.12.x and older only." -ForegroundColor Red; exit 1 }
    $fjson = Join-Path $root "versions\forge-$Forge\forge-$Forge.json"
    if (-not (Test-Path $fjson)) { Stop-Missing "Forge json for $Forge" }
    $fmeta = Get-Content -Raw -Path $fjson | ConvertFrom-Json

    foreach ($fl in $fmeta.libraries) {
        if ($fl.clientreq -eq $false) { continue }
        $rel = Get-MavenPath $fl.name
        $p = Join-Path $libDir ($rel -replace "/", "\")
        if (-not (Test-Path $p)) { Stop-Missing "library $rel" }
        $n = $fl.name.Split(":")
        $key = $n[0] + ":" + $n[1]
        if ($n.Count -gt 3) { $key += ":" + $n[3] }
        Add-Cp $key $p
    }
}

$fabricMeta = $null
$fabricProfile = Join-Path $verDir "fabric-profile.json"
if (-not $Forge -and -not $Vanilla -and (Test-Path $fabricProfile)) {
    $fabricMeta = Get-Content -Raw -Path $fabricProfile | ConvertFrom-Json
    foreach ($fl in $fabricMeta.libraries) {
        $rel = Get-MavenPath $fl.name
        $p = Join-Path $libDir ($rel -replace "/", "\")
        if (-not (Test-Path $p)) { Stop-Missing "Fabric library $rel" }
        $n = $fl.name.Split(":")
        $key = $n[0] + ":" + $n[1]
        if ($n.Count -gt 3) { $key += ":" + $n[3] }
        Add-Cp $key $p
    }
}

foreach ($lib in $meta.libraries) {
    if (-not (Test-Rules $lib.rules)) { continue }
    $art = $lib.downloads.artifact
    if ($art) {
        $p = Join-Path $libDir ($art.path -replace "/", "\")
        if (-not (Test-Path $p)) { Stop-Missing "library $($art.path)" }
        $n = $lib.name.Split(":")
        $key = $n[0] + ":" + $n[1]
        if ($n.Count -gt 3) { $key += ":" + $n[3] }
        Add-Cp $key $p
    }
}
$cp.Add($jarPath)

if (-not (Test-Path $nativeDir) -or -not (Get-ChildItem $nativeDir -ErrorAction SilentlyContinue)) {
    Write-Host "[WARN] natives folder is empty. If the game crashes on startup, run .\download.ps1 again." -ForegroundColor Yellow
}
if ($Forge) {
    $modsDir = Join-Path $root "mods"
    New-Item -ItemType Directory -Force -Path $modsDir | Out-Null
    if (-not (Get-ChildItem $modsDir -Filter "*ptifine*.jar" -ErrorAction SilentlyContinue)) {
        Write-Host "[INFO] No OptiFine jar in .\mods - shaders will not be available. Put OptiFine 1.11.2 (HD U G5) there." -ForegroundColor Yellow
    }
}

$authUuid  = "00000000-0000-0000-0000-000000000000"
$authToken = "0"
$userType  = "legacy"
if ($Login) {
    . (Join-Path $root "auth.ps1")
    $authDir = Join-Path $root "auth"
    if (-not $ClientId) {
        $cidFile = Join-Path $authDir "client_id.txt"
        if (Test-Path $cidFile) { $ClientId = (Get-Content -Raw -Path $cidFile).Trim() }
    }
    if ($ClientId -notmatch '^[0-9a-fA-F-]{36}$') {
        Write-Host "[ERROR] Microsoft login needs an Azure client ID that Mojang has approved." -ForegroundColor Red
        Write-Host "  1) portal.azure.com > Microsoft Entra ID > App registrations > New registration" -ForegroundColor Yellow
        Write-Host "     (personal Microsoft accounts only; Authentication > Allow public client flows = Yes)" -ForegroundColor Yellow
        Write-Host "  2) Apply for Minecraft API access with that ID: https://aka.ms/mce-reviewappid  (can take days to weeks)" -ForegroundColor Yellow
        Write-Host "  3) Save the Application (client) ID as one line in .\auth\client_id.txt, or pass -ClientId <id>" -ForegroundColor Yellow
        Write-Host "  Never use another launcher's client ID." -ForegroundColor Yellow
        exit 1
    }
    try {
        $session = Get-MinecraftSession -ClientId $ClientId -AuthDir $authDir
    } catch {
        Write-Host "[ERROR] $_" -ForegroundColor Red
        exit 1
    }
    $User      = $session.name
    $authUuid  = $session.uuid
    $authToken = $session.token
    $userType  = "msa"
    Write-Host "Signed in as $User" -ForegroundColor Green
}

$vars = @{
    auth_player_name   = $User
    version_name       = $Version
    game_directory     = $root
    assets_root        = $assetsDir
    assets_index_name  = $meta.assetIndex.id
    auth_uuid          = $authUuid
    auth_access_token  = $authToken
    user_type          = $userType
    user_properties    = "{}"
    profile_properties = "{}"
    version_type       = $meta.type
    clientid           = "0"
    auth_xuid          = "0"
    natives_directory  = $nativeDir
    launcher_name      = "portable"
    launcher_version   = "1.0"
    classpath          = ($cp -join ";")
}

function Expand-Arg($s) {
    foreach ($k in $vars.Keys) { $s = $s.Replace('${' + $k + '}', [string]$vars[$k]) }
    return $s
}

function Get-Args($list) {
    $out = @()
    foreach ($a in $list) {
        if ($a -is [string]) { $out += Expand-Arg $a }
        elseif (Test-Rules $a.rules) {
            foreach ($v in @($a.value)) { $out += Expand-Arg ([string]$v) }
        }
    }
    return $out
}

$mainClass = $meta.mainClass
$mcArgs = $null
if ($Forge) {
    $mainClass = $fmeta.mainClass
    $mcArgs = $fmeta.minecraftArguments
} elseif (-not $meta.arguments) {
    $mcArgs = $meta.minecraftArguments
}

if ($mcArgs) {
    # old format (1.12.x and older, and all Forge of that era)
    $jvmArgs = @("-Xmx$Ram", "-Djava.library.path=$nativeDir", "-Dminecraft.launcher.brand=portable", "-Dminecraft.launcher.version=1.0", "-cp", $vars.classpath)
    $gameArgs = @(($mcArgs.Trim() -split '\s+') | ForEach-Object { Expand-Arg $_ })
} else {
    # new format (1.13+)
    $jvmArgs  = @("-Xmx$Ram") + (Get-Args $meta.arguments.jvm)
    $gameArgs = Get-Args $meta.arguments.game
    if ($fabricMeta) {
        $mainClass = $fabricMeta.mainClass
        if ($fabricMeta.arguments -and $fabricMeta.arguments.jvm)  { $jvmArgs  += Get-Args $fabricMeta.arguments.jvm }
        if ($fabricMeta.arguments -and $fabricMeta.arguments.game) { $gameArgs += Get-Args $fabricMeta.arguments.game }
    }
}

$label = $Version
if ($Forge) { $label = "$Version + Forge $Forge" }
elseif ($fabricMeta) { $label = "$Version + $($fabricMeta.id)" }
Write-Host "Launching Minecraft $label as $User ($Ram RAM) in $root" -ForegroundColor Green
Write-Host "Java: $Java"
if ($NoLaunch) { Write-Host "(-NoLaunch set, not starting the game)"; exit 0 }

if ($jw) {
    function Quote-Arg([string]$a) {
        if ($a -notmatch '[\s"]') { return $a }
        $a = $a -replace '(\\*)"', '$1$1\"'
        $a = $a -replace '(\\+)$', '$1$1'
        return '"' + $a + '"'
    }
    $all = @($jvmArgs) + @($mainClass) + @($gameArgs)
    $argLine = ($all | ForEach-Object { Quote-Arg ([string]$_) }) -join " "
    $logDir = Join-Path $root "logs"
    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    Start-Process -FilePath $Java -ArgumentList $argLine -WorkingDirectory $root `
        -RedirectStandardOutput (Join-Path $logDir "javaw-output.log") `
        -RedirectStandardError  (Join-Path $logDir "javaw-error.log")
    Write-Host "Started with javaw (no console). Game log: logs\latest.log   Startup errors: logs\javaw-error.log" -ForegroundColor Green
    exit 0
}

& $Java @jvmArgs $mainClass @gameArgs
Write-Host "`nGame exited with code $LASTEXITCODE"
