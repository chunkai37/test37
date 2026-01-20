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
    if (Get-Module WebAdministration) {
        $Sites = Get-ChildItem "IIS:\Sites"
        foreach ($Site in $Sites) {
            # Regex to safely parse IIS binding information, including IPv6 addresses
            $BindingRegex = "^([^:]+|\[[^\]]+\]):(\d+):(.*)$"

            foreach ($Binding in $Site.bindings.Collection) {
                $Protocol = $Binding.protocol

                if ($Binding.bindingInformation -notmatch $BindingRegex) {
                    Write-Host "網站: $($Site.name) -> 無法解析繫結: $($Binding.bindingInformation)" -ForegroundColor Magenta
                    continue
                }

                $Port = $matches[2]
                $HostName = $matches[3]

                # Always test against localhost to avoid DNS issues
                $Url = "$($Protocol)://localhost:$($Port)"

                $WebRequestParams = @{
                    Uri           = $Url
                    Method        = "Head"
                    TimeoutSec    = 5
                    ErrorAction   = "Stop"
                    UseBasicParsing = $true
                }

                if ($Protocol -eq "https") {
                    # For local HTTPS tests, we can skip certificate validation
                    $WebRequestParams.Add("SkipCertificateCheck", $true)
                }

                # If a hostname is specified in the binding, use it as the 'Host' header
                # This ensures IIS routes the request to the correct site
                if (-not ([string]::IsNullOrWhiteSpace($HostName))) {
                    $WebRequestParams.Add("Headers", @{ Host = $HostName })
                }

                try {
                    $Resp = Invoke-WebRequest @WebRequestParams
                    $TestDescription = if ($WebRequestParams.Headers) { "$($Url) (Host: $($WebRequestParams.Headers.Host))" } else { $Url }
                    Write-Host "網站: $($Site.name) ($($TestDescription)) -> 連線成功 ($($Resp.StatusCode))" -ForegroundColor Green
                } catch {
                    $TestDescription = if ($WebRequestParams.Headers) { "$($Url) (Host: $($WebRequestParams.Headers.Host))" } else { $Url }
                    Write-Host "網站: $($Site.name) ($($TestDescription)) -> 連線失敗或錯誤: $($_.Exception.Message)" -ForegroundColor Red
                }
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