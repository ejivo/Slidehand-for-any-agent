param([Parameter(Mandatory)][string]$MainArchive)
$ErrorActionPreference = 'Stop'
$base = $PSScriptRoot
. "$base/build-archive.ps1"
$version = '0.1.1'
if (!(Select-String -LiteralPath "$base/native/Cargo.toml" -SimpleMatch "version = `"$version`"")) {throw 'Legacy package only. Use build-web.ps1 for 0.2.x.'}
$main = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $MainArchive).Path)
try {
    $files = @('cu.exe','bin/cu-overlay.exe','bin/desktop-input.dll','skills/slidehand/batch.skill.md','skills/slidehand/keyboard.skill.md')
    $hash = @{}
    foreach ($file in $files) {
        $stream = $main.GetEntry($file).Open()
        try { $hash[$file] = (Get-FileHash -InputStream $stream).Hash }
        finally { $stream.Dispose() }
    }
    if ($hash['cu.exe'] -ne '9DB9AA0EABFC83AA7DB2D71CE5CA8D94681F5E152883F8901642FE74FD9305E1') {throw 'Expected original Slidehand 0.4.3 Windows x64 archive'}
} finally { $main.Dispose() }
cargo build --locked --release --bin cu --manifest-path "$base/native/Cargo.toml"
if ($LASTEXITCODE) {throw 'Rust build failed'}
cargo build --locked --release --manifest-path "$base/overlay-src/Cargo.toml"
if ($LASTEXITCODE) {throw 'Overlay build failed'}
$out = "$base\native\target\release"
& "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:library /optimize+ "/out:$out\desktop-input.dll" "$base\native\DesktopInput.cs"
if ($LASTEXITCODE) {throw 'Input build failed'}
$entries = @{'install.ps1'="$base/install.ps1"; 'README.md'="$base/README.md";'LICENSE'="$base/LICENSE";'THIRD_PARTY_NOTICES.md'="$base/THIRD_PARTY_NOTICES.md"}
foreach ($license in Get-ChildItem "$base/licenses/*/*" -File) { $entries["licenses/$($license.Directory.Name)/$($license.Name)"]=$license.FullName }
$patch = @{}
foreach ($file in $files) {
    $name = Split-Path $file -Leaf
    $source = if ($file.StartsWith('skills/')) { "$base/guides/$name" } else { "$out/$name" }
    if ($name -eq 'cu-overlay.exe') { $source="$base/overlay-src/target/release/cu-overlay.exe" }
    $entries["payload/$name.lab"] = $source
    $patch[$file] = (Get-FileHash -LiteralPath $source).Hash
}
@{main='0.4.3';lab=$version;original=$hash;patch=$patch} | ConvertTo-Json | Set-Content "$out/addon.json" -Encoding utf8
$entries['addon.json']="$out/addon.json"
Write-PluginArchive 'win-x64-addon' $entries $version
$name = "slidehand-lab-$version-win-x64-addon.zip"
"$((Get-FileHash "$base/$name").Hash)  $name" | Set-Content "$base/slidehand-lab-$version-SHA256SUMS.txt" -Encoding ascii
