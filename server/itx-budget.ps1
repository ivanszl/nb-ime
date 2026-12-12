# Windows PowerShell 5.1. Only the two known winrig -File entry points.
param([switch]$Library)
$ErrorActionPreference = 'Stop'
$entryPoints = @('C:\dev\clawchat\scripts\dev\winrig\rig-test.ps1',
                 'C:\dev\winrig-tipgate\rig-test.ps1')

function Test-RigEntry([string]$Line, [string[]]$Paths) {
    if ($Line -notmatch '^\s*(?:"[^"]*powershell(?:\.exe)?"|\S*powershell(?:\.exe)?)\s+(?:(?:-NoProfile|-NonInteractive|-NoLogo|-ExecutionPolicy\s+\w+)\s+)*-File\s+(?:"([^"]+)"|(\S+))(?:\s|$)') { return $false }
    $file = "$($Matches[1])$($Matches[2])".Replace('/','\')
    return $Paths -contains $file
}

function Set-RigBudget([string[]]$Paths) {
    $roots = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.ProcessId -ne $PID -and (Test-RigEntry $_.CommandLine $Paths) })
    if (!$roots.Count) { return }
    # Restrict parents first. Children created after this point inherit the affinity.
    $seen = @{}
    function Limit-Worker($Info) {
        $worker = $null
        try {
            $worker = Get-Process -Id $Info.ProcessId -ErrorAction Stop
            if ([math]::Abs(($worker.StartTime - $Info.CreationDate).TotalMilliseconds) -gt 1) { return }
            $old = $worker.ProcessorAffinity.ToInt64()
            $new = $old -band 0x0ff
            if (!$new) { return }
            if ($new -ne $old) {
                $worker.ProcessorAffinity = [IntPtr]$new
                $worker.Refresh()
                if ($worker.ProcessorAffinity.ToInt64() -ne $new) { throw 'affinity mismatch' }
            }
            $seen[[int]$Info.ProcessId] = $Info.CreationDate
        } catch [Microsoft.PowerShell.Commands.ProcessCommandException] {
            # A short-lived worker already exited.
        } finally { if ($worker) { $worker.Dispose() } }
    }
    foreach ($root in $roots) { Limit-Worker $root }
    $workers = Get-CimInstance Win32_Process -Property Name,ProcessId,ParentProcessId,CreationDate |
        Where-Object { $_.Name -in @('cmd.exe','powershell.exe','dart.exe','dartvm.exe','dartaotruntime.exe','flutter_tester.exe') } |
        Sort-Object CreationDate
    foreach ($child in $workers) {
        $parent = $seen[[int]$child.ParentProcessId]
        if ($parent -and $parent -le $child.CreationDate) { Limit-Worker $child }
    }
    return $seen.Count
}

if ($Library) { return }
if ($env:COMPUTERNAME -ne 'ITX-1' -or [Environment]::ProcessorCount -ne 12) { throw 'Check ITX topology' }
$last = ''
while ($true) {
    try {
        # Avoid scanning the command lines of other processes on every timer tick.
        $hostsNow = (Get-Process -Name powershell | Sort-Object Id | ForEach-Object { $_.Id }) -join ','
        if ($hostsNow -ne $last) {
            $count = Set-RigBudget $entryPoints
            $last = $hostsNow
            if ($count) {
                Set-Content -LiteralPath "$PSScriptRoot\last-run.txt" -Value "$(Get-Date -Format o) workers=$count mask=0xff"
            }
        }
    } catch {
        $last = ''
        Set-Content -LiteralPath "$PSScriptRoot\last-error.txt" -Value "$(Get-Date -Format o) $($_.Exception.Message)"
        Start-Sleep -Seconds 5
    }
    Start-Sleep -Seconds 2
}
