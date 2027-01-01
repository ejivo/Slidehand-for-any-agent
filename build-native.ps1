param([string]$GpuSource)
$ErrorActionPreference = 'Stop'
$base = $PSScriptRoot
$version = (Get-Content -Raw -LiteralPath "$base/plugin.json" | ConvertFrom-Json).version
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw 'invalid plugin version' }
if ((Get-Content -LiteralPath "$base/.codex-plugin/plugin.json" -Raw | ConvertFrom-Json).version -ne $version) { throw 'Windows manifest mismatch' }

. "$base/build-archive.ps1"
foreach ($file in 'plugin.json','.codex-plugin/plugin.json') {
    $manifest = Get-Content -LiteralPath "$base/$file" -Raw | ConvertFrom-Json
    if ($manifest.name -cne 'slidehand-lab') { throw "Unexpected plugin identity in $file" }
}
foreach ($file in 'mcp.json','.mcp.json') {
    $server = (Get-Content -LiteralPath "$base/$file" -Raw | ConvertFrom-Json).mcpServers.'slidehand-lab'
    if (!$server -or $server.type -ne 'stdio' -or ($server.args -join ' ') -ne 'mcp') { throw "Invalid server in $file" }
}
$common = @('plugin.json','.codex-plugin/plugin.json','assets/slidehand.png','skills/slidehand-lab/SKILL.md','skills/slidehand-lab/agents/openai.yaml','skills/slidehand-lab/assets/slidehand.png','README.md')
function Add-SkillGuides([string]$root, [hashtable]$entries) {
    $folder = 'skills/slidehand-lab'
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
foreach ($file in Get-ChildItem "$base/tests" -File -Include * -Recurse) {
    if ($file.Extension -in '.ps1','.md','.cs' -and $file.DirectoryName -eq (Join-Path $base 'tests')) {
        $win["tests/$($file.Name)"] = $file.FullName
    }
}
foreach ($file in 'build-native.ps1','build-archive.ps1','requirements-gpu.txt','gpu-hashes.psd1') { $win[$file] = "$base/$file" }
$win['.mcp.json'] = "$base/.mcp.json"
$win['mcp.json'] = "$base/mcp.json"
foreach ($file in $common) { $win[$file] = "$base/$file" }
Add-SkillGuides $base $win
if (!$GpuSource) {
    $GpuSource = "$base/.gpu-build/Lib/site-packages"
    if (!(Test-Path -LiteralPath $GpuSource)) { $GpuSource = "$base/.smoke-gpu-ocr/Lib/site-packages" }
}
if (!(Test-Path -LiteralPath $GpuSource -PathType Container)) {
    throw 'Missing GPU dependencies. Prepare .gpu-build using requirements-gpu.txt or specify -GpuSource (see README.md).'
}
$GpuSource = (Get-Item -LiteralPath $GpuSource).FullName
$gpu = @{}
foreach ($file in @('onnxruntime.dll','DirectML.dll','onnxruntime_providers_shared.dll')) { $gpu["gpu/$file"]="$GpuSource/onnxruntime/capi/$file" }
foreach ($file in @('LICENSE','Privacy.md','ThirdPartyNotices.txt')) { $gpu["gpu/onnxruntime/$file"]="$GpuSource/onnxruntime/$file" }
foreach ($file in @('PP-OCRv6_det_small.onnx','PP-OCRv6_rec_small.onnx')) { $gpu["gpu/$file"]="$GpuSource/rapidocr/models/$file" }
foreach ($file in @('LICENSE','MODEL_LICENSES.md')) { $gpu["gpu/rapidocr/$file"]="$GpuSource/rapidocr-3.10.1.dist-info/licenses/$file" }
$expected = Import-PowerShellDataFile -LiteralPath "$base/gpu-hashes.psd1"
if ($gpu.Count -ne $expected.Count) { throw 'GPU file list and pinned hashes differ' }
foreach ($key in $gpu.Keys) {
    $path = $gpu[$key]
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing GPU release file: $path" }
    if ((Get-FileHash -LiteralPath $path).Hash -ne $expected[$key]) { throw "GPU SHA-256 mismatch: $path" }
}
foreach ($file in @('cu.exe','cu.ps1','assets/ocr-check.png','assets/default-cursor.png','bin/cu-overlay.exe','bin/cu-host.exe','THIRD_PARTY_NOTICES.md')) { $win[$file] = "$base/$file" }
$win['native/src/bin/cu-host.rs'] = "$base/native/src/bin/cu-host.rs"
$win['native/DesktopInput.cs'] = "$base/native/DesktopInput.cs"
$win['native/BatchInput.cs'] = "$base/native/BatchInput.cs"
$win['bin/batch-input.exe'] = "$base/bin/batch-input.exe"
$win['bin/desktop-input.dll'] = "$base/bin/desktop-input.dll"
foreach ($file in Get-ChildItem "$base/licenses/*/*" -File) { $win["licenses/$($file.Directory.Name)/$($file.Name)"] = $file.FullName }
foreach ($dir in @('native','overlay-src')) {
    foreach ($manifest in @('Cargo.toml','Cargo.lock')) { $win["$dir/$manifest"]="$base/$dir/$manifest" }
    foreach ($file in Get-ChildItem "$base/$dir/src/*.rs") { $win["$dir/src/$($file.Name)"]=$file.FullName }
}
cargo build --locked --release --manifest-path "$base/native/Cargo.toml"
if ($LASTEXITCODE) { throw 'Rust build failed' }
cargo build --locked --release --manifest-path "$base/overlay-src/Cargo.toml"
if ($LASTEXITCODE) { throw 'Overlay build failed' }
[void][IO.Directory]::CreateDirectory("$base/bin")
Copy-Item -LiteralPath "$base/overlay-src/target/release/cu-overlay.exe" -Destination "$base/bin/cu-overlay.exe" -Force
$compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
& $compiler /nologo /target:library /optimize+ "/out:$base\bin\desktop-input.dll" "$base\native\DesktopInput.cs"
if ($LASTEXITCODE) { throw 'Desktop input library build failed' }
& $compiler /nologo /target:exe /optimize+ /reference:System.Web.Extensions.dll "/reference:$base\bin\desktop-input.dll" "/out:$base\bin\batch-input.exe" "$base\native\BatchInput.cs"
if ($LASTEXITCODE) { throw 'Batch input helper build failed' }
Copy-Item -LiteralPath "$base/native/target/release/cu.exe" -Destination "$base/cu.exe" -Force
Copy-Item -LiteralPath "$base/native/target/release/cu-host.exe" -Destination "$base/bin/cu-host.exe" -Force
if ((& "$base/cu.exe" doctor | ConvertFrom-Json).version -ne $version) { throw 'version mismatch' }
Write-PluginArchive 'win-x64-gpu' $gpu $version
Write-PluginArchive 'win-x64' $win $version
$packages = foreach ($suffix in 'win-x64','win-x64-gpu') {
    $name = "slidehand-lab-$version-$suffix.zip"
    $hash = (Get-FileHash -LiteralPath "$base/$name" -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $name"
}
$packages | Set-Content -LiteralPath "$base/slidehand-lab-$version-SHA256SUMS.txt" -Encoding ascii
