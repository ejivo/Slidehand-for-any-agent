#requires -Version 7.4
$ErrorActionPreference='Stop'
$register="$PSScriptRoot/../register-ollama.ps1"
$state=@{shows=0;uploads=0;creates=0;occupiedAt=99;vision=$true}

# Mock both cmdlets inside this script. No model or running service is required.
function Invoke-WebRequest {
    param($Uri,$Method,$InFile,$ContentType,$Body,[switch]$NoProxy,$MaximumRedirection,$TimeoutSec,[switch]$SkipHttpErrorCheck)
    if (!$NoProxy -or $MaximumRedirection -ne 0) {throw 'not_loopback_only'}
    if ($Uri -eq 'http://127.0.0.1:11434/api/show' -and $Method -eq 'Post') {
        $state.shows++
        return @{StatusCode=($state.shows -ge $state.occupiedAt ? 200 : 404)}
    }
    if ($Uri -notmatch '^http://127\.0\.0\.1:11434/api/blobs/sha256:[a-f0-9]{64}$') {throw 'invalid_blob_uri'}
    if ($Method -eq 'Head') {return @{StatusCode=404}}
    if ($Method -ne 'Post' -or !$InFile) {throw 'missing_upload'}
    $state.uploads++
    @{StatusCode=201}
}
function Invoke-RestMethod {
    param($Uri,$Method,$ContentType,$Body,[switch]$NoProxy,$MaximumRedirection,$TimeoutSec)
    if (!$NoProxy -or $MaximumRedirection -ne 0 -or $Method -ne 'Post') {throw 'unsafe_api'}
    $req=$Body | ConvertFrom-Json -AsHashtable
    if ($req.model -ne 'gemma4:e2b') {throw 'wrong_model'}
    if ($Uri -eq 'http://127.0.0.1:11434/api/create') {
        if ($req.from -or $req.files.Count -ne 2 -or $req.stream -or $req.parameters.num_ctx -ne 4096) {throw 'invalid_import'}
        $state.creates++
        return @{status='success'}
    }
    if ($Uri -ne 'http://127.0.0.1:11434/api/show') {throw 'invalid_endpoint'}
    @{capabilities=($state.vision ? @('vision','completion') : @('completion'))}
}
function Assert-Rejected([scriptblock]$Run,[string]$Expected) {
    try {& $Run} catch {
        if ($_.Exception.Message -ceq $Expected) {return}
        throw
    }
    throw "expected_$Expected"
}
$dir=[IO.Directory]::CreateTempSubdirectory('slidehand-ollama-').FullName
$model=Join-Path $dir 'example model.gguf'
$projector=Join-Path $dir 'mmproj-F16.gguf'
$other=Join-Path $dir 'mmproj-BF16.gguf'
$cfg=Join-Path $dir 'config.json'
try {
    [IO.File]::WriteAllText($cfg,'{"model":"example model.gguf","mmproj":"auto"}')
    $header=[byte[]]::new(24)
    [Text.Encoding]::ASCII.GetBytes('GGUF').CopyTo($header,0)
    $header[4]=3
    [IO.File]::WriteAllBytes($model,$header)
    Assert-Rejected {& $register -Config $cfg -DryRun} 'mmproj_required'
    [IO.File]::WriteAllText($projector,'invalid')
    Assert-Rejected {& $register -Config $cfg -DryRun} 'invalid_gguf'
    $header[8]=1
    [IO.File]::WriteAllBytes($projector,$header)
    $plan=& $register -Config $cfg -DryRun | ConvertFrom-Json
    if (!$plan.dry_run -or $plan.model -ne $model -or $plan.mmproj -ne $projector) {throw 'wrong_plan'}
    [IO.File]::WriteAllBytes($other,$header)
    Assert-Rejected {& $register -Config $cfg -DryRun} 'choose_mmproj'
    Assert-Rejected {& $register -Model $model -Mmproj $model -DryRun} 'invalid_mmproj'
    Assert-Rejected {& $register -Model '\\remote\test\model.gguf' -Mmproj $projector -DryRun} 'local_file_required'
    Assert-Rejected {& $register -Model 'https://invalid.local/a.gguf' -Mmproj $projector -DryRun} 'local_file_required'
    Assert-Rejected {& $register -Name 'bad name'} 'invalid_model_name'
    if ($state.shows -or $state.uploads -or $state.creates) {throw 'unexpected_request'}
    $state.occupiedAt=1
    Assert-Rejected {& $register -Model $model -Mmproj $projector} 'ollama_model_exists'
    if ($state.uploads -or $state.creates) {throw 'existing_target_modified'}
    $state.occupiedAt=$state.shows+2
    Assert-Rejected {& $register -Model $model -Mmproj $projector} 'ollama_model_exists'
    if ($state.creates) {throw 'target_appeared_during_upload'}
    $state.occupiedAt=99
    $state.vision=$false
    Assert-Rejected {& $register -Model $model -Mmproj $projector} 'created_without_vision'
    $state.vision=$true
    $result=& $register -Model $model -Mmproj $projector | ConvertFrom-Json
    if (!$result.ok -or 'vision' -notin $result.capabilities -or $state.creates -ne 2) {throw 'failed_import'}
    'ollama-import: ok'
} finally {
    foreach ($file in @($cfg,$other,$projector,$model)) {[IO.File]::Delete($file)}
    [IO.Directory]::Delete($dir)
}
