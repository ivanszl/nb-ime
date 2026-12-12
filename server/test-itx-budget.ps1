$ErrorActionPreference='Stop'
. "$PSScriptRoot\itx-budget.ps1" -Library
$checks=0
function Check($v,$name) { if (!$v) {throw $name}; $script:checks++ }
foreach ($path in $entryPoints) {
    Check (Test-RigEntry "powershell -NoProfile -ExecutionPolicy Bypass -File $path -Scope fast" $entryPoints) 'entry'
    Check (Test-RigEntry ('"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" -File "'+$path+'"') $entryPoints) 'quoted'
    foreach ($line in @("powershell -Command echo -File $path","powershell -File $path.bak","powershell -File C:\else\rig-test.ps1 -File $path","powershell -File $path-other")) {
        Check (!(Test-RigEntry $line $entryPoints)) 'false match'
    }
}
Check ([Environment]::ProcessorCount -eq 12) 'topology'
"checks=$checks"

# Exercise a real process tree in an isolated directory. No Flutter invocation.
$fixture = Join-Path $env:TEMP ("nb-budget-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $fixture | Out-Null
$runner = Join-Path $fixture 'rig-test.ps1'
@'
$child = Start-Process -FilePath "$PSHOME\powershell.exe" -ArgumentList '-NoProfile -Command Start-Sleep 12' -PassThru
$child.Id | Set-Content "$PSScriptRoot\child"
$child.WaitForExit()
'@ | Set-Content $runner
$root = Start-Process -FilePath "$PSHOME\powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy RemoteSigned -File ""$runner""" -PassThru
try {
    $deadline = (Get-Date).AddSeconds(7)
    while (!(Test-Path "$fixture\child") -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
    $childId = [int](Get-Content "$fixture\child")
    $before = (Get-Process -Id $PID).ProcessorAffinity.ToInt64()
    $other = @(Get-Process -Name start_server,llama-server | ForEach-Object { "$($_.Id)/$($_.ProcessorAffinity)" })
    Check ((Set-RigBudget $entryPoints) -eq $null) 'unrelated fixture'
    Check ((Get-Process -Id $root.Id).ProcessorAffinity.ToInt64() -eq 4095) 'original mask'
    Check ((Set-RigBudget @($runner)) -eq 2) 'worker count'
    Check ((Get-Process -Id $root.Id).ProcessorAffinity.ToInt64() -eq 255) 'root mask'
    Check ((Get-Process -Id $childId).ProcessorAffinity.ToInt64() -eq 255) 'child mask'
    Check ((Get-Process -Id $PID).ProcessorAffinity.ToInt64() -eq $before) 'unrelated host'
    Check ((Set-RigBudget @($runner)) -eq 2) 'idempotent'
    $after = @(Get-Process -Name start_server,llama-server | ForEach-Object { "$($_.Id)/$($_.ProcessorAffinity)" })
    Check (!(Compare-Object $other $after)) 'voice services'
    "total checks=$checks"
} finally {
    if ($root.WaitForExit(16000)) {
        Remove-Item -LiteralPath $runner
        if (Test-Path "$fixture\child") { Remove-Item -LiteralPath "$fixture\child" }
        Remove-Item -LiteralPath $fixture
    }
}
