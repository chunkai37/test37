# =================================================================
# 腳本名稱：IIS_Operational_Dashboard_2026.ps1
# 功能：監控 IIS 服務、AppPool、網頁連線、硬體空間、安全登入並產出報告
# =================================================================

# 0. 報告路徑與環境設定
$ReportFolder = 'C:\IIS_Reports'
$KeepDays = 30  # 報告保留天數
if (!(Test-Path $ReportFolder)) {
    $NewItemParams = @{
        ItemType = 'Directory'
        Path = $ReportFolder
    }
    New-Item @NewItemParams
}
$DateSuffix = Get-Date -Format 'yyyyMMdd_HHmm'
$ReportPath = Join-Path $ReportFolder "IIS_Status_$DateSuffix.txt"

# 開始錄製螢幕輸出到文字檔
$TranscriptParams = @{
    Path = $ReportPath
    Append = $true
    Force = $true
}
Start-Transcript @TranscriptParams

try {
    $ImportModuleParams = @{
        Name = 'WebAdministration'
        ErrorAction = 'SilentlyContinue'
    }
    Import-Module @ImportModuleParams

    $AddTypeParams = @{
        AssemblyName = 'Microsoft.Web.Administration'
        ErrorAction = 'SilentlyContinue'
    }
    Add-Type @AddTypeParams

    # 1. 系統與時間資訊
    $OS = Get-CimInstance Win32_OperatingSystem
    $Uptime = (Get-Date) - $OS.LastBootUpTime

    Write-Host "`n==================================================" -ForegroundColor 'Cyan'
    Write-Host "      IIS 網頁主機營運儀表板 (2026版) - $(Get-Date)" -ForegroundColor 'Cyan'
    Write-Host "==================================================" -ForegroundColor 'Cyan'
    Write-Host "主機名稱: $($env:COMPUTERNAME)"
    Write-Host "運作時間: $($Uptime.Days) 天 $($Uptime.Hours) 小時"
    Write-Host "報告位置: $ReportPath"
    Write-Host "=================================================="

    # 2. 磁碟空間 (監控 IIS Log 空間)
    Write-Host "`n[1. 磁碟空間狀態]" -ForegroundColor 'Yellow'
    Get-Volume | Where-Object { $_.DriveLetter -ne $null } | ForEach-Object {
        $PercentFree = [Math]::Round(($_.SizeRemaining / $_.Size) * 100, 1)
        $Color = if ($PercentFree -lt 15) { 'Red' } else { 'Green' }
        Write-Host "磁碟 $($_.DriveLetter): 剩餘 $PercentFree% ($([Math]::Round($_.SizeRemaining/1GB, 2)) GB)" -ForegroundColor $Color
    }

    # 3. IIS 核心服務狀態
    Write-Host "`n[2. IIS 核心服務監測]" -ForegroundColor 'Yellow'
    $IISServices = @('W3SVC', 'WAS', 'IISADMIN')
    foreach ($SvcName in $IISServices) {
        $GetServiceParams = @{
            Name = $SvcName
            ErrorAction = 'SilentlyContinue'
        }
        $Svc = Get-Service @GetServiceParams
        if ($Svc) {
            $SvcColor = if ($Svc.Status -eq 'Running') { 'Green' } else { 'Red' }
            Write-Host "[$SvcName] $($Svc.DisplayName): $($Svc.Status)" -ForegroundColor $SvcColor
        }
    }

    # 4. 應用程式集區 (App Pool) 狀態
    Write-Host "`n[3. 應用程式集區 (AppPool) 狀態]" -ForegroundColor 'Yellow'
    if (Test-Path 'IIS:\AppPools') {
        Get-ChildItem 'IIS:\AppPools' | ForEach-Object {
            $PoolStatus = $_.state
            $PoolColor = if ($PoolStatus -eq 'Started') { 'Green' } else { 'Red' }
            Write-Host "集區: $($_.Name) -> $PoolStatus" -ForegroundColor $PoolColor
        }
    }

    # 5. 網站 HTTP 本地連線測試
    Write-Host "`n[4. 網站連線測試 (HTTP 200)]" -ForegroundColor 'Yellow'

    # 繞過本地 HTTPS 憑證驗證 (針對自我簽署憑證或本地測試)
    [System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }

    $ServerManager = New-Object Microsoft.Web.Administration.ServerManager
    foreach ($Site in $ServerManager.Sites) {
        if ($Site.State -ne 'Started') {
            Write-Host "網站: $($Site.Name) -> 已停止 (跳過測試)" -ForegroundColor 'Yellow'
            continue
        }

        foreach ($Binding in $Site.Bindings) {
            $Protocol = $Binding.Protocol
            $Port = $Binding.EndPoint.Port
            $HostHeader = $Binding.Host

            # 只有 HTTP 和 HTTPS 才進行測試
            if ($Protocol -notmatch 'http') { continue }

            $Url = "$Protocol://localhost:$Port"

            $RequestParams = @{
                Uri = $Url
                Method = 'Head'
                TimeoutSec = 3
                ErrorAction = 'Stop'
                UseBasicParsing = $true
            }

            if ($HostHeader) {
                $RequestParams.Headers = @{ 'Host' = $HostHeader }
            }

            try {
                $Resp = Invoke-WebRequest @RequestParams
                $SiteDisplayName = if ($HostHeader) { "$($Site.Name) ($HostHeader)" } else { $Site.Name }
                Write-Host "網站: $SiteDisplayName [$Protocol://localhost:$Port] -> 正常 ($($Resp.StatusCode))" -ForegroundColor 'Green'
            } catch {
                $ErrorMsg = if ($_.Exception) { $_.Exception.Message } else { $_.ToString() }
                $SiteDisplayName = if ($HostHeader) { "$($Site.Name) ($HostHeader)" } else { $Site.Name }
                Write-Host "網站: $SiteDisplayName [$Protocol://localhost:$Port] -> 連線失敗！原因: $ErrorMsg" -ForegroundColor 'Red'
            }
        }
    }
    $ServerManager.Dispose()

    # 6. 安全性檢查 (過去 24 小時登入失敗次數)
    Write-Host "`n[5. 安全性監控]" -ForegroundColor 'Yellow'
    $FilterHashtable = @{
        LogName = 'Security'
        ID = 4625
        StartTime = (Get-Date).AddDays(-1)
    }
    $GetWinEventParams = @{
        FilterHashtable = $FilterHashtable
        ErrorAction = 'SilentlyContinue'
    }
    $FailedLogins = Get-WinEvent @GetWinEventParams
    if ($FailedLogins) {
        Write-Host "過去 24 小時登入失敗: $($FailedLogins.Count) 次" -ForegroundColor 'Red'
    } else {
        Write-Host "過去 24 小時無異常登入。" -ForegroundColor 'Green'
    }

} finally {
    Write-Host "`n==================================================" -ForegroundColor 'Cyan'
    Write-Host "儀表板更新完畢。" -ForegroundColor 'Cyan'

    # 停止錄製
    Stop-Transcript

    # 7. 選用功能：自動刪除過期報告 (保持磁碟整潔)
    $LimitDate = (Get-Date).AddDays(-$KeepDays)
    $GetChildItemParams = @{
        Path = $ReportFolder
        Filter = '*.txt'
    }
    Get-ChildItem @GetChildItemParams | Where-Object { $_.CreationTime -lt $LimitDate } | Remove-Item -Force
}
