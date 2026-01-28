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

    # 5. 網站 HTTP/HTTPS 本地連線測試
    Write-Host "`n[4. 網站連線測試 (HTTP/HTTPS 200)]" -ForegroundColor Yellow

    # 繞過本機 SSL 憑證驗證，適用於使用自簽憑證的 HTTPS 站台
    [System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }

    # 使用 .NET 組件直接存取 IIS 設定，更為穩定
    try {
        Add-Type -AssemblyName Microsoft.Web.Administration
        $serverManager = New-Object Microsoft.Web.Administration.ServerManager

        foreach ($site in $serverManager.Sites) {
            if ($site.Bindings.Count -eq 0) {
                Write-Host "網站: $($site.Name) -> 無任何繫結，跳過測試。" -ForegroundColor Yellow
                continue
            }

            foreach ($binding in $site.Bindings) {
                $protocol = $binding.Protocol.ToLower()

                # 只測試 HTTP 和 HTTPS 協定
                if ($protocol -ne 'http' -and $protocol -ne 'https') {
                    continue
                }

                $port = $binding.EndPoint.Port
                $hostHeader = $binding.Host

                # 建立要在本機測試的 URL
                $url = "$($protocol)://localhost:$($port)"

                # 準備 Invoke-WebRequest 的參數
                $params = @{
                    Uri           = $url
                    Method        = 'Head'
                    TimeoutSec    = 5
                    ErrorAction   = 'Stop'
                    UseBasicParsing = $true # 避免依賴 IE 引擎
                }

                # 如果有設定主機名稱 (Host Header)，則加入到請求標頭中
                if (![string]::IsNullOrWhiteSpace($hostHeader)) {
                    $params.Headers = @{ Host = $hostHeader }
                }

                # 用於顯示的繫結資訊
                $bindingDisplay = "$($protocol)://$(if ([string]::IsNullOrWhiteSpace($hostHeader)) {'*'} else {$hostHeader}):$port"

                try {
                    $response = Invoke-WebRequest @params
                    Write-Host "網站: $($site.Name) ($($bindingDisplay)) -> 連線正常 ($($response.StatusCode))" -ForegroundColor Green
                } catch {
                    Write-Host "網站: $($site.Name) ($($bindingDisplay)) -> 連線失敗! 錯誤: $($_.Exception.Message)" -ForegroundColor Red
                }
            }
        }
    } catch {
        Write-Host "無法載入 IIS 管理模組 (Microsoft.Web.Administration)，跳過網站連線測試。 錯誤: $($_.Exception.Message)" -ForegroundColor Red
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