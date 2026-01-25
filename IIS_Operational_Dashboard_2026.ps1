# =================================================================
# 腳本名稱：IIS_Operational_Dashboard_2026.ps1
# 功能：監控 IIS 服務、AppPool、網頁連線、硬體空間、安全登入並產出報告
# =================================================================

# 0. 報告路徑與環境設定
$ReportFolder = "C:\IIS_Reports"
$KeepDays = 30  # 報告保留天數
if (!(Test-Path $ReportFolder)) { New-Item -ItemType Directory -Path $ReportFolder }
$ReportPath = Join-Path $ReportFolder "IIS_Status_$(Get-Date -Format 'yyyyMMdd_HHmm').txt"

# 開始錄製螢幕輸出到文字檔
Start-Transcript -Path $ReportPath -Append -Force

try {
    Import-Module WebAdministration -ErrorAction SilentlyContinue

    # 1. 系統與時間資訊
    $OS = Get-CimInstance Win32_OperatingSystem
    $Uptime = (Get-Date) - $OS.LastBootUpTime

    Write-Host "`n==================================================" -ForegroundColor Cyan
    Write-Host "      IIS 網頁主機營運儀表板 (2026版) - $(Get-Date)" -ForegroundColor Cyan
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host "主機名稱: $($env:COMPUTERNAME)"
    Write-Host "運作時間: $($Uptime.Days) 天 $($Uptime.Hours) 小時"
    Write-Host "報告位置: $ReportPath"
    Write-Host "=================================================="

    # 2. 磁碟空間 (監控 IIS Log 空間)
    Write-Host "`n[1. 磁碟空間狀態]" -ForegroundColor Yellow
    Get-Volume | Where-Object { $_.DriveLetter -ne $null } | ForEach-Object {
        $PercentFree = [Math]::Round(($_.SizeRemaining / $_.Size) * 100, 1)
        $Color = if ($PercentFree -lt 15) { "Red" } else { "Green" }
        Write-Host "磁碟 $($_.DriveLetter): 剩餘 $PercentFree% ($([Math]::Round($_.SizeRemaining/1GB, 2)) GB)" -ForegroundColor $Color
    }

    # 3. IIS 核心服務狀態
    Write-Host "`n[2. IIS 核心服務監測]" -ForegroundColor Yellow
    $IISServices = @("W3SVC", "WAS", "IISADMIN")
    foreach ($SvcName in $IISServices) {
        $Svc = Get-Service -Name $SvcName -ErrorAction SilentlyContinue
        if ($Svc) {
            $SvcColor = if ($Svc.Status -eq "Running") { "Green" } else { "Red" }
            Write-Host "[$SvcName] $($Svc.DisplayName): $($Svc.Status)" -ForegroundColor $SvcColor
        }
    }

    # 4. 應用程式集區 (App Pool) 狀態
    Write-Host "`n[3. 應用程式集區 (AppPool) 狀態]" -ForegroundColor Yellow
    if (Get-Module WebAdministration) {
        Get-ChildItem "IIS:\AppPools" | ForEach-Object {
            $PoolStatus = $_.state
            $PoolColor = if ($PoolStatus -eq "Started") { "Green" } else { "Red" }
            Write-Host "集區: $($_.Name) -> $PoolStatus" -ForegroundColor $PoolColor
        }
    }

    # 5. 網站 HTTP 本地連線測試
    Write-Host "`n[4. 網站連線測試 (HTTP 200)]" -ForegroundColor Yellow

    # For HTTPS local test, bypass certificate validation. This is a session-wide setting.
    [System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
    # Ensure TLS 1.2 is supported for the web requests.
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 -bor [System.Net.SecurityProtocolType]::Tls11 -bor [System.Net.SecurityProtocolType]::Tls
    } catch {
        Write-Host "警告: 無法設定 TLS 1.2 通訊協定。可能影響 HTTPS 網站測試。" -ForegroundColor Yellow
    }

    $Sites = Get-ChildItem "IIS:\Sites"
    foreach ($Site in $Sites) {
        if ($Site.State -ne "Started") {
            Write-Host "網站: $($Site.name) -> 已停止，跳過測試。" -ForegroundColor Gray
            continue
        }

        if ($Site.bindings.Collection.Count -eq 0) {
            Write-Host "網站: $($Site.name) -> 無任何繫結，跳過測試。" -ForegroundColor DarkYellow
            continue
        }

        foreach ($Binding in $Site.bindings.Collection) {
            $Protocol = $Binding.protocol
            if ($Protocol -ne "http" -and $Protocol -ne "https") {
                continue # Skip non-http/s bindings
            }

            $BindingInfo = $Binding.bindingInformation.Trim()

            # Parse binding information: IP:Port:Hostname
            $lastColon = $BindingInfo.LastIndexOf(':')
            if ($lastColon -le 0) {
                Write-Host "網站: $($Site.name) -> 無法解析繫結 '$($BindingInfo)'。" -ForegroundColor DarkYellow
                continue
            }

            $hostname = $BindingInfo.Substring($lastColon + 1)
            $ipAndPort = $BindingInfo.Substring(0, $lastColon)

            $lastColon2 = $ipAndPort.LastIndexOf(':')
            if ($lastColon2 -le 0) {
                 Write-Host "網站: $($Site.name) -> 無法解析繫結 '$($BindingInfo)'。" -ForegroundColor DarkYellow
                 continue
            }
            $port = $ipAndPort.Substring($lastColon2 + 1)
            $ip = $ipAndPort.Substring(0, $lastColon2)

            if (-not ($port -match '^\d+$')) {
                Write-Host "網站: $($Site.name) -> 繫結 '$($BindingInfo)' 中的通訊埠 '$port' 無效。" -ForegroundColor DarkYellow
                continue
            }

            $TestUrl = "$($Protocol)://localhost:$($port)"

            $WebRequestParams = @{
                Uri = $TestUrl
                Method = 'HEAD'
                TimeoutSec = 5
                ErrorAction = 'Stop'
                UseBasicParsing = $true
            }

            if (-not [string]::IsNullOrWhiteSpace($hostname)) {
                $WebRequestParams.Headers = @{ Host = $hostname }
            }

            try {
                $Resp = Invoke-WebRequest @WebRequestParams
                Write-Host "網站: $($Site.name) ($($Binding.bindingInformation)) -> 正常 ($($Resp.StatusCode))" -ForegroundColor Green
            } catch {
                Write-Host "網站: $($Site.name) ($($Binding.bindingInformation)) -> 連線失敗! ($($_.Exception.Message.Trim()))" -ForegroundColor Red
            }
        }
    }

    # 6. 安全性檢查 (過去 24 小時登入失敗次數)
    Write-Host "`n[5. 安全性監控]" -ForegroundColor Yellow
    $FailedLogins = Get-WinEvent -FilterHashtable @{LogName='Security';ID=4625;StartTime=(Get-Date).AddDays(-1)} -ErrorAction SilentlyContinue
    if ($FailedLogins) {
        Write-Host "過去 24 小時登入失敗: $($FailedLogins.Count) 次" -ForegroundColor Red
    } else {
        Write-Host "過去 24 小時無異常登入。" -ForegroundColor Green
    }

} finally {
    Write-Host "`n==================================================" -ForegroundColor Cyan
    Write-Host "儀表板更新完畢。" -ForegroundColor Cyan

    # 停止錄製
    Stop-Transcript

    # 7. 選用功能：自動刪除過期報告 (保持磁碟整潔)
    Get-ChildItem $ReportFolder -Filter "*.txt" | Where-Object { $_.CreationTime -lt (Get-Date).AddDays(-$KeepDays) } | Remove-Item -Force
}