param([string]$Baseline, [string]$Candidate,[switch]$Small)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (!$Baseline) { $Baseline = "$root/slidehand-0.4.1-win-x64.zip" }
$dir = "$root/native/target/ocr-test-$([guid]::NewGuid().ToString('N'))"
Expand-Archive -LiteralPath $Baseline -DestinationPath "$dir/old"
& "$PSScriptRoot/addon.ps1" -Archive $Candidate -Destination "$dir/new"
Add-Type -AssemblyName System.Drawing
$before = $env:ACU_HOME
try {
    $env:ACU_HOME = "$dir/state"
    $sizes=10,13,18,26
    $palette=@(@(255,15),@(24,245),@(222,182))
    if ($Small) {$sizes=9,11,12,14; $palette=@(@(235,215),@(40,65),@(255,15))}
    $results = foreach ($size in $sizes) {
        foreach ($colors in $palette) {
            foreach ($label in 'Save Changes','检查更新','Status 123','文件管理') {
                $bitmap = [Drawing.Bitmap]::new(480,220)
                $g = [Drawing.Graphics]::FromImage($bitmap)
                $font = [Drawing.Font]::new('Microsoft YaHei UI',$size,[Drawing.GraphicsUnit]::Pixel)
                $bg,$fg = $colors
                $brush = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb($fg,$fg,$fg))
                try {
                    $g.Clear([Drawing.Color]::FromArgb($bg,$bg,$bg))
                    $g.TextRenderingHint = [Drawing.Text.TextRenderingHint]::AntiAliasGridFit
                    $width = $g.MeasureString($label,$font).Width
                    $g.DrawString($label,$font,$brush,[single](240-$width/2),[single]10)
                    $bitmap.Save("$dir/sample.png",[Drawing.Imaging.ImageFormat]::Png)
                } finally { $brush.Dispose(); $font.Dispose(); $g.Dispose(); $bitmap.Dispose() }
                foreach ($version in 'old','new') {
                    $answer = & "$dir/$version/cu.exe" analyze --file "$dir/sample.png" --llm | ConvertFrom-Json
                    if (!$answer.ok) { throw ($answer | ConvertTo-Json) }
                    $v = $answer.vision
                    $matched = if ($null -ne $answer.vision) {
                        @($v.text + $v.buttons | Where-Object { $_.text -ceq $label -and [Math]::Abs($_.center[0]-240) -lt 15 -and $_.center[1] -lt 45 }).Count
                    } elseif ($null -ne $answer.state) {
                        $v = $answer.state
                        @(@($v.text) + @($v.buttons) | Where-Object { $_ -and $_[0] -ceq $label -and [Math]::Abs($_[1]-240) -lt 15 -and $_[2] -lt 45 }).Count
                    } else { throw "Unrecognized OCR response from $version" }
                    [pscustomobject]@{Version=$version;Size=$size;Label=$label;Background=$bg;Exact=($matched -eq 1);Report=($matched -eq 1 -and $v.next -eq 'report');Ms=$answer.elapsed_ms[0];Raw=($v.text|ConvertTo-Json -Compress)}
                }
            }
        }
    }
    $results | Export-Csv "$dir/results.csv"
    foreach($version in 'old','new'){
        $data=@($results | Where-Object Version -eq $version)
        $hits=@($data | Where-Object Exact).Count
        $reports=@($data | Where-Object Report).Count
        $ms=($data.Ms | Sort-Object)[[int]($data.Count/2)]
        "$version exact $hits/$($data.Count), median $ms ms"
    }
    "Report-only correct $reports/$($data.Count), $dir/results.csv"
    if (!$Small -and $reports * 100 -lt 65 * $data.Count) { throw 'Offline report target missed' }
} finally { $env:ACU_HOME = $before }
