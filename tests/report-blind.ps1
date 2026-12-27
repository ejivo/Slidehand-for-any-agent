param([string]$Folder, [string[]]$Answers, [int[]]$Images=@())
$ErrorActionPreference='Stop'
if ($Folder) {
    $key = Get-Content -LiteralPath "$Folder/answers.json" -Raw | ConvertFrom-Json
    if ($Answers.Count -ne $key.Count) { throw 'Expected one answer per case' }
    $correct = 0
    $report = 0
    for ($i=0; $i -lt $key.Count; $i++) {
        if ($Answers[$i] -ceq $key[$i]) {
            $correct++
            if (($i+1) -notin $Images) { $report++ }
        } else { "Mismatch on case $($i+1)" }
    }
    "Correct $correct/$($key.Count), correct without image $report/$($key.Count)"
    return
}
Add-Type -AssemblyName System.Drawing
$root = Split-Path -Parent $PSScriptRoot
$dir = "$root/native/target/blind-$([guid]::NewGuid().ToString('N'))"
[void][IO.Directory]::CreateDirectory($dir)
$dir
$key = foreach ($i in 1..12) {
    $bmp=[Drawing.Bitmap]::new(510,300)
    $g=[Drawing.Graphics]::FromImage($bmp)
    $font=[Drawing.Font]::new('Microsoft YaHei UI',(16+($i%4)*3),[Drawing.GraphicsUnit]::Pixel)
    try {
        $g.Clear([Drawing.Color]::White)
        if ($i -le 10) {
            $labels = if ($i -le 8) { @('Files','Tasks','Notes','Teams') } else { @('Tasks','Tasks','Notes','Teams') }
            $values = 1..4 | ForEach-Object { Get-Random -Minimum 100 -Maximum 999 }
            foreach ($j in 0..3) {
                $g.DrawString("$($labels[$j])   $($values[$j])",$font,[Drawing.Brushes]::Black,30,(18+60*$j))
            }
            $q = if ($i -le 8) { "Value for $($labels[$i%4])" } else { 'Value for upper Tasks' }
            if ($i -le 8) { [string]$values[$i%4] } else { [string]$values[0] }
        } else {
            $q = 'Color of the circle'
            $color = Get-Random -InputObject @('Blue','Green','Red','Black')
            $g.FillEllipse([Drawing.Brushes]::$color,140,50,160,160)
            $color
        }
        $bmp.Save("$dir/$i.png",[Drawing.Imaging.ImageFormat]::Png)
    } finally { $font.Dispose(); $g.Dispose(); $bmp.Dispose() }
    $answer = & "$root/cu.exe" analyze --file "$dir/$i.png" --llm | ConvertFrom-Json
    Write-Host "$i $q" ($answer.state | Select-Object next,text,buttons | ConvertTo-Json -Depth 5 -Compress)
}
$key | ConvertTo-Json | Set-Content -LiteralPath "$dir/answers.json"
