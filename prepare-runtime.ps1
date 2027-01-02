#requires -Version 7.4
$ErrorActionPreference='Stop'
$tag='b13895'
$name="llama-$tag-bin-win-vulkan-x64.zip"
$dest=Join-Path $PSScriptRoot "runtime/$tag"
$archive=Join-Path $PSScriptRoot "target/$name"
[void][IO.Directory]::CreateDirectory((Split-Path $archive))
if (!(Test-Path -LiteralPath $archive)) {
    Invoke-WebRequest -Uri "https://github.com/ggml-org/llama.cpp/releases/download/$tag/$name" -OutFile $archive
}
if ((Get-FileHash -LiteralPath $archive).Hash -ne '6AC73346EB5F5F1B561EA5E15E33F1DB6199EA00D85C093D8BA399024A752C40') {
    throw 'Unexpected runtime SHA256'
}
Expand-Archive -LiteralPath $archive -DestinationPath $dest -Force
Get-ChildItem -LiteralPath $dest -Filter llama-server.exe -Recurse | Select-Object FullName
