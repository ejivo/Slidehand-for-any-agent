#requires -Version 7.4
$ErrorActionPreference='Stop'
Push-Location (Split-Path $PSScriptRoot)
$dll='bin/Release/net10.0-windows/slidehand-ai.dll'
$exe='target/publish/slidehand-ai.exe'
$first=$second=$null
try {
    if ((dotnet $dll model-status|ConvertFrom-Json).loaded -or (& $exe model-status|ConvertFrom-Json).loaded) {throw 'pool_in_use'}
    $first='{"op":"stop"}' | dotnet $dll serve | ConvertFrom-Json
    if (!$first.model_loaded -or $first.model_reused) {throw 'initial_load_failed'}
    $blocked='{"op":"stop"}' | & $exe serve | ConvertFrom-Json
    if ($blocked.error -ne 'model_in_use_elsewhere') {throw "duplicate_load $($blocked.error)"}
    if ((dotnet $dll model-status|ConvertFrom-Json).pid -ne $first.model_pid) {throw 'owner_changed'}
    $null=dotnet $dll model-unload
    $second='{"op":"stop"}' | & $exe serve | ConvertFrom-Json
    if (!$second.model_loaded -or $second.model_reused) {throw "handover_failed $($second.error)"}
    [ordered]@{ok=$true;blocked=$blocked.error;owner=$first.model_pid;next=$second.model_pid}|ConvertTo-Json -Compress
} finally {
    if ($first.model_loaded -and !$first.model_reused -and (dotnet $dll model-status|ConvertFrom-Json).pid -eq $first.model_pid) {$null=dotnet $dll model-unload}
    if ($second.model_loaded -and !$second.model_reused -and (& $exe model-status|ConvertFrom-Json).pid -eq $second.model_pid) {$null=& $exe model-unload}
    Pop-Location
}
