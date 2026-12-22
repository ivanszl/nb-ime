param([switch]$Test)
$ErrorActionPreference = "Stop"
$framework = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$flags = @('/nologo', '/optimize+', '/platform:x64', '/target:winexe', '/codepage:65001', "/lib:$framework\WPF", '/r:UIAutomationClient.dll,UIAutomationTypes.dll,WindowsBase.dll')
if ($Test) {
    & "$framework\csc.exe" @flags "/r:PresentationCore.dll,PresentationFramework.dll,System.Xaml.dll" /main:SelectionTests /out:Fixture.exe Selection.cs SelectionTests.cs
} else {
    & "$framework\csc.exe" @flags /out:NBSelection.exe Selection.cs
}
if ($LASTEXITCODE) { throw "NBSelection compile error $LASTEXITCODE" }
