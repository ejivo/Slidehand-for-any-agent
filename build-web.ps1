#requires -Version 7.4
param([string]$MainArchive="$PSScriptRoot/../Slidehand-for-any-agent/slidehand-0.4.5-win-x64.zip",[switch]$DesktopPreview)
$ErrorActionPreference='Stop'
$base=$PSScriptRoot
. "$base/build-archive.ps1"
$zip=[IO.Compression.ZipFile]::OpenRead((Get-Item -LiteralPath $MainArchive).FullName)
try {
    $reader=[IO.StreamReader]::new($zip.GetEntry('plugin.json').Open())
    try {$plugin=$reader.ReadToEnd() | ConvertFrom-Json} finally {$reader.Dispose()}
    $controller=$zip.GetEntry('lab-host.ps1')
    if ($plugin.name -ne 'slidehand' -or $plugin.version -ne '0.4.5' -or !$controller -or !$zip.GetEntry('package-files.json') -or !$zip.GetEntry('cu.exe')) {throw '构建兼容入口需要 Windows 主包 0.4.5，运行时仍支持 0.4.4'}
    $reader=[IO.StreamReader]::new($controller.Open())
    try {$hostSource=$reader.ReadToEnd()} finally {$reader.Dispose()}
    $provider=[IO.File]::ReadAllText("$base/web-live.ps1").Replace([string][char]13,'')
    $hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($provider)))
    if (!$hostSource.Contains("if (`$digest -cne '$hash')")) {throw '主包控制器与 Lab 脚本不匹配'}
} finally {$zip.Dispose()}
cargo build --locked --release --bin cu --lib --manifest-path "$base/native/Cargo.toml"
if ($LASTEXITCODE) {throw 'Rust build failed'}
$out="$base/native/target/release"
$version=(& "$out/cu.exe" doctor | ConvertFrom-Json).lab_version
if ($version -ne '0.2.2') {throw 'Lab version mismatch'}
$entries=@{'lab.exe'="$out/cu.exe";'README.md'="$base/guides/package-web.md"}
$entries['slidehand_lab.dll']="$out/slidehand_lab.dll"
[IO.File]::WriteAllText("$out/host-0.4.4.ps1",$hostSource)
$entries['host-0.4.4.ps1']="$out/host-0.4.4.ps1"
$entries['tests/web-chain.ps1']="$base/tests/web-chain.ps1"
$entries['tests/web-input.html']="$base/tests/web-input.html"
foreach ($key in 'guides/desktop.md','tests/desktop.ps1','tests/NativeInputFixture.cs') {$entries[$key]="$base/$key"}
foreach ($key in 'web-live.ps1','guides/web.md','LICENSE','THIRD_PARTY_NOTICES.md','tests/web-current.ps1','tests/flight.ps1','tests/flight-local.html','tests/web.html','tests/web-list.html','tests/web-order.html','tests/web-rare.html','tests/web-rare.ps1','tests/web-zh.html','tests/web-zh-detail.html','tests/web-zh.ps1') {
    $entries[$key]="$base/$key"
}
foreach ($file in Get-ChildItem "$base/licenses/*/*" -File) {$entries["licenses/$($file.Directory.Name)/$($file.Name)"]=$file.FullName}
$hashes=@{}
foreach ($key in $entries.Keys) {$hashes[$key]=(Get-FileHash -LiteralPath $entries[$key]).Hash}
@{lab=$version;min_host_version='0.4.4';desktop_min_host_version='0.4.5';required_api=1;mode='portable-cli';files=$hashes} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath "$out/addon.json" -Encoding utf8
$entries['addon.json']="$out/addon.json"
if ($DesktopPreview) {$version="$version-desktop-preview"}
Write-PluginArchive 'win-x64-addon' $entries $version
$name="slidehand-lab-$version-win-x64-addon.zip"
"$((Get-FileHash -LiteralPath "$base/$name").Hash)  $name" | Set-Content -LiteralPath "$base/slidehand-lab-$version-SHA256SUMS.txt" -Encoding ascii
