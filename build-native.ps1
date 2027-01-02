param([string]$GpuSource,[switch]$WindowsOnly,[switch]$MacOnly,[switch]$Preview)
$ErrorActionPreference = 'Stop'
if ($MacOnly -and ($WindowsOnly -or $GpuSource)) {throw 'MacOnly cannot build Windows components'}
if ($Preview -and !$WindowsOnly) {throw 'Preview requires WindowsOnly'}
$base = $PSScriptRoot
$dest = if ($Preview) {"$base/native/target/preview"} else {$base}
if ($Preview) { [void][IO.Directory]::CreateDirectory("$dest/bin") }
$version = (Get-Content -Raw -LiteralPath "$base/plugin.json" | ConvertFrom-Json).version
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw 'invalid plugin version' }
if ((Get-Content -LiteralPath "$base/.codex-plugin/plugin.json" -Raw | ConvertFrom-Json).version -ne $version) { throw 'Windows manifest mismatch' }
if (!$WindowsOnly) {
    $macVersion = (Get-Content -LiteralPath "$base/macos/plugin.json" -Raw | ConvertFrom-Json).version
    if ($macVersion -notmatch '^\d+\.\d+\.\d+$' -or
        (Get-Content -LiteralPath "$base/macos/.codex-plugin/plugin.json" -Raw | ConvertFrom-Json).version -ne $macVersion) { throw 'macOS manifest mismatch' }
}
. "$base/build-archive.ps1"
$common = @('plugin.json','.codex-plugin/plugin.json','assets/slidehand.png','skills/slidehand/SKILL.md','skills/slidehand/agents/openai.yaml','skills/slidehand/assets/slidehand.png','README.md')
function Add-SkillGuides([string]$root, [hashtable]$entries) {
    $folder = 'skills/slidehand'
    $index = Get-Content -LiteralPath "$root/$folder/SKILL.md" -Raw
    $links = [regex]::Matches($index, '\]\(\./([a-z0-9-]+\.skill\.md)\)')
    if (!$links.Count) { throw "Missing skill guides in $root/$folder/SKILL.md" }
    foreach ($link in $links) {
        $file = $link.Groups[1].Value
        $path = Get-Item -LiteralPath "$root/$folder/$file" -ErrorAction Stop
        if ($path.Name -cne $file -or !$path.Length) { throw "Invalid skill guide $file" }
        $entries["$folder/$file"] = $path.FullName
    }
    foreach ($guide in Get-ChildItem -LiteralPath "$root/$folder" -Filter '*.skill.md' -File) {
        if (!$entries.ContainsKey("$folder/$($guide.Name)")) { throw "Unlinked skill guide $($guide.Name)" }
    }
}
$win = @{}
$win['update.ps1']="$base/update.ps1"
$win['lab-host.ps1']="$base/lab-host.ps1"
$win['.mcp.json'] = "$base/.mcp.json"
$win['mcp.json'] = "$base/mcp.json"
$mac = @{}
foreach ($file in $common) {
    $win[$file] = "$base/$file"
    $mac[$file] = "$base/macos/$file"
}
$win['README.md'] = "$base/docs/windows.md"
foreach ($image in @('windows-overlay-preview.jpg','windows-architecture.jpg','windows-quickstart-setup.jpg')) {
    $win["assets/$image"] = "$base/docs/assets/$image"
}
if (!$MacOnly) { Add-SkillGuides $base $win }
if (!$WindowsOnly) {
    Add-SkillGuides "$base/macos" $mac
    foreach ($file in Get-ChildItem "$base/macos/*.swift") { $mac[$file.Name] = $file.FullName }
    foreach ($file in @('mcp.json','.mcp.json','verify.sh')) { $mac[$file]="$base/macos/$file" }
    if ($MacOnly) { Write-PluginArchive 'macos-source' $mac $macVersion; return }
}
if (!$GpuSource) {
    $GpuSource = "$base/.gpu-build/Lib/site-packages"
    if (!(Test-Path -LiteralPath $GpuSource)) { $GpuSource = "$base/.smoke-gpu-ocr/Lib/site-packages" }
}
if (!(Test-Path -LiteralPath $GpuSource -PathType Container)) {
    throw 'Missing GPU dependencies. Prepare .gpu-build using requirements-gpu.txt or specify -GpuSource (see docs/windows.md).'
}
$GpuSource = (Get-Item -LiteralPath $GpuSource).FullName
$gpu = @{}
foreach ($file in @('onnxruntime.dll','DirectML.dll','onnxruntime_providers_shared.dll')) { $gpu["gpu/$file"]="$GpuSource/onnxruntime/capi/$file" }
foreach ($file in @('LICENSE','Privacy.md','ThirdPartyNotices.txt')) { $gpu["gpu/onnxruntime/$file"]="$GpuSource/onnxruntime/$file" }
foreach ($file in @('PP-OCRv6_det_small.onnx','PP-OCRv6_rec_small.onnx')) { $gpu["gpu/$file"]="$GpuSource/rapidocr/models/$file" }
foreach ($file in @('LICENSE','MODEL_LICENSES.md')) { $gpu["gpu/rapidocr/$file"]="$GpuSource/rapidocr-3.10.1.dist-info/licenses/$file" }
$rec = 'gpu/PP-OCRv6_rec_small.onnx'
& python "$base/build-gpu-model.py" $gpu[$rec]
if ($LASTEXITCODE -ne 0) { throw 'GPU graph build failed. Install onnx==1.24.0 as described in docs/windows.md.' }
$gpu[$rec] = "$base/native/target/gpu-graph/PP-OCRv6_rec_small.onnx"
$expected = Import-PowerShellDataFile -LiteralPath "$base/gpu-hashes.psd1"
$gpuVersions = Import-PowerShellDataFile -LiteralPath "$base/gpu-versions.psd1"
$keys = [string[]]$expected.Keys
[Array]::Sort($keys,[StringComparer]::Ordinal)
$index = ($keys | ForEach-Object { "$_ $($expected[$_].ToUpperInvariant())" }) -join "`n"
$fingerprint = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($index)))
$gpuVersion = $gpuVersions[$fingerprint]
if ($gpuVersion -notmatch '^\d+\.\d+\.\d+$' -or @($gpuVersions.Keys | Where-Object { $gpuVersions[$_] -eq $gpuVersion }).Count -ne 1) {
    throw "Register a unique GPU version for $fingerprint in gpu-versions.psd1"
}
if ($gpu.Count -ne $expected.Count) { throw 'GPU file list and pinned hashes differ' }
foreach ($key in $gpu.Keys) {
    $path = $gpu[$key]
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing GPU release file: $path" }
    if ((Get-FileHash -LiteralPath $path).Hash -ne $expected[$key]) { throw "GPU SHA-256 mismatch: $path" }
}
foreach ($file in @('cu.ps1','assets/ocr-check.png','assets/default-cursor.png','THIRD_PARTY_NOTICES.md')) { $win[$file] = "$base/$file" }
$win['cu.exe']="$dest/cu.exe"
$win['bin/cu-overlay.exe']="$dest/bin/cu-overlay.exe"
$win['bin/cu-host.exe']="$dest/bin/cu-host.exe"
$win['native/src/bin/cu-host.rs'] = "$base/native/src/bin/cu-host.rs"
$win['turbo-cu.exe'] = "$base/native/target/release/cu.exe"
$win['turbo-mcp.ps1'] = "$base/turbo-mcp.ps1"
$win['native/DesktopInput.cs'] = "$base/native/DesktopInput.cs"
$win['native/BatchInput.cs'] = "$base/native/BatchInput.cs"
$win['bin/batch-input.exe'] = "$dest/bin/batch-input.exe"
$win['bin/desktop-input.dll'] = "$dest/bin/desktop-input.dll"
foreach ($file in Get-ChildItem "$base/licenses/*/*" -File) { $win["licenses/$($file.Directory.Name)/$($file.Name)"] = $file.FullName }
foreach ($dir in @('native','overlay-src')) {
    foreach ($manifest in @('Cargo.toml','Cargo.lock')) { $win["$dir/$manifest"]="$base/$dir/$manifest" }
    foreach ($file in Get-ChildItem "$base/$dir/src/*.rs") { $win["$dir/src/$($file.Name)"]=$file.FullName }
}
cargo build --locked --release --manifest-path "$base/overlay-src/Cargo.toml"
if ($LASTEXITCODE) { throw 'Overlay build failed' }
Copy-Item -LiteralPath "$base/overlay-src/target/release/cu-overlay.exe" -Destination "$dest/bin/cu-overlay.exe" -Force
cargo build --locked --release --manifest-path "$base/native/Cargo.toml"
if ($LASTEXITCODE) { throw 'Rust build failed' }
$compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
& $compiler /nologo /target:library /optimize+ "/out:$dest\bin\desktop-input.dll" "$base\native\DesktopInput.cs"
if ($LASTEXITCODE) { throw 'Desktop input library build failed' }
& $compiler /nologo /target:exe /optimize+ /reference:System.Web.Extensions.dll "/reference:$dest\bin\desktop-input.dll" "/out:$dest\bin\batch-input.exe" "$base\native\BatchInput.cs"
if ($LASTEXITCODE) { throw 'Batch input helper build failed' }
Copy-Item -LiteralPath "$base/native/target/release/cu.exe" -Destination "$dest/cu.exe" -Force
Copy-Item -LiteralPath "$base/native/target/release/cu-host.exe" -Destination "$dest/bin/cu-host.exe" -Force
if ((& "$dest/cu.exe" doctor | ConvertFrom-Json).version -ne $version) { throw 'version mismatch' }
$win['README.md'] = "$base/native/target/windows-package-readme.md"
[IO.File]::WriteAllText($win['README.md'], [IO.File]::ReadAllText("$base/docs/windows.md").Replace('../assets/slidehand.png','assets/slidehand.png'))
$gpuArchive = "slidehand-$gpuVersion-win-x64-gpu.zip"
if (Test-Path -LiteralPath "$base/$gpuArchive") {
    $archive = [IO.Compression.ZipFile]::OpenRead("$base/$gpuArchive")
    try {
        if ($archive.Entries.Count -ne $expected.Count) { throw 'GPU archive file count mismatch' }
        foreach ($key in $expected.Keys) {
            $entry = $archive.GetEntry($key)
            if (!$entry) { throw "Missing GPU archive entry: $key" }
            $stream = $entry.Open()
            try {
                if ((Get-FileHash -InputStream $stream).Hash -ne $expected[$key]) { throw "GPU archive mismatch: $key" }
            } finally { $stream.Dispose() }
        }
    } finally { $archive.Dispose() }
    if ($Preview) { Copy-Item -LiteralPath "$base/$gpuArchive" -Destination "$dest/$gpuArchive" -Force }
    Write-Host "Verified existing $gpuArchive"
} else {
    Write-PluginArchive 'win-x64-gpu' $gpu $gpuVersion -OutputDirectory $dest
}
$win['LICENSE']="$base/LICENSE"
$files=@{}
foreach ($key in $win.Keys) { $files[$key]=(Get-FileHash -LiteralPath $win[$key]).Hash }
$inventory="$base/native/target/package-files.json"
@{version=$version;files=$files;gpu=$expected;gpu_version=$gpuVersion} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $inventory -Encoding utf8
$win['package-files.json']=$inventory
Write-PluginArchive 'win-x64' $win $version -OutputDirectory $dest
if ($WindowsOnly) {
    @("slidehand-$version-win-x64.zip",$gpuArchive) | ForEach-Object {
        "$((Get-FileHash -LiteralPath "$dest/$_").Hash)  $_"
    } | Set-Content -LiteralPath "$dest/slidehand-$version-SHA256SUMS.txt" -Encoding ascii
}
if (!$WindowsOnly) { Write-PluginArchive 'macos-source' $mac $macVersion }
