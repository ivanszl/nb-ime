# Install or remove this user-scoped helper without modifying the rig or voice service tasks.
param([switch]$Remove)
$ErrorActionPreference = 'Stop'
$name = 'NBVoiceRigBudget'
$dir = Join-Path $env:LOCALAPPDATA 'NBVoiceBudget'
$script = Join-Path $dir 'itx-budget.ps1'
$ps = "$PSHOME\powershell.exe"
$arguments = "-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File ""$script"""
$existing = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
if ($Remove) {
    if (!$existing) { return }
    if ($existing.Actions.Count -ne 1 -or $existing.Actions[0].Arguments -ne $arguments) { throw 'Unrecognized task' }
    Stop-ScheduledTask -TaskName $name
    Unregister-ScheduledTask -TaskName $name -Confirm:$false
    return
}
if ($existing -or (Test-Path $script)) { throw 'Already installed or file exists; refusing overwrite' }
if ($env:COMPUTERNAME -ne 'ITX-1' -or [Environment]::ProcessorCount -ne 12) { throw 'Check ITX topology' }
$who = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$action = New-ScheduledTaskAction -Execute $ps -Argument $arguments
$principal = New-ScheduledTaskPrincipal -UserId $who -LogonType S4U -RunLevel Limited
$trigger = New-ScheduledTaskTrigger -AtStartup
$options = New-ScheduledTaskSettingsSet -Priority 7 -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Copy-Item -LiteralPath "$PSScriptRoot\itx-budget.ps1" -Destination $script
$registered = $false
try {
    Register-ScheduledTask -TaskName $name -Action $action -Principal $principal -Trigger $trigger -Settings $options | Out-Null
    $registered = $true
    Start-ScheduledTask -TaskName $name
    Start-Sleep -Seconds 6
    $task = Get-ScheduledTask -TaskName $name
    if ($task.State -ne 'Running' -or (Test-Path "$dir\last-error.txt")) { throw 'Startup failed' }
    $task | Select-Object TaskName,State
    Get-FileHash $script
} catch {
    if ($registered) {
        Stop-ScheduledTask -TaskName $name
        Unregister-ScheduledTask -TaskName $name -Confirm:$false
    }
    Move-Item -LiteralPath $script -Destination "$script.failed-$(Get-Date -Format yyyyMMddHHmmss)"
    throw
}
