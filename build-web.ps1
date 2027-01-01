#requires -Version 7.4
param([string]$MainArchive="$PSScriptRoot/../Slidehand-for-any-agent/slidehand-0.4.4-win-x64.zip")
$ErrorActionPreference='Stop'
$base=$PSScriptRoot
. "$base/build-archive.ps1"
$zip=[IO.Compression.ZipFile]::OpenRead((Get-Item -LiteralPath $MainArchive).FullName)
try {
    $reader=[IO.StreamReader]::new($zip.GetEntry('plugin.json').Open())
    try {$plugin=$reader.ReadToEnd() | ConvertFrom-Json} finally {$reader.Dispose()}
    if ($plugin.name -ne 'slidehand' -or [version]$plugin.version -lt [version]'0.4.4' -or !$zip.GetEntry('package-files.json') -or !$zip.GetEntry('cu.exe')) {throw 'Expected Windows main 0.4.4+'}
} finally {$zip.Dispose()}
cargo build --locked --release --bin cu --manifest-path "$base/native/Cargo.toml"
if ($LASTEXITCODE) {throw 'Rust build failed'}
$out="$base/native/target/release"
$version=(& "$out/cu.exe" doctor | ConvertFrom-Json).lab_version
if ($version -ne '0.2.0') {throw 'Lab version mismatch'}
$entries=@{'lab.exe'="$out/cu.exe";'README.md'="$base/guides/package-web.md"}
foreach ($key in 'web-live.ps1','guides/web.md','LICENSE','THIRD_PARTY_NOTICES.md','tests/web-current.ps1','tests/flight.ps1','tests/flight-local.html','tests/web.html','tests/web-list.html','tests/web-order.html','tests/web-rare.html','tests/web-rare.ps1','tests/web-zh.html','tests/web-zh-detail.html','tests/web-zh.ps1') {
    $entries[$key]="$base/$key"
}
foreach ($file in Get-ChildItem "$base/licenses/*/*" -File) {$entries["licenses/$($file.Directory.Name)/$($file.Name)"]=$file.FullName}
$hashes=@{}
foreach ($key in $entries.Keys) {$hashes[$key]=(Get-FileHash -LiteralPath $entries[$key]).Hash}
@{lab=$version;min_host_version='0.4.4';required_api=1;mode='portable-cli';files=$hashes} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath "$out/addon.json" -Encoding utf8
$entries['addon.json']="$out/addon.json"
Write-PluginArchive 'win-x64-addon' $entries $version
$name="slidehand-lab-$version-win-x64-addon.zip"
"$((Get-FileHash -LiteralPath "$base/$name").Hash)  $name" | Set-Content -LiteralPath "$base/slidehand-lab-$version-SHA256SUMS.txt" -Encoding ascii
