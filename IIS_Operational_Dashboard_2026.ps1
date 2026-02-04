# =================================================================
# 腳本名稱：IIS_Operational_Dashboard_2026.ps1
# 功能：監控 IIS 服務、AppPool、網頁連線、硬體空間、安全登入並產出報告
# =================================================================

# 載入必要組件
Add-Type -AssemblyName 'Microsoft.Web.Administration'

# 0. 報告路徑與環境設定
$ReportFolder = 'C:\IIS_Reports'
$KeepDays = 30  # 報告保留天數
if (!(Test-Path $ReportFolder)) { New-Item -ItemType Directory -Path $ReportFolder }
$ReportPath = Join-Path $ReportFolder "IIS_Status_$(Get-Date -Format 'yyyyMMdd_HHmm').txt"

# 忽略 HTTPS 憑證錯誤 (用於本地測試)
[System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }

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
        $Color = if ($PercentFree -lt 15) { 'Red' } else { 'Green' }
        Write-Host "磁碟 $($_.DriveLetter): 剩餘 $PercentFree% ($([Math]::Round($_.SizeRemaining/1GB, 2)) GB)" -ForegroundColor $Color
    }

    # 3. IIS 核心服務狀態
    Write-Host "`n[2. IIS 核心服務監測]" -ForegroundColor Yellow
    $IISServices = @('W3SVC', 'WAS', 'IISADMIN')
    foreach ($SvcName in $IISServices) {
        $Svc = Get-Service -Name $SvcName -ErrorAction SilentlyContinue
        if ($Svc) {
            $SvcColor = if ($Svc.Status -eq 'Running') { 'Green' } else { 'Red' }
            Write-Host "[$SvcName] $($Svc.DisplayName): $($Svc.Status)" -ForegroundColor $SvcColor
        }
    }

    # 4. 應用程式集區 (App Pool) 狀態
    Write-Host "`n[3. 應用程式集區 (AppPool) 狀態]" -ForegroundColor Yellow
    $ServerManager = New-Object Microsoft.Web.Administration.ServerManager
    foreach ($Pool in $ServerManager.ApplicationPools) {
        $PoolStatus = $Pool.State
        $PoolColor = if ($PoolStatus -eq 'Started') { 'Green' } else { 'Red' }
        Write-Host "集區: $($Pool.Name) -> $PoolStatus" -ForegroundColor $PoolColor
    }

    # 5. 網站 HTTP 本地連線測試 (使用 ServerManager 進行更精確的檢查)
    Write-Host "`n[4. 網站連線測試 (HTTP 200)]" -ForegroundColor Yellow
    foreach ($Site in $ServerManager.Sites) {
        Write-Host "網站: $($Site.Name)" -NoNewline
        $Success = $false
        $LastErrorMessage = ''

        foreach ($Binding in $Site.Bindings) {
            $Protocol = $Binding.Protocol
            $Port = $Binding.EndPoint.Port
            $HostHeader = $Binding.Host

            # 建立本地測試 URL，強制連向 localhost 但帶入正確的 Host Header
            $TestUrl = "$($Protocol)://localhost:$Port"

            $WebRequestParams = @{
                Uri = $TestUrl
                Method = 'Head'
                TimeoutSec = 3
                UseBasicParsing = $true
            }
            if ($HostHeader) {
                $WebRequestParams.Headers = @{ 'Host' = $HostHeader }
            }

            try {
                $Resp = Invoke-WebRequest @WebRequestParams -ErrorAction Stop
                Write-Host " -> [$Protocol/Port:$Port] 正常 ($($Resp.StatusCode))" -ForegroundColor Green
                $Success = $true
                break # 只要一個 Binding 成功就視為網站正常
            } catch {
                $LastErrorMessage = $_.Exception.Message
                continue
            }
        }

        if (-not $Success) {
            Write-Host " -> 失敗！($LastErrorMessage)" -ForegroundColor Red
        }
    }

    # 6. 安全性檢查 (過去 24 小時登入失敗次數)
    Write-Host "`n[5. 安全性監控]" -ForegroundColor Yellow
    $EventParams = @{
        LogName = 'Security'
        ID = 4625
        StartTime = (Get-Date).AddDays(-1)
    }
    $FailedLogins = Get-WinEvent -FilterHashtable $EventParams -ErrorAction SilentlyContinue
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

    # 7. 自動刪除過期報告 (保持磁碟整潔)
    if (Test-Path $ReportFolder) {
        Get-ChildItem $ReportFolder -Filter '*.txt' | Where-Object { $_.CreationTime -lt (Get-Date).AddDays(-$KeepDays) } | Remove-Item -Force
    }
}
