#requires -Version 7.0
param([Parameter(Mandatory)][string]$Main,[string]$LabZip,[switch]$RemoveLab)
$ErrorActionPreference='Stop'
$root=(Get-Item -LiteralPath $Main).FullName
$old=Get-Content -LiteralPath "$root/plugin.json" -Raw | ConvertFrom-Json
$pkg=Get-Content -LiteralPath "$PSScriptRoot/package-files.json" -Raw | ConvertFrom-Json -AsHashtable
if ($old.name -cne 'slidehand' -or [version]$old.version -gt [version]$pkg.version -or !(Test-Path -LiteralPath "$root/bin/cu-host.exe")) {throw 'Invalid target or downgrade'}
if (Get-Process -Name cu,cu-host,cu-overlay -ErrorAction SilentlyContinue | Where-Object { $_.Path -in "$root\cu.exe","$root\bin\cu-host.exe","$root\bin\cu-overlay.exe","$root\lab\cu.exe" }) {throw 'Close Slidehand first'}
function Assert-LocalFile($base,$name) {
    if ($name -notmatch '^[a-zA-Z0-9_.-]+(/[a-zA-Z0-9_.-]+)*$' -or $name -match '(^|/)(\.{1,2}|\.acu-state)(/|$)') {throw "Unsafe path $name"}
    $path=$base
    foreach ($part in $name.Split('/')) {
        $path=Join-Path $path $part
        if ([IO.Path]::Exists($path) -and ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint)) {throw "Linked path $path"}
    }
}
function Assert-Files($base,$hashes) {
    foreach ($name in $hashes.Keys) {
        Assert-LocalFile $base $name
        if ((Get-FileHash -LiteralPath "$base/$name").Hash -ne $hashes[$name]) {throw "Integrity failure $name"}
    }
}
$work=Join-Path $root ".update-$([guid]::NewGuid().ToString('N'))"
$stage="$work/new"
$backup="$work/old"
$done=[Collections.Generic.Stack[string]]::new()
$added=[Collections.Generic.Stack[string]]::new()
$keep=$false
[void][IO.Directory]::CreateDirectory($stage)
try {
    $targets=@()
    $files=@{}
    if ($LabZip -or $RemoveLab) {
        if ($old.version -ne $pkg.version -or ($LabZip -and $RemoveLab)) {throw 'Update main first or choose one Lab action'}
        $targets=@('lab/cu.exe','lab/bin/desktop-input.dll','lab/manifest.json')
        if ($LabZip) {
            $labVersion=switch ((Get-FileHash -LiteralPath $LabZip).Hash) {
                '13714B650EE99DC03AFF4A3721BC00DABEE50D688D64A8D9A867CD44E70B448F' {'0.1.0'}
                '0CAD81E294646F9BCA80FB6B38B260712C16C00B2A576536C890E1C5653BC1E0' {'0.1.1'}
                default {throw 'Unknown Lab package'}
            }
            $zip=[IO.Compression.ZipFile]::OpenRead((Get-Item -LiteralPath $LabZip).FullName)
            try {
                [void][IO.Directory]::CreateDirectory("$stage/lab/bin")
                foreach ($name in $targets[0..1]) {
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($zip.GetEntry("payload/$(Split-Path $name -Leaf).lab"),"$stage/$name")
                }
            } finally { $zip.Dispose() }
            @{version=$labVersion;min_host_version='0.4.4';required_api=1} | ConvertTo-Json | Set-Content -LiteralPath "$stage/lab/manifest.json"
        }
    } else {
        if ($root -eq $PSScriptRoot) {throw 'Run from a separate extracted package'}
        if (Get-ChildItem -LiteralPath $root -Force -Filter '.slidehand-lab-*') {throw 'Uninstall legacy replacement Lab before updating'}
        $files=$pkg.files
        $files['package-files.json']=(Get-FileHash -LiteralPath "$PSScriptRoot/package-files.json").Hash
        if (Test-Path -LiteralPath "$root/gpu") {
            if (Test-Path -LiteralPath "$PSScriptRoot/gpu") {$files+=$pkg.gpu}
            else {Assert-Files $root $pkg.gpu}
        }
        Assert-Files $PSScriptRoot $files
        $targets=@($files.Keys)
        if (Test-Path -LiteralPath "$root/package-files.json") {
            $previous=Get-Content -LiteralPath "$root/package-files.json" -Raw | ConvertFrom-Json -AsHashtable
            foreach ($name in $previous.files.Keys) {
                if ($name -notin $targets -and $name -match '^(native|bin|overlay-src|skills|assets|licenses)/') {
                    Assert-LocalFile $root $name
                    if ([IO.File]::Exists("$root/$name") -and (Get-FileHash -LiteralPath "$root/$name").Hash -eq $previous.files[$name]) {$targets+=$name}
                }
            }
        }
        foreach ($name in $files.Keys) {
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName("$stage/$name"))
            [IO.File]::Copy("$PSScriptRoot/$name","$stage/$name")
        }
        Assert-Files $stage $files
    }
    foreach ($name in $targets) {
        Assert-LocalFile $root $name
        if ([IO.File]::Exists("$root/$name")) {
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName("$backup/$name"))
            [IO.File]::Move("$root/$name","$backup/$name")
            $done.Push($name)
        }
        if ([IO.File]::Exists("$stage/$name")) {
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName("$root/$name"))
            [IO.File]::Move("$stage/$name","$root/$name")
            $added.Push($name)
        }
    }
    Assert-Files $root $files
    $report=& "$root/cu.exe" doctor | ConvertFrom-Json
    if (!$report.ok -or $report.version -ne $pkg.version -or ($LabZip -and (!$report.lab.ready -or $report.lab.version -ne $labVersion))) {throw 'Verification failed'}
    $report
} catch {
    $keep=$true
    while ($added.Count) {[IO.File]::Delete("$root/$($added.Pop())")}
    while ($done.Count) {
        $name=$done.Pop()
        [IO.File]::Move("$backup/$name","$root/$name")
    }
    $keep=$false
    throw
} finally {
    if (!$keep -and [IO.Path]::GetDirectoryName($work) -eq $root -and (Split-Path $work -Leaf) -match '^\.update-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $work -Recurse -Force
    }
}
