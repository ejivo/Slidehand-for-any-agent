param([Parameter(Mandatory)][string]$Root,[string]$State)
$ErrorActionPreference='Stop'
$Root=(Resolve-Path -LiteralPath $Root).Path
if ($State) {
    $env:ACU_HOME=$State
    $info=[Diagnostics.ProcessStartInfo]::new("$Root/cu.exe",'mcp')
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardInput=$true
    $info.RedirectStandardOutput=$true
    $client=[Diagnostics.Process]::Start($info)
    function Send-TestRequest($id,$method,$payload) {
        $msg=@{jsonrpc='2.0';id=$id;method=$method;params=$payload}
        $client.StandardInput.WriteLine(($msg|ConvertTo-Json -Depth 8 -Compress))
        $client.StandardOutput.ReadLine() | ConvertFrom-Json
    }
    $null=Send-TestRequest 1 initialize @{protocolVersion='2025-06-18';capabilities=@{};clientInfo=@{name='fixture';version='1'}}
    $response=Send-TestRequest 2 tools/call @{name='acu_session';arguments=@{action='start'}}
    $result=$response.result.content[0].text | ConvertFrom-Json
    if (!$result.session.active) {throw 'No session'}
    "$($client.Id),$($result.session.overlay_pid)"
    [Console]::Out.Flush()
    [Console]::ReadLine() | Out-Null
    [Environment]::Exit(0)
}
$path=Join-Path $PSScriptRoot "../native/target/agent-$([guid]::NewGuid().ToString('N'))"
$info=[Diagnostics.ProcessStartInfo]::new("$PSHOME/pwsh.exe")
foreach ($arg in '-NoProfile','-File',$PSCommandPath,'-Root',$Root,'-State',$path) {$info.ArgumentList.Add($arg)}
$info.UseShellExecute=$false
$info.CreateNoWindow=$true
$info.RedirectStandardInput=$true
$info.RedirectStandardOutput=$true
$agent=[Diagnostics.Process]::Start($info)
try {
    $line=$agent.StandardOutput.ReadLineAsync()
    if (!$line.Wait(15000) -or $line.Result -notmatch '^(\d+),(\d+)$') {throw 'Agent startup failed'}
    $client=Get-Process -Id $Matches[1]
    $overlay=Get-Process -Id $Matches[2]
    $time=[Diagnostics.Stopwatch]::StartNew()
    $agent.StandardInput.WriteLine('exit')
    foreach ($proc in $agent,$overlay,$client) {
        if (!$proc.WaitForExit(3000)) {throw "Process remained: $($proc.Id)"}
    }
    if (Test-Path "$path/rust-session") {throw 'Session retained'}
    "Agent, overlay and MCP exited in $($time.ElapsedMilliseconds) ms"
} finally {
    $agent.StandardInput.Close()
    if (!$agent.WaitForExit(3000)) {$agent.Kill()}
}
