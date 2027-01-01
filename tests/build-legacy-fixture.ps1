param([Parameter(Mandatory)][string]$Fixture)
$ErrorActionPreference = 'Stop'
$revision = '729ee73f1d6331b1fe9cba70ccbc7c785661154c'
$expected = '4ABD1C0004B0939CEBACF13EDAB7CCF87C82F95878AB36E470AF2E45B29C5378'
$source = Join-Path ([IO.Path]::GetTempPath()) "fixture-$([guid]::NewGuid()).cs"
try {
    if (Get-Command git -ErrorAction SilentlyContinue) {
        $lines = git -C $PSScriptRoot cat-file blob "${revision}:tests/NativeInputFixture.cs" 2>$null
        if ($LASTEXITCODE -eq 0) {
            [IO.File]::WriteAllText($source, ($lines -join "`n") + "`n")
        }
    }
    if (!(Test-Path -LiteralPath $source) -or (Get-FileHash $source).Hash -ne $expected) {
        Invoke-WebRequest -UseBasicParsing -Uri "https://raw.githubusercontent.com/ejivo/Slidehand-for-any-agent/$revision/tests/NativeInputFixture.cs" -OutFile $source
    }
    if ((Get-FileHash $source).Hash -ne $expected) { throw 'Unexpected fixture source hash' }
    $compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    & $compiler /nologo /target:winexe /reference:System.Windows.Forms.dll /reference:System.Drawing.dll "/out:$Fixture" $source
    if ($LASTEXITCODE) { throw 'Fixture compilation failed' }
} finally {
    Remove-Item -LiteralPath $source -ErrorAction SilentlyContinue
}
