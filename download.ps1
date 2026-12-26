# download.ps1 (vanilla, any version) - downloads EVERYTHING for a portable Minecraft install, including the right Java:
# version json, client jar, libraries, natives, asset index and all asset objects.
# No mods. Java (8/17/21 - whatever the version needs) is downloaded into .\java if it is not there yet.
# Existing files that pass the SHA-1 check are skipped; only missing/corrupt files are fetched.
# Usage: .\download.ps1   (Minecraft 1.21.11 + Fabric + Sodium/Iris/Continuity, Java 21)
#        .\download.ps1 -Version 1.21.11
#        .\download.ps1 -Version 1.21.11 -NoAssets   (skips sound/language files)
#        .\download.ps1 -Version 1.21.11 -Fabric latest   (installs Fabric loader + Fabric API for mods)
#        .\download.ps1 -Version 1.21.11 -Fabric 0.18.1   (a specific Fabric loader version)
#        .\download.ps1 -Version 1.21.11 -Fabric latest -OptiFineLike $true   (adds Sodium + Iris shaders + Continuity)
param(
    [string]$Version = "1.21.11",
    [string]$Forge = "",
    [string]$Fabric = "latest",
    [bool]$OptiFineLike = $true,
    [switch]$NoAssets
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ProgressPreference = "SilentlyContinue"
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$root      = $PSScriptRoot
Set-Location $root
$verDir    = Join-Path $root "versions\$Version"
$jsonPath  = Join-Path $verDir "$Version.json"
$jarPath   = Join-Path $verDir "$Version.jar"
$nativeDir = Join-Path $verDir "natives"
$libDir    = Join-Path $root "libraries"
$assetsDir = Join-Path $root "assets"

New-Item -ItemType Directory -Force -Path $verDir, $nativeDir, $libDir, (Join-Path $assetsDir "indexes"), (Join-Path $assetsDir "objects") | Out-Null

$script:failed = 0
$script:wc = New-Object System.Net.WebClient
$script:wc.Headers.Add("User-Agent", "Mozilla/5.0 (portable-mc-launcher)")

# Returns "ok" (already valid), "downloaded" or "failed"
function Get-Verified {
    param([string]$Url, [string]$Dest, [string]$Sha1)

    if (Test-Path $Dest) {
        if (-not $Sha1) { return "ok" }
        if ((Get-FileHash -Path $Dest -Algorithm SHA1).Hash -eq $Sha1) { return "ok" }
    }

    $dir = Split-Path $Dest -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $tmp = "$Dest.part"

    for ($i = 1; $i -le 3; $i++) {
        try {
            $script:wc.DownloadFile($Url, $tmp)
            if ($Sha1 -and ((Get-FileHash -Path $tmp -Algorithm SHA1).Hash -ne $Sha1)) { throw "hash mismatch" }
            Move-Item -Path $tmp -Destination $Dest -Force
            return "downloaded"
        } catch {
            if (Test-Path $tmp) { Remove-Item -Path $tmp -Force }
            if ($i -eq 3) {
                Write-Host "`n[FAIL] $Url" -ForegroundColor Red
                $script:failed++
                return "failed"
            }
            Start-Sleep -Seconds 1
        }
    }
}

# Tries several URLs in order (no hash available). Returns "downloaded" or "failed"
function Get-AnyUrl {
    param([string[]]$Urls, [string]$Dest)
    $dir = Split-Path $Dest -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $tmp = "$Dest.part"
    foreach ($u in $Urls) {
        try {
            $script:wc.DownloadFile($u, $tmp)
            Move-Item -Path $tmp -Destination $Dest -Force
            return "downloaded"
        } catch {
            if (Test-Path $tmp) { Remove-Item -Path $tmp -Force }
        }
    }
    Write-Host "`n[FAIL] $($Urls[0])" -ForegroundColor Red
    $script:failed++
    return "failed"
}

function Get-MavenPath($name) {
    $p = $name.Split(":")
    $g = $p[0].Replace(".", "/")
    $cls = ""
    if ($p.Count -gt 3) { $cls = "-" + $p[3] }
    return "$g/$($p[1])/$($p[2])/$($p[1])-$($p[2])$cls.jar"
}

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


function Test-Rules($rules) {
    if (-not $rules) { return $true }
    $allowed = $false
    foreach ($r in $rules) {
        $match = $true
        if ($r.features) { $match = $false }
        if ($r.os) {
            if ($r.os.name -and $r.os.name -ne "windows") { $match = $false }
            if ($r.os.arch) { $match = $false }   # this PC is 64-bit x86; skip x86/arm64-only entries
        }
        if ($match) { $allowed = ($r.action -eq "allow") }
    }
    return $allowed
}

# ---------- 1. Version json ----------
Write-Host "[1/5] Version json" -ForegroundColor Cyan
if (-not (Test-Path $jsonPath)) {
    $manifest = Invoke-RestMethod -Uri "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json" -UseBasicParsing
    $entry = $manifest.versions | Where-Object { $_.id -eq $Version }
    if (-not $entry) { throw "Version $Version not found in Mojang manifest." }
    Invoke-WebRequest -Uri $entry.url -OutFile $jsonPath -UseBasicParsing
    Write-Host "  saved $Version.json"
} else {
    Write-Host "  $Version.json already present"
}
$meta = Get-Content -Raw -Path $jsonPath | ConvertFrom-Json

# ---------- Java ----------
$needJava = 8
if ($meta.javaVersion -and $meta.javaVersion.majorVersion) { $needJava = [int]$meta.javaVersion.majorVersion }
$javaExe = Join-Path $root "java\bin\java.exe"
Write-Host "[Java] Minecraft $Version needs Java $needJava or newer" -ForegroundColor Cyan
if (-not (Test-Path $javaExe)) {
    Write-Host "  downloading portable Java $needJava (Temurin JRE, 64-bit)..."
    $zip = Join-Path $root "java$needJava.zip"
    $tmp = Join-Path $root "java_tmp"
    $javaUrls = @("https://api.adoptium.net/v3/binary/latest/$needJava/ga/windows/x64/jre/hotspot/normal/eclipse")
    if ($needJava -eq 8) {
        # newest Java 8 builds (8u504) crashed old Minecraft jars with "invalid CEN header"; 8u402 works, so try it first
        $javaUrls = @("https://api.adoptium.net/v3/binary/version/jdk8u402-b06/windows/x64/jre/hotspot/normal/eclipse") + $javaUrls
    }
    $res = Get-AnyUrl $javaUrls $zip
    if ($res -eq "failed") {
        Write-Host "  [FAIL] Could not download Java. Extract a Java $needJava JRE yourself so that java\bin\java.exe exists." -ForegroundColor Red
    } else {
        Expand-Archive -Path $zip -DestinationPath $tmp -Force
        $inner = Get-ChildItem $tmp -Directory | Select-Object -First 1
        New-Item -ItemType Directory -Force -Path (Join-Path $root "java") | Out-Null
        Move-Item -Path (Join-Path $inner.FullName "*") -Destination (Join-Path $root "java")
        Remove-Item -Path $zip -Force
        Remove-Item -Path $tmp -Recurse -Force
        Write-Host "  Java installed into .\java" -ForegroundColor Green
    }
} else {
    $have = Get-JavaMajor $javaExe
    if ($have -lt $needJava) {
        Write-Host "  [WARN] .\java is Java $have but this version needs Java $needJava. Rename or delete .\java and run this script again." -ForegroundColor Yellow
    } else {
        Write-Host "  .\java is Java $have - OK" -ForegroundColor DarkGray
    }
}

# ---------- 2. Client jar ----------
Write-Host "[2/5] Client jar" -ForegroundColor Cyan
$r = Get-Verified $meta.downloads.client.url $jarPath $meta.downloads.client.sha1
Write-Host "  $Version.jar : $r"

# ---------- 3. Libraries + natives ----------
Write-Host "[3/5] Libraries" -ForegroundColor Cyan
$nativeJars = New-Object System.Collections.Generic.List[string]
$libTotal = 0; $libNew = 0

foreach ($lib in $meta.libraries) {
    if (-not (Test-Rules $lib.rules)) { continue }

    $art = $lib.downloads.artifact
    if ($art) {
        $dest = Join-Path $libDir ($art.path -replace "/", "\")
        $libTotal++
        $res = Get-Verified $art.url $dest $art.sha1
        if ($res -eq "downloaded") { $libNew++ }
        if ($art.path -match "natives-windows") { $nativeJars.Add($dest) }
    }

    if ($lib.natives -and $lib.natives.windows) {
        $cls = $lib.natives.windows -replace '\$\{arch\}', "64"
        $c = $lib.downloads.classifiers.$cls
        if ($c) {
            $dest = Join-Path $libDir ($c.path -replace "/", "\")
            $libTotal++
            $res = Get-Verified $c.url $dest $c.sha1
            if ($res -eq "downloaded") { $libNew++ }
            $nativeJars.Add($dest)
        }
    }
}
Write-Host "  $libTotal libraries checked, $libNew newly downloaded"

Write-Host "  extracting natives..."
foreach ($nj in $nativeJars) {
    if (-not (Test-Path $nj)) { continue }
    $zip = [System.IO.Compression.ZipFile]::OpenRead($nj)
    try {
        foreach ($e in $zip.Entries) {
            if ($e.FullName -like "META-INF*" -or $e.Name -eq "") { continue }
            if ($e.Name -notmatch "\.(dll|so|dylib)$") { continue }
            $out = Join-Path $nativeDir $e.Name
            if (-not (Test-Path $out)) {
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $out)
            }
        }
    } finally { $zip.Dispose() }
}

# ---------- 4. Asset index ----------
Write-Host "[4/5] Asset index" -ForegroundColor Cyan
$indexId   = $meta.assetIndex.id
$indexPath = Join-Path $assetsDir "indexes\$indexId.json"
$r = Get-Verified $meta.assetIndex.url $indexPath $meta.assetIndex.sha1
Write-Host "  $indexId.json : $r"

# ---------- 5. Asset objects ----------
$total = 0; $valid = 0; $new = 0
if ($NoAssets) {
    Write-Host "[5/5] Asset objects: skipped (-NoAssets)" -ForegroundColor Yellow
} else {
    Write-Host "[5/5] Asset objects (sounds, languages, etc.)" -ForegroundColor Cyan
    $index = Get-Content -Raw -Path $indexPath | ConvertFrom-Json
    $objects = @($index.objects.PSObject.Properties)
    $total = $objects.Count
    $current = 0; $valid = 0; $new = 0

    foreach ($o in $objects) {
        $current++
        $hash   = $o.Value.hash
        $prefix = $hash.Substring(0, 2)
        $dest   = Join-Path $assetsDir "objects\$prefix\$hash"
        $url    = "https://resources.download.minecraft.net/$prefix/$hash"

        if (($current % 25 -eq 0) -or ($current -eq $total)) {
            Write-Host -NoNewline ("`r  [{0}/{1}] checked" -f $current, $total)
        }

        $res = Get-Verified $url $dest $hash
        if ($res -eq "ok") { $valid++ } elseif ($res -eq "downloaded") { $new++ }
    }
    Write-Host ""
}

# ---------- Forge (optional) ----------
if ($Forge) {
    Write-Host "`n[Forge] $Forge" -ForegroundColor Cyan
    New-Item -ItemType Directory -Force -Path (Join-Path $root "mods"), (Join-Path $root "resourcepacks"), (Join-Path $root "shaderpacks") | Out-Null

    $installer = Join-Path $root "versions\forge-$Forge-installer.jar"
    $iurl = "https://maven.minecraftforge.net/net/minecraftforge/forge/$Forge/forge-$Forge-installer.jar"
    if (-not (Test-Path $installer)) {
        Write-Host "  downloading Forge installer..."
        $res = Get-AnyUrl @($iurl) $installer
        if ($res -eq "failed") { throw "Could not download the Forge installer. Check the version string: $Forge" }
    }

    $zip = [System.IO.Compression.ZipFile]::OpenRead($installer)
    try {
        $pe = $zip.GetEntry("install_profile.json")
        if (-not $pe) { throw "install_profile.json not found in the installer." }
        $sr = New-Object System.IO.StreamReader($pe.Open())
        $profile = $sr.ReadToEnd() | ConvertFrom-Json
        $sr.Dispose()

        if (-not $profile.versionInfo) {
            throw "This Forge version uses the newer installer format (1.13+), which this script does not support."
        }
        $fv = $profile.versionInfo

        # Save forge version json
        $fdir = Join-Path $root "versions\forge-$Forge"
        New-Item -ItemType Directory -Force -Path $fdir | Out-Null
        $fv | ConvertTo-Json -Depth 20 | Set-Content -Path (Join-Path $fdir "forge-$Forge.json") -Encoding UTF8
        Write-Host "  saved forge-$Forge.json"

        # Extract the forge jar itself from the installer
        $coord = $profile.install.path
        $dest = Join-Path $libDir ((Get-MavenPath $coord) -replace "/", "\")
        if (-not (Test-Path $dest)) {
            $fe = $zip.GetEntry($profile.install.filePath)
            if (-not $fe) { throw "Forge jar $($profile.install.filePath) not found inside the installer." }
            New-Item -ItemType Directory -Force -Path (Split-Path $dest -Parent) | Out-Null
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($fe, $dest)
            Write-Host "  extracted forge jar"
        }
    } finally { $zip.Dispose() }

    # Forge libraries
    $fNew = 0; $fTotal = 0
    foreach ($fl in $fv.libraries) {
        if ($fl.clientreq -eq $false) { continue }
        if ($fl.name -like "net.minecraftforge:forge:*") { continue }
        $rel  = Get-MavenPath $fl.name
        $dest = Join-Path $libDir ($rel -replace "/", "\")
        $fTotal++
        if (Test-Path $dest) { continue }

        $urls = @()
        if ($fl.url) {
            $base = $fl.url -replace '^http://files\.minecraftforge\.net/maven/?', 'https://maven.minecraftforge.net/'
            if (-not $base.EndsWith("/")) { $base += "/" }
            $urls += ($base + $rel)
        }
        $urls += "https://libraries.minecraft.net/$rel"
        $urls += "https://maven.minecraftforge.net/$rel"
        $res = Get-AnyUrl $urls $dest
        if ($res -eq "downloaded") { $fNew++ }
    }
    Write-Host "  $fTotal Forge libraries checked, $fNew newly downloaded"
}

# Downloads the newest Modrinth build of a mod for this Minecraft version + Fabric into .\mods
function Get-ModrinthMod([string]$Slug, [string]$Pattern) {
    $modsDir = Join-Path $root "mods"
    if (Get-ChildItem -Path $modsDir -Filter $Pattern -ErrorAction SilentlyContinue) {
        Write-Host "  $Slug already in .\mods"
        return
    }
    try {
        $gv = [uri]::EscapeDataString('["' + $Version + '"]')
        $ld = [uri]::EscapeDataString('["fabric"]')
        $vers = @(Invoke-RestMethod -Uri "https://api.modrinth.com/v2/project/$Slug/version?game_versions=$gv&loaders=$ld" -UserAgent "portable-mc-launcher")
        if ($vers.Count -eq 0) { throw "no build listed for $Version" }
        $f = @($vers[0].files | Where-Object { $_.primary })[0]
        if (-not $f) { $f = $vers[0].files[0] }
        $res = Get-Verified $f.url (Join-Path $modsDir $f.filename) $f.hashes.sha1
        Write-Host "  $Slug : $($f.filename) ($res)"
    } catch {
        Write-Host "  [WARN] Could not fetch $Slug automatically ($_)." -ForegroundColor Yellow
        Write-Host "         Download it from https://modrinth.com/mod/$Slug and put the jar in .\mods" -ForegroundColor Yellow
    }
}

# ---------- Fabric (optional) ----------
if ($Fabric) {
    Write-Host "`n[Fabric] loader $Fabric" -ForegroundColor Cyan
    $modsDir = Join-Path $root "mods"
    New-Item -ItemType Directory -Force -Path $modsDir | Out-Null

    try {
        $loaders = Invoke-RestMethod -Uri "https://meta.fabricmc.net/v2/versions/loader/$Version" -UseBasicParsing
    } catch {
        throw "Fabric does not list Minecraft $Version (or the Fabric server is unreachable): $_"
    }
    if ($Fabric -eq "latest") {
        $pick = @($loaders | Where-Object { $_.loader.stable })[0]
        if (-not $pick) { $pick = @($loaders)[0] }
        $lv = $pick.loader.version
    } else {
        $lv = $Fabric
    }
    Write-Host "  using Fabric loader $lv"

    $fprofilePath = Join-Path $verDir "fabric-profile.json"
    Invoke-WebRequest -Uri "https://meta.fabricmc.net/v2/versions/loader/$Version/$lv/profile/json" -OutFile $fprofilePath -UseBasicParsing
    $fp = Get-Content -Raw -Path $fprofilePath | ConvertFrom-Json

    $fNew = 0; $fTotal = 0
    foreach ($fl in $fp.libraries) {
        $rel  = Get-MavenPath $fl.name
        $dest = Join-Path $libDir ($rel -replace "/", "\")
        $fTotal++
        if (Test-Path $dest) { continue }
        $base = "https://maven.fabricmc.net/"
        if ($fl.url) { $base = $fl.url }
        if (-not $base.EndsWith("/")) { $base += "/" }
        $res = Get-AnyUrl @(($base + $rel), "https://maven.fabricmc.net/$rel", "https://libraries.minecraft.net/$rel") $dest
        if ($res -eq "downloaded") { $fNew++ }
    }
    Write-Host "  $fTotal Fabric libraries checked, $fNew newly downloaded"

    New-Item -ItemType Directory -Force -Path (Join-Path $root "resourcepacks"), (Join-Path $root "shaderpacks") | Out-Null

    # Fabric API (almost every Fabric mod needs it) from Modrinth
    Get-ModrinthMod "fabric-api" "fabric-api*.jar"

    if ($OptiFineLike) {
        Write-Host "  OptiFine-style mods (OptiFine itself does not run on Fabric):"
        Get-ModrinthMod "sodium"     "sodium*.jar"      # performance
        Get-ModrinthMod "iris"       "iris*.jar"        # shader packs (needs Sodium)
        Get-ModrinthMod "continuity" "continuity*.jar"  # connected textures (glass etc.)
    }
}

Write-Host "`n================ Summary ================" -ForegroundColor Cyan
Write-Host "Version              : $Version"
if ($Forge) { Write-Host "Forge                : $Forge" }
if ($Fabric) { Write-Host "Fabric loader        : $lv" }
if ($NoAssets) { Write-Host "Assets               : skipped" } else { Write-Host "Assets total         : $total" }
Write-Host "Already valid        : $valid" -ForegroundColor Gray
Write-Host "Newly downloaded     : $new" -ForegroundColor Green
if ($script:failed -gt 0) {
    Write-Host "Failed               : $($script:failed)  (run the script again to retry)" -ForegroundColor Red
} else {
    Write-Host "Failed               : 0" -ForegroundColor Green
    Write-Host "`nAll done. Start the game with the run .bat file." -ForegroundColor Green
}
Write-Host "=========================================`n"
