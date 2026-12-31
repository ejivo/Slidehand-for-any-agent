$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$manifest = Join-Path $root 'native/Cargo.toml'
& cargo test --release --locked --manifest-path $manifest --bin cu --no-run
if ($LASTEXITCODE) { throw 'Build failed' }
& cargo build --release --locked --manifest-path "$root/overlay-src/Cargo.toml"
if ($LASTEXITCODE) { throw 'Overlay build failed' }
$lab = Join-Path $root "native/target/lab-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path "$lab/bin" | Out-Null
Copy-Item -LiteralPath "$root/overlay-src/target/release/cu-overlay.exe" -Destination "$lab/bin"
$previousHome = $env:ACU_HOME
$env:ACU_HOME = $lab
$prior = $env:SLIDEHAND_LAB_HWND
$fixture = $null
try {
    $compiler = "$env:SystemRoot/Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    & $compiler /nologo /target:winexe /reference:System.Windows.Forms.dll /reference:System.Drawing.dll "/out:$lab\fixture.exe" "$PSScriptRoot\UiaLab.cs"
    if ($LASTEXITCODE) { throw 'Fixture build failed' }
    $fixture = [Diagnostics.Process]::Start("$lab/fixture.exe")
    for ($i=0; $i -lt 100 -and !(Test-Path "$lab/hwnd"); $i++) { Start-Sleep -Milliseconds 40 }
    $env:SLIDEHAND_LAB_HWND = Get-Content -LiteralPath "$lab/hwnd" -Raw
    & cargo test --release --locked --manifest-path $manifest --bin cu compare_uia -- --ignored --nocapture
    if ($LASTEXITCODE) { throw 'UIA comparison failed' }
} finally {
    if ($fixture -and !$fixture.HasExited) { $fixture.Kill() }
    $env:SLIDEHAND_LAB_HWND = $prior
    $env:ACU_HOME = $previousHome
}
