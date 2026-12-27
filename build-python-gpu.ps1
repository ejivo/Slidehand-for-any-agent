param(
    [string]$Python = 'python',
    [string]$Wheelhouse = "$PSScriptRoot/.smoke-gpu-wheels"
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/build-archive.ps1"
$requirements = "$PSScriptRoot/requirements-gpu.txt"
$entries = @{
    'gpu-python/README.md' = "$PSScriptRoot/gpu-python.md"
    'gpu-python/requirements-gpu.txt' = $requirements
}
$Wheelhouse = (Get-Item -LiteralPath $Wheelhouse).FullName
foreach ($minor in 11..14) {
    # Only ship wheels required by one of the supported interpreters.
    $report = Join-Path $PSScriptRoot "pip-report-$([guid]::NewGuid().ToString('N')).json"
    try {
        & $Python -X utf8 -m pip install --disable-pip-version-check --dry-run --ignore-installed --no-index --only-binary=:all: --find-links $Wheelhouse --python-version "3.$minor" --platform win_amd64 --implementation cp --abi "cp3$minor" --report $report -q -r $requirements
        if ($LASTEXITCODE) { throw "Incomplete GPU wheels for CPython 3.$minor" }
        $selected = (Get-Content -LiteralPath $report -Raw -Encoding utf8 | ConvertFrom-Json).install
    } finally { [IO.File]::Delete($report) }
    if (!$selected.Count) { throw "No GPU wheels selected for CPython 3.$minor" }
    foreach ($item in $selected) {
        $path = ([uri]$item.download_info.url).LocalPath
        if ((Split-Path $path) -ne $Wheelhouse -or $path -notlike '*.whl') { throw "Unexpected dependency: $path" }
        $entries["gpu-python/wheels/$(Split-Path $path -Leaf)"] = $path
    }
}
foreach ($release in '0.3.5','0.4.0') {
    $main = [IO.Compression.ZipFile]::OpenRead("$PSScriptRoot/agent-computer-use-$release-win-x64.zip")
    try {
        $reader = [IO.StreamReader]::new($main.GetEntry('requirements-gpu.txt').Open())
        try {
            if ($reader.ReadToEnd().Replace("`r",'').Trim() -cne (Get-Content -Raw $requirements).Replace("`r",'').Trim()) {
                throw "GPU requirements mismatch for $release"
            }
        } finally { $reader.Dispose() }
        if (!$main.GetEntry('agent_computer_use/gpu_worker.py')) { throw "Missing Python GPU worker for $release" }
    } finally { $main.Dispose() }
    Write-PluginArchive 'win-x64-python-gpu' $entries $release 'agent-computer-use'
}
