# ==============================================================================
# Nookey Windows 一键推送本地公钥工具 (win-push.ps1)
# Repository: https://github.com/YuanquYuefu/Nookey
# 用法（在 Windows PowerShell 中直接运行，无需手动找文件/复制粘贴）：
#   irm https://raw.githubusercontent.com/YuanquYuefu/Nookey/main/win-push.ps1 | iex
# ==============================================================================

function Write-NkInfo { param([string]$Msg) Write-Host "[信息] " -ForegroundColor Cyan -NoNewline; Write-Host $Msg }
function Write-NkOk   { param([string]$Msg) Write-Host "[成功] " -ForegroundColor Green -NoNewline; Write-Host $Msg }
function Write-NkWarn { param([string]$Msg) Write-Host "[警告] " -ForegroundColor Yellow -NoNewline; Write-Host $Msg }
function Write-NkErr  { param([string]$Msg) Write-Host "[错误] " -ForegroundColor Red -NoNewline; Write-Host $Msg }

function Parse-SshTarget {
    param([string]$InputTarget)

    $t = $InputTarget.Trim()
    $user = "root"
    $hostAddr = ""
    $port = 22
    $portExplicit = $false

    # 1. 允许直接粘贴完整 ssh 命令或 ssh:// 链接
    $t = $t -replace '^(?i)ssh\s+', ''
    $t = $t -replace '^(?i)ssh://', ''

    # 2. 提取任意位置的 -p 10000 / -p10000 / -P 10000
    if ($t -match '(?:^|\s)-[pP]\s*(\d+)(?=\s|$)') {
        $port = [int]$Matches[1]
        $portExplicit = $true
        $t = ($t -replace '(?:^|\s)-[pP]\s*\d+(?=\s|$)', ' ').Trim()
    }

    # 3. 提取任意位置的 -l 用户名
    if ($t -match '(?:^|\s)-l\s+([^\s]+)(?=\s|$)') {
        $user = $Matches[1]
        $t = ($t -replace '(?:^|\s)-l\s+[^\s]+(?=\s|$)', ' ').Trim()
    }

    # 4. 提取空格分隔的端口（如 `1.2.3.4 10000` 或 `root@1.2.3.4 10000`）
    if (-not $portExplicit -and $t -match '^(\S+)\s+(\d+)$') {
        $t = $Matches[1]
        $port = [int]$Matches[2]
        $portExplicit = $true
    }

    # 5. 提取 user@
    if ($t -match '^([^@\s]+)@(.+)$') {
        $user = $Matches[1]
        $t = $Matches[2]
    }

    # 6. 支持 [IPv6]:port、裸 IPv6、IPv4/域名:port、纯 IPv4/域名
    if ($t -match '^\[([^\]]+)\]:(\d+)$') {
        $hostAddr = $Matches[1]
        if (-not $portExplicit) {
            $port = [int]$Matches[2]
            $portExplicit = $true
        }
    } elseif ($t -match '^\[([^\]]+)\]$') {
        $hostAddr = $Matches[1]
    } elseif ($t -match '^([^:]+):(\d+)$') {
        $hostAddr = $Matches[1]
        if (-not $portExplicit) {
            $port = [int]$Matches[2]
            $portExplicit = $true
        }
    } else {
        $hostAddr = $t
    }

    $hostAddr = $hostAddr.Trim()

    return [PSCustomObject]@{
        User         = $user
        Host         = $hostAddr
        Port         = $port
        PortExplicit = $portExplicit
    }
}

function Select-LocalPubKey {
    $sshDir = Join-Path $env:USERPROFILE ".ssh"
    if (-not (Test-Path $sshDir)) {
        New-Item -ItemType Directory -Path $sshDir -Force | Out-Null
    }

    # 按优先级搜集本地所有 .pub 公钥
    $preferred = @("id_ed25519.pub", "id_ecdsa.pub", "id_rsa.pub")
    $found = New-Object System.Collections.Generic.List[System.IO.FileInfo]

    foreach ($name in $preferred) {
        $p = Join-Path $sshDir $name
        if (Test-Path $p) {
            $found.Add((Get-Item $p))
        }
    }

    Get-ChildItem -Path $sshDir -Filter "*.pub" -File -ErrorAction SilentlyContinue | ForEach-Object {
        if ($preferred -notcontains $_.Name) {
            $found.Add($_)
        }
    }

    if ($found.Count -eq 0) {
        Write-NkWarn "未在 $sshDir 中找到任何本地 SSH 公钥（*.pub）。"
        $ans = Read-Host "是否立即在本地自动生成一把新的 Ed25519 密钥对？[Y/n]"
        if ($ans -and $ans.Trim().ToUpper() -notin @("Y", "YES")) {
            Write-NkInfo "已取消操作。"
            return $null
        }
        $keyPath = Join-Path $sshDir "id_ed25519"
        Write-NkInfo "正在本地生成 Ed25519 密钥对（私钥仅保存在你的电脑上）..."
        # 兼容 Windows PowerShell 5.1 与 PowerShell 7+ 的空口令传参差异
        $emptyPass = if ($PSVersionTable.PSVersion.Major -ge 7) { "" } else { '""' }
        & ssh-keygen -t ed25519 -f $keyPath -N $emptyPass
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path "$keyPath.pub")) {
            Write-NkErr "生成本地密钥对失败。"
            return $null
        }
        Write-NkOk "已生成密钥对：$keyPath（私钥）与 $keyPath.pub（公钥）"
        return (Get-Item "$keyPath.pub")
    }

    if ($found.Count -eq 1) {
        Write-NkOk "已自动找到本地公钥：$($found[0].FullName)"
        return $found[0]
    }

    Write-NkInfo "在 $sshDir 中找到多把本地公钥，请选择要推送的一把："
    for ($i = 0; $i -lt $found.Count; $i++) {
        $preview = (Get-Content -Path $found[$i].FullName -TotalCount 1 -ErrorAction SilentlyContinue)
        if ($preview -and $preview.Length -gt 65) {
            $preview = $preview.Substring(0, 62) + "..."
        }
        Write-Host ("  [{0}] {1}  ({2})" -f ($i + 1), $found[$i].Name, $preview) -ForegroundColor Cyan
    }

    $sel = Read-Host "请输入编号 [默认 1]"
    if ([string]::IsNullOrWhiteSpace($sel)) {
        return $found[0]
    }
    $idx = 0
    if ([int]::TryParse($sel.Trim(), [ref]$idx) -and $idx -ge 1 -and $idx -le $found.Count) {
        return $found[$idx - 1]
    }

    Write-NkErr "无效的编号。"
    return $null
}

function Test-SshAcceptNewSupported {
    $ErrorActionPreference = "Continue"
    $PSNativeCommandUseErrorActionPreference = $false
    try {
        $null = & ssh -F none -G -o StrictHostKeyChecking=accept-new nookey-probe 2>&1
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

function Build-RemotePushPayload {
    param(
        [string]$PubLine,
        [string]$KeyBlob
    )

    $b64Key = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($PubLine))
    $b64Blob = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($KeyBlob))

    # 通过退出码回传状态（41=新写入, 42=已存在），避免 PowerShell 捕获 stdout 导致 Windows OpenSSH 交互提示不回显
    $shLines = @(
        'set -e',
        'umask 077',
        'mkdir -p "$HOME/.ssh" && touch "$HOME/.ssh/authorized_keys" && chmod 700 "$HOME/.ssh" && chmod 600 "$HOME/.ssh/authorized_keys"',
        "K=`$(printf '%s' '$b64Key' | base64 -d | tr -d '\r')",
        "B=`$(printf '%s' '$b64Blob' | base64 -d | tr -d '\r')",
        '[ -n "$K" ] && [ -n "$B" ]',
        'if grep -Fq "$B" "$HOME/.ssh/authorized_keys" 2>/dev/null; then',
        '    exit 42',
        'else',
        '    if [ -s "$HOME/.ssh/authorized_keys" ] && [ -n "$(tail -c 1 "$HOME/.ssh/authorized_keys" | tr -d ''\n'')" ]; then',
        '        printf ''\n'' >> "$HOME/.ssh/authorized_keys"',
        '    fi',
        '    printf "%s\n" "$K" >> "$HOME/.ssh/authorized_keys"',
        '    exit 41',
        'fi'
    )
    $shScript = ($shLines -join "`n") + "`n"
    return [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($shScript))
}

function Test-SshKeyLogin {
    param(
        [string]$SshDest,
        [int]$Port,
        [string]$PrivPath,
        [bool]$HasPriv,
        [bool]$AcceptNewSupported = $false,
        [int]$TimeoutMs = 12000
    )

    $argList = New-Object System.Collections.Generic.List[string]
    $argList.Add("-T")
    $argList.Add("-n")
    $argList.Add("-p")
    $argList.Add("$Port")
    $argList.Add("-o")
    $argList.Add("BatchMode=yes")
    if ($AcceptNewSupported) {
        $argList.Add("-o")
        $argList.Add("StrictHostKeyChecking=accept-new")
    }
    $argList.Add("-o")
    $argList.Add("PreferredAuthentications=publickey")
    $argList.Add("-o")
    $argList.Add("PubkeyAuthentication=yes")
    $argList.Add("-o")
    $argList.Add("PasswordAuthentication=no")
    $argList.Add("-o")
    $argList.Add("KbdInteractiveAuthentication=no")
    $argList.Add("-o")
    $argList.Add("GSSAPIAuthentication=no")
    $argList.Add("-o")
    $argList.Add("ConnectTimeout=6")
    $argList.Add("-o")
    $argList.Add("ServerAliveInterval=4")
    $argList.Add("-o")
    $argList.Add("ServerAliveCountMax=2")
    if ($HasPriv) {
        $argList.Add("-o")
        $argList.Add("IdentitiesOnly=yes")
        $argList.Add("-i")
        $argList.Add(('"{0}"' -f $PrivPath))
    }
    $argList.Add($SshDest)
    $argList.Add('"echo NOOKEY_KEY_OK"')

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "ssh"
    $psi.Arguments = ($argList -join " ")
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $proc = $null
    try {
        $proc = [System.Diagnostics.Process]::Start($psi)
        # 立即关闭标准输入，彻底杜绝 ssh 在 Windows 下阻塞等待输入
        $proc.StandardInput.Close()

        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()

        $exited = $proc.WaitForExit($TimeoutMs)
        if (-not $exited) {
            try { $proc.Kill() } catch {}
            return [PSCustomObject]@{
                Success  = $false
                TimedOut = $true
                ExitCode = -1
                StdOut   = ""
                StdErr   = "验证连接超过 $([int]($TimeoutMs / 1000)) 秒未响应（已自动中止）"
            }
        }

        $proc.WaitForExit()
        $stdOut = if ($outTask.Wait(1000)) { $outTask.Result } else { "" }
        $stdErr = if ($errTask.Wait(1000)) { $errTask.Result } else { "" }

        return [PSCustomObject]@{
            Success  = ($proc.ExitCode -eq 0 -and $stdOut -match "NOOKEY_KEY_OK")
            TimedOut = $false
            ExitCode = $proc.ExitCode
            StdOut   = $stdOut.Trim()
            StdErr   = $stdErr.Trim()
        }
    } finally {
        if ($proc) { $proc.Dispose() }
    }
}

function Invoke-NookeyPush {
    param(
        [Parameter(Position = 0)]
        [string]$Target
    )

    $PSNativeCommandUseErrorActionPreference = $false

    Write-Host ""
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Cyan
    Write-Host "  Nookey Windows 一键推公钥工具 — 自动识别 / 零复制粘贴" -ForegroundColor White
    Write-Host "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" -ForegroundColor Cyan

    if (-not (Get-Command ssh -ErrorAction SilentlyContinue) -or -not (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) {
        Write-NkErr "当前 Windows 未检测到内置 OpenSSH 客户端（ssh / ssh-keygen）。"
        Write-NkInfo "请以管理员身份打开 PowerShell 安装：Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0"
        return
    }

    # 1. 自动选择或生成本地公钥
    $pubFile = Select-LocalPubKey
    if (-not $pubFile) { return }

    $pubLine = (Get-Content -Path $pubFile.FullName -Raw -Encoding UTF8).Trim() -replace "[\r\n]+", ""
    if ($pubLine -notmatch '^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-(ssh-ed25519|ecdsa-sha2-nistp256)@openssh\.com)\s+[A-Za-z0-9+/=]+') {
        Write-NkErr "所选公钥文件格式异常：$($pubFile.FullName)"
        return
    }

    $parts = $pubLine -split '\s+'
    $keyBlob = $parts[1]
    $privPath = $pubFile.FullName -replace '\.pub$', ''
    $hasPriv = Test-Path $privPath

    # 2. 获取小鸡地址（支持直接粘贴 ssh 命令 / -p 端口 / IP:端口 / 单独输入端口）
    $wasInteractive = [string]::IsNullOrWhiteSpace($Target)
    if ($wasInteractive) {
        Write-Host ""
        $Target = Read-Host "请输入小鸡地址（支持 1.2.3.4 / root@1.2.3.4:10000 / ssh root@1.2.3.4 -p 10000）"
    }
    if ([string]::IsNullOrWhiteSpace($Target)) {
        Write-NkInfo "未输入地址，已退出。"
        return
    }

    $parsed = Parse-SshTarget -InputTarget $Target
    if ([string]::IsNullOrWhiteSpace($parsed.Host) -or ($parsed.Host -match '\s')) {
        Write-NkErr "无法解析主机地址：$Target"
        return
    }

    # 如果地址中未显式带端口，再友好询问一次端口（直接回车默认 22）
    if ($wasInteractive -and -not $parsed.PortExplicit) {
        $portInput = Read-Host "请输入 SSH 端口 [直接回车默认 22]"
        if (-not [string]::IsNullOrWhiteSpace($portInput)) {
            $customPort = 0
            if ([int]::TryParse($portInput.Trim(), [ref]$customPort) -and $customPort -ge 1 -and $customPort -le 65535) {
                $parsed.Port = $customPort
            } else {
                Write-NkErr "端口号无效：$portInput（请输入 1-65535 之间的数字）"
                return
            }
        }
    }

    if ($parsed.Port -lt 1 -or $parsed.Port -gt 65535) {
        Write-NkErr "端口号超出有效范围（1-65535）：$($parsed.Port)"
        return
    }

    $acceptNewSupported = Test-SshAcceptNewSupported
    $sshDest = "{0}@{1}" -f $parsed.User, $parsed.Host
    Write-Host ""
    Write-NkInfo ("准备推送公钥 [{0}] 到 {1} (端口 {2})" -f $pubFile.Name, $sshDest, $parsed.Port)
    Write-NkInfo "若小鸡尚未免密，请在下方输入一次当前登录密码（输入时屏幕不回显）："

    # 3. 通过纯 Base64 指令推送，零引号转义问题；不重定向 stdout，保证 Windows OpenSSH 交互输入与回显完全正常
    $b64Payload = Build-RemotePushPayload -PubLine $pubLine -KeyBlob $keyBlob
    $pushArgs = @("-p", "$($parsed.Port)", "-o", "GSSAPIAuthentication=no")
    if ($acceptNewSupported) {
        # 首次连接新主机/新端口时自动信任并写入 known_hosts，免去卡在 yes/no 确认；若已知主机指纹变更仍会安全拦截
        $pushArgs += @("-o", "StrictHostKeyChecking=accept-new")
    }
    $pushArgs += @($sshDest, "printf %s $b64Payload | base64 -d | sh")
    & ssh @pushArgs
    $pushExit = $LASTEXITCODE

    if ($pushExit -eq 42) {
        Write-NkOk "小鸡里已存在这把公钥，已自动校验并校准 .ssh 权限（700/600）！"
    } elseif ($pushExit -eq 41) {
        Write-NkOk "公钥已成功推送到小鸡 ~/.ssh/authorized_keys 并校准权限（700/600）！"
    } else {
        Write-NkErr "SSH 连接或写入公钥失败（退出码: $pushExit）。请检查 IP、端口、用户名及密码。"
        return
    }

    # 4. 自动验证免密密钥登录是否生效（关闭 GSSAPI + 仅试本密钥 + 12 秒硬超时，绝不卡死）
    Write-NkInfo "正在自动验证密钥免密登录（最长等待 12 秒）..."
    $verifyRes = Test-SshKeyLogin -SshDest $sshDest -Port $parsed.Port -PrivPath $privPath -HasPriv $hasPriv -AcceptNewSupported $acceptNewSupported -TimeoutMs 12000

    if ($verifyRes.Success) {
        Write-NkOk "验证通过！以后直接执行以下命令即可免密登录小鸡："
        if ($parsed.Port -eq 22) {
            Write-Host ("  ssh {0}" -f $sshDest) -ForegroundColor Green
        } else {
            Write-Host ("  ssh -p {0} {1}" -f $parsed.Port, $sshDest) -ForegroundColor Green
        }
    } elseif ($verifyRes.TimedOut) {
        Write-NkWarn $verifyRes.StdErr
        Write-NkInfo "公钥已写入小鸡，可能是小鸡防火墙限速或网络波动导致第二次连接变慢，可稍后手动测试登录。"
    } else {
        Write-NkWarn "公钥已写入，但免密测试暂未通过（常见原因：小鸡当前关闭了密钥登录 PubkeyAuthentication，或本地私钥设置了口令）。"
        if (-not [string]::IsNullOrWhiteSpace($verifyRes.StdErr)) {
            $firstErrLine = ($verifyRes.StdErr -split "`r?`n" | Where-Object { $_.Trim() -ne "" } | Select-Object -First 1)
            Write-NkInfo "SSH 返回详情：$firstErrLine"
        }
        Write-NkInfo "可在小鸡中运行 nookey，先选 [3] 开启密钥登录再测试。"
    }

    # 5. 一键联动进入小鸡的 nookey 可视化菜单
    Write-Host ""
    $openMenu = Read-Host "是否立即连上小鸡并打开 nookey 菜单（未安装会自动安装）？[Y/n]"
    if ([string]::IsNullOrWhiteSpace($openMenu) -or $openMenu.Trim().ToUpper() -in @("Y", "YES")) {
        $menuArgs = @("-t", "-p", "$($parsed.Port)", "-o", "GSSAPIAuthentication=no")
        if ($acceptNewSupported) {
            $menuArgs += @("-o", "StrictHostKeyChecking=accept-new")
        }
        if ($hasPriv) {
            $menuArgs += @("-i", $privPath)
        }
        $nookeyBootstrap = "if command -v nookey >/dev/null 2>&1; then nookey; else wget -qO /tmp/nookey.sh https://raw.githubusercontent.com/YuanquYuefu/Nookey/main/nookey.sh && bash /tmp/nookey.sh; fi"
        $menuArgs += @($sshDest, $nookeyBootstrap)
        & ssh @menuArgs
    }
}

# 允许直接 `irm ... | iex` 运行，也允许本地 `./win-push.ps1 root@1.2.3.4 -p 10000` 传参运行
if ($args.Count -gt 0) {
    Invoke-NookeyPush -Target ($args -join ' ')
} else {
    Invoke-NookeyPush
}
