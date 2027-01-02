$expected = Import-PowerShellDataFile -LiteralPath "$PSScriptRoot/gpu-hashes.psd1"
$gpuVersions = Import-PowerShellDataFile -LiteralPath "$PSScriptRoot/gpu-versions.psd1"
$keys = [string[]]$expected.Keys
[Array]::Sort($keys,[StringComparer]::Ordinal)
$index = ($keys | ForEach-Object { "$_ $($expected[$_].ToUpperInvariant())" }) -join "`n"
$fingerprint = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($index)))
$gpuVersion = $gpuVersions[$fingerprint]
if ($gpuVersion -notmatch '^\d+\.\d+\.\d+$' -or @($gpuVersions.Keys | Where-Object { $gpuVersions[$_] -eq $gpuVersion }).Count -ne 1) {
    throw "Register a unique GPU version for $fingerprint in gpu-versions.psd1"
}
