#requires -Version 7.4
param([Parameter(Mandatory)][string]$Root)
$ErrorActionPreference='Stop'
$root=(Resolve-Path $Root).Path
$info=[Diagnostics.ProcessStartInfo]::new('pwsh.exe')
$info.UseShellExecute=$false
$info.CreateNoWindow=$true
$info.RedirectStandardInput=$true
$info.RedirectStandardOutput=$true
foreach ($arg in '-NoProfile','-File',"$root/turbo-mcp.ps1") {$info.ArgumentList.Add($arg)}
$client=[Diagnostics.Process]::Start($info)
function Invoke-TestCall($method,$params) {
    $msg=@{jsonrpc='2.0';id=++$script:seq;method=$method;params=$params}
    $client.StandardInput.WriteLine(($msg|ConvertTo-Json -Depth 6 -Compress))
    $line=$client.StandardOutput.ReadLineAsync().WaitAsync([TimeSpan]::FromSeconds(45)).GetAwaiter().GetResult()
    if (!$line) {throw 'Disconnected'}
    $reply=$line|ConvertFrom-Json
    if ($reply.error -or $reply.result.isError -or $reply.id -ne $seq) {throw $line}
    $reply.result
}
try {
    $null=Invoke-TestCall 'initialize' @{protocolVersion='2025-06-18'}
    $worker=Get-Process -Name turbo-cu
    if (@($worker).Count -ne 1) {throw 'Run in isolation'}
    foreach ($op in 'start','stop','start') {
        $result=Invoke-TestCall 'tools/call' @{name='acu_session';arguments=@{action=$op}}
        $state=$result.content[0].text | ConvertFrom-Json
        if (!$state.ok -or $state.session.active -ne ($op -eq 'start')) {throw $result.content[0].text}
        if ($op -eq 'start' -and !$state.session.elevated) {throw 'Not elevated'}
        if ($worker.HasExited) {throw 'Worker exited early'}
        "$op worker=$($worker.Id) overlay=$($state.session.overlay_pid)"
        $overlay=$state.session.overlay_pid
    }
} finally {
    $client.StandardInput.Close()
    if (!$client.WaitForExit(8000)) {throw 'Relay still running'}
}
if ((Get-Process -Id $worker.Id,$overlay -ErrorAction SilentlyContinue)) {throw 'Worker or overlay still running'}
'Disconnected cleanly'
