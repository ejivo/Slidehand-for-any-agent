#requires -Version 7.4
param(
    [string]$Config="$PSScriptRoot/config.json",
    [string]$Model,
    [string]$Mmproj,
    [string]$Name='gemma4:e2b',
    [switch]$DryRun
)
$ErrorActionPreference='Stop'
if ($Name -cnotmatch '\A[a-z0-9][a-z0-9._-]{0,63}:[a-z0-9][a-z0-9._-]{0,63}\z') {
    throw 'invalid_model_name'
}

function Resolve-LocalInput([string]$File,[string]$Root) {
    if ([string]::IsNullOrWhiteSpace($File) -or $File -match '[\x00-\x1f"<>|?*]|^[\\/]{2}|^(?![a-zA-Z]:[\\/]).*:') {
        throw 'local_file_required'
    }
    $full=[IO.Path]::GetFullPath($File,$Root)
    if ($full -notmatch '^[a-zA-Z]:\\[^:]*$' -or
        [IO.DriveInfo]::new([IO.Path]::GetPathRoot($full)).DriveType -notin 'Fixed','Removable','Ram') {
        throw 'local_file_required'
    }
    # Do not traverse junctions into remote directories.
    $path=[IO.Path]::GetPathRoot($full)
    foreach($part in $full.Substring($path.Length).Split('\')) {
        $path=[IO.Path]::Combine($path,$part)
        if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) {throw 'local_file_required'}
    }
    if (![IO.File]::Exists($full)) {throw 'local_file_required'}
    $full
}

function Resolve-LocalGguf([string]$File,[string]$Root) {
    $path=Resolve-LocalInput $File $Root
    if ([IO.Path]::GetExtension($path) -ine '.gguf') {throw 'gguf_file_required'}
    $stream=[IO.File]::OpenRead($path)
    try {
        $header=[byte[]]::new(8)
        if ($stream.Length -lt 24 -or $stream.Read($header,0,8) -ne 8 -or
            [Text.Encoding]::ASCII.GetString($header,0,4) -cne 'GGUF' -or
            [BitConverter]::ToUInt32($header,4) -notin 2,3) {throw 'invalid_gguf'}
    } finally {$stream.Dispose()}
    $path
}

$cwd=(Get-Location).ProviderPath
$modelRoot=$projectorRoot=$cwd
if (!$Model -or !$Mmproj) {
    $cfgPath=Resolve-LocalInput $Config $cwd
    $cfg=[IO.File]::ReadAllText($cfgPath) | ConvertFrom-Json -AsHashtable
    if (!$Model) {$Model=$cfg.model; $modelRoot=[IO.Path]::GetDirectoryName($cfgPath)}
    if (!$Mmproj) {$Mmproj=$cfg.mmproj; $projectorRoot=[IO.Path]::GetDirectoryName($cfgPath)}
}
$modelPath=Resolve-LocalGguf $Model $modelRoot
if ($Mmproj -eq 'auto') {
    $matchesFound=@([IO.Directory]::EnumerateFiles([IO.Path]::GetDirectoryName($modelPath),'mmproj*.gguf') | Select-Object -First 2)
    if (!$matchesFound.Count) {throw 'mmproj_required'}
    if ($matchesFound.Count -gt 1) {throw 'choose_mmproj'}
    $Mmproj=$matchesFound[0]
}
if (!$Mmproj) {throw 'mmproj_required'}
$projectorPath=Resolve-LocalGguf $Mmproj $projectorRoot
if ($modelPath -eq $projectorPath) {throw 'invalid_mmproj'}
if ($DryRun) {
    [ordered]@{dry_run=$true;name=$Name;model=$modelPath;mmproj=$projectorPath;num_ctx=4096} | ConvertTo-Json -Compress
    return
}

# Fixed loopback endpoint, static upload names, no registry references or redirects.
$api='http://127.0.0.1:11434/api'
$local=@{NoProxy=$true; MaximumRedirection=0; TimeoutSec=600}
$show=@{model=$Name} | ConvertTo-Json -Compress
function Assert-NewName {
    $response=Invoke-WebRequest @local -Method Post -Uri "$api/show" -ContentType 'application/json' -Body $show -SkipHttpErrorCheck
    if ($response.StatusCode -eq 200) {throw 'ollama_model_exists'}
    if ($response.StatusCode -ne 404) {throw "ollama_show_failed_$($response.StatusCode)"}
}
function Send-LocalGguf([string]$File) {
    $digest='sha256:'+(Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLowerInvariant()
    $uri="$api/blobs/$digest"
    $found=Invoke-WebRequest @local -Uri $uri -Method Head -SkipHttpErrorCheck
    if ($found.StatusCode -eq 404) {
        $null=Invoke-WebRequest @local -Uri $uri -Method Post -InFile $File -ContentType 'application/octet-stream'
    } elseif ($found.StatusCode -ne 200) {throw "ollama_blob_failed_$($found.StatusCode)"}
    $digest
}
Assert-NewName
$files=[ordered]@{'model.gguf'=Send-LocalGguf $modelPath; 'mmproj.gguf'=Send-LocalGguf $projectorPath}
if ($files['model.gguf'] -eq $files['mmproj.gguf']) {throw 'invalid_mmproj'}
$body=@{model=$Name;files=$files;parameters=@{num_ctx=4096};stream=$false} | ConvertTo-Json -Depth 4 -Compress
Assert-NewName
$created=Invoke-RestMethod @local -Method Post -Uri "$api/create" -ContentType 'application/json' -Body $body
if ($created.status -ne 'success') {throw 'ollama_create_failed'}
$result=Invoke-RestMethod @local -Method Post -Uri "$api/show" -ContentType 'application/json' -Body $show
if ('vision' -notin $result.capabilities) {throw 'created_without_vision'}
[ordered]@{ok=$true;name=$Name;capabilities=$result.capabilities} | ConvertTo-Json -Compress
