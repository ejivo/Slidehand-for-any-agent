#requires -Version 7.4
param([switch]$AppHost,[switch]$WaitExpiry,[switch]$Published)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
if ($Published) {$AppHost=$true}
. "$PSScriptRoot/model-worker.ps1"
function Invoke-PoolCommand([string]$Action,[bool]$UseExe) {
    $program="$root/bin/Release/net10.0-windows/slidehand-ai"
    $wire=if ($UseExe -and $Published) {& "$root/target/publish/slidehand-ai.exe" $Action}
        elseif ($UseExe) {& "$program.exe" $Action} else {dotnet "$program.dll" $Action}
    if ($LASTEXITCODE -ne 0) {throw "pool_command_failed $wire"}
    $wire | ConvertFrom-Json -AsHashtable
}
function Read-Ready {
    if ($Published) {
        # PowerShell waits for EOF. A leaked output handle stalls this until the pool expires.
        $reply='{"op":"stop"}' | & "$root/target/publish/slidehand-ai.exe" serve | ConvertFrom-Json -AsHashtable
        if ($LASTEXITCODE -ne 0 -or $reply.status -cne 'ready' -or !$reply.model_loaded -or $reply.idle_timeout_s -ne 300) {
            throw "invalid_published_handshake $($reply.error)"
        }
        return $reply
    }
    $worker=Start-TestModel $root -AppHost:$AppHost
    try {
        $reply=Request-TestModel $worker $null
        if ($reply.status -cne 'ready' -or !$reply.model_loaded -or $reply.idle_timeout_s -ne 300) {
            throw "invalid_handshake $($reply.error)"
        }
        $reply
    } finally {Stop-TestModel $worker}
}
Push-Location $root
$owned=$null
try {
    if ((Invoke-PoolCommand model-status $AppHost).loaded) {throw 'pool_in_use'}
    $first=Read-Ready
    if ($first.model_reused) {throw 'pool_in_use'}
    $owned=Get-Process -Id $first.model_pid
    $timer=[Diagnostics.Stopwatch]::StartNew()
    $other=Invoke-PoolCommand model-status (!$AppHost)
    # Published binaries live in target/publish, separate from the dotnet build.
    if (!$Published -and $other.integrity_sid -eq $first.integrity_sid) {
        if ($other.pid -ne $owned.Id) {throw 'same_level_not_visible'}
    } elseif ($other.pid -eq $owned.Id) {throw 'pool_crossed_scope'}
    $second=Read-Ready
    if (!$second.model_reused -or $second.model_pid -ne $owned.Id -or $second.warmup_ms -ne 0 -or $second.ready_ms -ne 0) {
        throw 'cold_relaunch'
    }
    $before=Invoke-PoolCommand model-status $AppHost
    Start-Sleep -Milliseconds 1800
    $after=Invoke-PoolCommand model-status $AppHost
    if ($after.pid -ne $owned.Id -or $after.idle_seconds_left -ge $before.idle_seconds_left) {throw 'status_extended_idle'}
    if ($WaitExpiry) {
        if (!$owned.WaitForExit(310000)) {throw 'idle_did_not_expire'}
        if ($timer.Elapsed.TotalSeconds -lt 295 -or $timer.Elapsed.TotalSeconds -gt 310) {throw 'invalid_expiry'}
    } else {
        $reply=Invoke-PoolCommand model-unload $AppHost
        if ($reply.loaded -or !$owned.WaitForExit(5000)) {throw 'unload_failed'}
    }
    $timer.Stop()
    if ((Invoke-PoolCommand model-status $AppHost).loaded) {throw 'stale_pid'}
    [ordered]@{ok=$true;pid=$owned.Id;apphost=[bool]$AppHost;published=[bool]$Published;integrity=$first.integrity_sid
        other_integrity=$other.integrity_sid;warmup_ms=$first.warmup_ms;reuse_ms=$second.warmup_ms
        idle_before_s=$before.idle_seconds_left;idle_after_s=$after.idle_seconds_left
        expiry=[bool]$WaitExpiry;elapsed_s=[Math]::Round($timer.Elapsed.TotalSeconds,2)} | ConvertTo-Json -Compress
} finally {
    try {
        if ($owned -and !$owned.HasExited -and (Invoke-PoolCommand model-status $AppHost).pid -eq $owned.Id) {
            $null=Invoke-PoolCommand model-unload $AppHost
        }
    } finally {
        if ($owned) {$owned.Dispose()}
        Pop-Location
    }
}
