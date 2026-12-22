# Current user only. No network listener, network changes or system service.
param([switch]$Uninstall)
$ErrorActionPreference = "Stop"
$dir = Join-Path $env:LOCALAPPDATA 'NBIME-Selection'
$exe = Join-Path $dir 'NBSelection.exe'
$startup = [Environment]::GetFolderPath('Startup')
$link = Join-Path $startup 'NBIME Selection.lnk'
$wsh = New-Object -ComObject WScript.Shell
function Get-SelectionServer {
    Get-CimInstance Win32_Process -Filter "Name='NBSelection.exe'" |
        Where-Object { $_.ExecutablePath -eq $exe -and $_.CommandLine -match ' --serve$' }
}
if ($Uninstall) {
    if (Test-Path -LiteralPath $link) {
        if ($wsh.CreateShortcut($link).TargetPath -ne $exe) { throw "Unexpected startup link" }
        Remove-Item -LiteralPath $link
    }
    Get-SelectionServer | ForEach-Object { Stop-Process -Id $_.ProcessId }
    Start-Sleep -Milliseconds 500
    if (Test-Path -LiteralPath $exe) { Remove-Item -LiteralPath $exe }
    if ((Test-Path $dir) -and !(Get-ChildItem -Force $dir)) { Remove-Item -LiteralPath $dir }
    Write-Output "NBSelection removed"
    return
}
if ((Test-Path $dir) -or (Test-Path $link)) { throw "Existing installation: no files changed" }
$source = Join-Path $PSScriptRoot 'NBSelection.exe'
if (!(Test-Path $source)) {
    Push-Location $PSScriptRoot
    try { & .\build.ps1 } finally { Pop-Location }
}
$task = 'NBIME-selection-launch-' + [guid]::NewGuid().ToString('N')
New-Item -ItemType Directory -Path $dir | Out-Null
try {
    Copy-Item -LiteralPath $source -Destination $exe
    if ((Get-FileHash $source).Hash -ne (Get-FileHash $exe).Hash) { throw "Copy failed" }
    $action = New-ScheduledTaskAction -Execute $exe -Argument '--serve'
    $who = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $principal = New-ScheduledTaskPrincipal -UserId $who -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $task -Action $action -Principal $principal | Out-Null
    try { Start-ScheduledTask -TaskName $task; Start-Sleep -Seconds 2 }
    finally { Unregister-ScheduledTask -TaskName $task -Confirm:$false }
    $server = @(Get-SelectionServer)
    if ($server.Count -ne 1 -or $server[0].SessionId -le 0) { throw "No interactive server" }
    $shortcut = $wsh.CreateShortcut($link)
    $shortcut.TargetPath = $exe
    $shortcut.WorkingDirectory = $dir
    $shortcut.Arguments = '--serve'
    $shortcut.Save()
    if ($wsh.CreateShortcut($link).TargetPath -ne $exe) { throw "Startup link failed" }
    Write-Output ("NBSelection " + $env:COMPUTERNAME + " PID " + $server[0].ProcessId + " session " + $server[0].SessionId)
} catch {
    Get-SelectionServer | ForEach-Object { Stop-Process -Id $_.ProcessId }
    if (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link }
    if (Test-Path -LiteralPath $exe) { Remove-Item -LiteralPath $exe }
    if (!(Get-ChildItem -Force $dir)) { Remove-Item -LiteralPath $dir }
    throw
}
