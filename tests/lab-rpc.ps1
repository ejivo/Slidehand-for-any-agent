function Invoke-LabRpc($method,$params) {
    $line=@{jsonrpc='2.0';id=1;method=$method;params=$params}|ConvertTo-Json -Depth 10 -Compress
    $client.StandardInput.WriteLine($line)
    $pending=$client.StandardOutput.ReadLineAsync()
    if (!$pending.Wait(20000)) {throw 'MCP timeout'}
    $reply=$pending.Result|ConvertFrom-Json
    if ($reply.error -or $reply.id -ne 1) {throw $pending.Result}
    if ($method -eq 'initialize') {return}
    $result=$reply.result.content[0].text|ConvertFrom-Json
    if ($result.error.code -eq 'user_cancelled') {throw 'user_cancelled'}
    $result
}
function Invoke-LabTool($name,$arguments) {
    Invoke-LabRpc 'tools/call' @{name=$name;arguments=$arguments}
}
