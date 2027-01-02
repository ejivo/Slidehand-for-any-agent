function Write-PluginArchive([string]$platform,[hashtable]$entries,[string]$release,[string]$product='slidehand-lab',[string]$OutputDirectory=$PSScriptRoot) {
    if ($product -eq 'slidehand-lab' -and $platform -in @('win-x64', 'macos-source')) {
        $license = Get-Item -LiteralPath "$PSScriptRoot/LICENSE" -ErrorAction Stop
        if (!$license.Length) { throw 'Empty Slidehand LICENSE' }
        $entries['LICENSE'] = $license.FullName
    }
    $dst = Join-Path $OutputDirectory "$product-$release-$platform.zip"
    $tmp = "$dst.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        $z = [IO.Compression.ZipFile]::Open($tmp,[IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($key in ($entries.Keys | Sort-Object)) {
                $level = if ($key.EndsWith('.whl')) { 'NoCompression' } else { 'Optimal' }
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z,$entries[$key],$key,$level)
            }
        } finally { $z.Dispose() }
        $z = [IO.Compression.ZipFile]::OpenRead($tmp)
        try {
            if ($z.Entries.Count -ne $entries.Count) { throw "Incomplete archive: $dst" }
            foreach ($key in $entries.Keys) {
                $stream = $z.GetEntry($key).Open()
                try {
                    if ((Get-FileHash -InputStream $stream).Hash -ne (Get-FileHash -LiteralPath $entries[$key]).Hash) {
                        throw "Archive SHA-256 mismatch: $key"
                    }
                } finally { $stream.Dispose() }
            }
        } finally { $z.Dispose() }
        [IO.File]::Move($tmp,$dst,$true)
    } finally { [IO.File]::Delete($tmp) }
    Get-Item -LiteralPath $dst | Select-Object Name,Length
}
