#requires -Version 7.4
param([switch]$Preview)
$ErrorActionPreference='Stop'
Push-Location $PSScriptRoot
try {
    $project='Slidehand.LocalAI.csproj'
    $version=([xml](Get-Content -Raw $project)).Project.PropertyGroup.Version
    $tag='b13895'
    $archive="target/llama-$tag-bin-win-vulkan-x64.zip"
    if (!(Test-Path -LiteralPath $archive)) { $null=& ./prepare-runtime.ps1 }
    if ((Get-FileHash -LiteralPath $archive).Hash -ne '6AC73346EB5F5F1B561EA5E15E33F1DB6199EA00D85C093D8BA399024A752C40') {
        throw 'runtime_hash_mismatch'
    }
    dotnet publish $project -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:DebugType=None -p:DebugSymbols=false -o target/publish
    if ($LASTEXITCODE) {throw 'publish_failed'}
    $assets=Get-Content -Raw obj/project.assets.json | ConvertFrom-Json -AsHashtable
    $pack=$assets.project.frameworks.Values.downloadDependencies | Where-Object name -eq 'Microsoft.NETCore.App.Runtime.win-x64'
    $packVersion=$pack.version.TrimStart('[').Split(',')[0]
    $notices=$assets.packageFolders.Keys | ForEach-Object {Join-Path $_ "microsoft.netcore.app.runtime.win-x64/$packVersion"} | Where-Object {Test-Path -LiteralPath "$_/LICENSE.TXT"} | Select-Object -First 1
    if (!$notices) {throw 'missing_runtime_notices'}
    $stage=Join-Path $PSScriptRoot "target/package-$([guid]::NewGuid().ToString('N'))"
    $output=if ($Preview) {'target/preview'} else {'dist'}
    $dest=Join-Path $PSScriptRoot "$output/slidehand-local-ai-$version-win-x64.zip"
    [void][IO.Directory]::CreateDirectory((Split-Path $dest))
    try {
        foreach ($folder in @('licenses','examples',"runtime/$tag")) { [void][IO.Directory]::CreateDirectory("$stage/$folder") }
        Copy-Item -LiteralPath 'target/publish/slidehand-ai.exe','README.md','LICENSE','BENCHMARK.md','STRESS.md','config.example.json','run-lab.ps1','measure.ps1','register-ollama.ps1' -Destination $stage
        foreach ($example in 'web','navigation','choice','exact','named','visual','visual-fast') {
            Copy-Item -LiteralPath "examples/$example.json" -Destination "$stage/examples"
        }
        Copy-Item -LiteralPath 'licenses/llama.cpp.txt',"$notices/LICENSE.TXT","$notices/THIRD-PARTY-NOTICES.TXT" -Destination "$stage/licenses"
        $runtime=[IO.Compression.ZipFile]::OpenRead((Resolve-Path $archive).Path)
        try {
            foreach ($entry in $runtime.Entries) {
                if ($entry.Name -match '^(llama-server\.exe|LICENSE-LLVM-OpenMP|(?:ggml(?:-[A-Za-z0-9-]+)?|llama(?:-server-impl|-common)?|libomp|mtmd)\.dll)$') {
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,"$stage/runtime/$tag/$($entry.Name)")
                }
            }
        } finally { $runtime.Dispose() }
        if (!(Test-Path "$stage/runtime/$tag/llama-server.exe")) {throw 'missing_server'}
        $temp="$stage.zip"
        [IO.Compression.ZipFile]::CreateFromDirectory($stage,$temp,[IO.Compression.CompressionLevel]::Fastest,$false)
        $zip=[IO.Compression.ZipFile]::OpenRead($temp)
        try {
            if ($zip.Entries.FullName -match '(?i)(^|/)(config\.json|models|target|tests)($|/)|\.(gguf|onnx|safetensors|jsonl|log|sock)$') {throw 'unexpected_private_files'}
        } finally { $zip.Dispose() }
        [IO.File]::Move($temp,$dest,$true)
        $hash=Get-FileHash -LiteralPath $dest -Algorithm SHA256
        "$($hash.Hash.ToLowerInvariant())  $(Split-Path $dest -Leaf)" | Set-Content -LiteralPath "$dest.sha256" -Encoding ascii
        $hash
    } finally {
        $actual=(Resolve-Path -LiteralPath $stage).ProviderPath
        if ((Split-Path $actual) -eq (Resolve-Path ./target).ProviderPath -and (Split-Path $actual -Leaf) -cmatch '^package-[0-9a-f]{32}$') {
            Remove-Item -LiteralPath $actual -Recurse -Force
        }
    }
} finally {Pop-Location}
