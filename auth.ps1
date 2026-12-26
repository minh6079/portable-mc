# auth.ps1 - Microsoft -> Xbox Live -> Minecraft sign-in (device code flow). Dot-sourced by run.ps1 -Login.
# Needs a Mojang-approved Azure client ID (see the notes printed by run.ps1 -Login if you have none).
# The refresh token is saved encrypted with Windows DPAPI in .\auth\refresh.token
# (only readable by your Windows user on this PC - on another PC you simply sign in again).

function Protect-Text([string]$t) {
    return (ConvertTo-SecureString $t -AsPlainText -Force | ConvertFrom-SecureString)
}

function Unprotect-Text([string]$e) {
    $ss = ConvertTo-SecureString $e
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

function Get-ErrorBody($err) {
    try { return ($err.ErrorDetails.Message | ConvertFrom-Json) } catch { return $null }
}

function Invoke-JsonPost([string]$Url, $Body) {
    return Invoke-RestMethod -Uri $Url -Method Post -ContentType "application/json" -Headers @{ Accept = "application/json" } -Body ($Body | ConvertTo-Json -Depth 6 -Compress)
}

function Get-MinecraftSession {
    param([string]$ClientId, [string]$AuthDir)

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    New-Item -ItemType Directory -Force -Path $AuthDir | Out-Null
    $tokenFile = Join-Path $AuthDir "refresh.token"
    $scope     = "XboxLive.signin offline_access"
    $tokenUrl  = "https://login.microsoftonline.com/consumers/oauth2/v2.0/token"
    $msToken   = $null

    # 1a. Try the saved refresh token
    if (Test-Path $tokenFile) {
        try {
            $rt = Unprotect-Text ((Get-Content -Raw -Path $tokenFile).Trim())
            $msToken = Invoke-RestMethod -Uri $tokenUrl -Method Post -Body @{
                client_id = $ClientId; grant_type = "refresh_token"; refresh_token = $rt; scope = $scope
            }
        } catch {
            Write-Host "Saved sign-in expired or unreadable on this PC - signing in again." -ForegroundColor Yellow
            $msToken = $null
        }
    }

    # 1b. Device code sign-in (you type a short code on microsoft.com/link)
    if (-not $msToken) {
        try {
            $dc = Invoke-RestMethod -Uri "https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode" -Method Post -Body @{
                client_id = $ClientId; scope = $scope
            }
        } catch {
            $e = Get-ErrorBody $_
            throw "Microsoft rejected the client ID: $($e.error_description)"
        }
        Write-Host ""
        Write-Host "  1) Open  $($dc.verification_uri)" -ForegroundColor Cyan
        Write-Host "  2) Enter the code  $($dc.user_code)" -ForegroundColor Cyan
        Write-Host "  3) Sign in with the Microsoft account that owns Minecraft Java Edition" -ForegroundColor Cyan
        Write-Host ""
        try { Start-Process $dc.verification_uri } catch {}

        $deadline = (Get-Date).AddSeconds([int]$dc.expires_in)
        while ((Get-Date) -lt $deadline) {
            Start-Sleep -Seconds ([int]$dc.interval)
            try {
                $msToken = Invoke-RestMethod -Uri $tokenUrl -Method Post -Body @{
                    client_id = $ClientId
                    grant_type = "urn:ietf:params:oauth:grant-type:device_code"
                    device_code = $dc.device_code
                }
                break
            } catch {
                $e = Get-ErrorBody $_
                if ($e.error -eq "authorization_pending") { continue }
                if ($e.error -eq "slow_down") { Start-Sleep -Seconds 5; continue }
                throw "Microsoft sign-in failed: $($e.error_description)"
            }
        }
        if (-not $msToken) { throw "Sign-in timed out. Run again and enter the code faster." }
    }

    Protect-Text $msToken.refresh_token | Set-Content -Path $tokenFile -Encoding ASCII

    # 2. Xbox Live
    $xbl = Invoke-JsonPost "https://user.auth.xboxlive.com/user/authenticate" @{
        Properties = @{ AuthMethod = "RPS"; SiteName = "user.auth.xboxlive.com"; RpsTicket = "d=$($msToken.access_token)" }
        RelyingParty = "http://auth.xboxlive.com"
        TokenType = "JWT"
    }
    $uhs = $xbl.DisplayClaims.xui[0].uhs

    # 3. XSTS
    try {
        $xsts = Invoke-JsonPost "https://xsts.auth.xboxlive.com/xsts/authorize" @{
            Properties = @{ SandboxId = "RETAIL"; UserTokens = @($xbl.Token) }
            RelyingParty = "rp://api.minecraftservices.com/"
            TokenType = "JWT"
        }
    } catch {
        $b = Get-ErrorBody $_
        switch ($b.XErr) {
            2148916233 { throw "This Microsoft account has no Xbox profile yet. Sign in once at minecraft.net or xbox.com to create it." }
            2148916235 { throw "Xbox Live is not available in this account's country." }
            2148916238 { throw "This is a child account. An adult must add it to a Microsoft family first." }
            default    { throw "Xbox sign-in failed (XErr $($b.XErr))." }
        }
    }

    # 4. Minecraft services
    try {
        $mc = Invoke-JsonPost "https://api.minecraftservices.com/authentication/login_with_xbox" @{
            identityToken = "XBL3.0 x=$uhs;$($xsts.Token)"
        }
    } catch {
        $code = 0
        try { $code = [int]$_.Exception.Response.StatusCode } catch {}
        if ($code -eq 403) {
            throw "Minecraft refused this client ID (403 Invalid app registration). New Azure apps must be approved by Mojang first: https://aka.ms/mce-reviewappid"
        }
        throw
    }

    # 5. Profile (also proves the account owns Java Edition)
    try {
        $prof = Invoke-RestMethod -Uri "https://api.minecraftservices.com/minecraft/profile" -Headers @{ Authorization = "Bearer $($mc.access_token)" }
    } catch {
        throw "No Minecraft Java profile found - this account does not own Minecraft: Java Edition."
    }

    return @{ name = $prof.name; uuid = $prof.id; token = $mc.access_token }
}
