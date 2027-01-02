param([string]$GpuSource,[switch]$Preview)
$ErrorActionPreference = 'Stop'
$base = $PSScriptRoot
$dest = if ($Preview) {"$base/native/target/preview/gpu"} else {$base}
if ($Preview) { [void][IO.Directory]::CreateDirectory($dest) }
. "$base/build-archive.ps1"
. "$base/gpu-manifest.ps1"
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
if ($gpu.Count -ne $expected.Count) { throw 'GPU file list and pinned hashes differ' }
foreach ($key in $gpu.Keys) {
    $path = $gpu[$key]
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing GPU release file: $path" }
    if ((Get-FileHash -LiteralPath $path).Hash -ne $expected[$key]) { throw "GPU SHA-256 mismatch: $path" }
}
$gpuArchive = "slidehand-$gpuVersion-win-x64-gpu.zip"
if (!$Preview -and (Test-Path -LiteralPath "$base/$gpuArchive")) {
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

    Write-Host "Verified existing $gpuArchive"
} else {
    Write-PluginArchive 'win-x64-gpu' $gpu $gpuVersion -OutputDirectory $dest
}
"$((Get-FileHash -LiteralPath "$dest/$gpuArchive").Hash)  $gpuArchive" |
    Set-Content -LiteralPath "$dest/slidehand-gpu-$gpuVersion-SHA256SUMS.txt" -Encoding ascii
