function Start-TestModel([string]$Project,[string]$Mode='serve',[switch]$AppHost) {
    $program="$Project/bin/Release/net10.0-windows/slidehand-ai"
    $info=[Diagnostics.ProcessStartInfo]::new(($AppHost ? "$program.exe" : 'dotnet'))
    if (!$AppHost) {$info.ArgumentList.Add("$program.dll")}
    $info.WorkingDirectory=$Project
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardInput=$info.RedirectStandardOutput=$true
    $info.StandardInputEncoding=$info.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
    $info.ArgumentList.Add($Mode)
    [Diagnostics.Process]::Start($info)
}
function Request-TestModel($Worker,$Body,[scriptblock]$Guard) {
    if ($Guard) {& $Guard}
    if ($Body) {$Worker.StandardInput.WriteLine(($Body | ConvertTo-Json -Compress -Depth 12))}
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $reply=$Worker.StandardOutput.ReadLineAsync()
    while (!$reply.Wait(40)) {
        if ($Guard) {& $Guard}
        if ($watch.ElapsedMilliseconds -gt 185000) {throw 'worker_timeout'}
    }
    if (!$reply.Result) {throw 'model_disconnected'}
    if ($Guard) {& $Guard}
    $reply.Result | ConvertFrom-Json -AsHashtable
}
function Stop-TestModel($Worker) {
    if (!$Worker) {return}
    try {
        if (!$Worker.HasExited) {
            $Worker.StandardInput.Close()
            if (!$Worker.WaitForExit(3000)) {$Worker.Kill($true);$null=$Worker.WaitForExit(3000)}
        }
    } finally { $Worker.Dispose() }
}
