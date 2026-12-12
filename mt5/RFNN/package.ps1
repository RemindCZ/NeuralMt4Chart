param(
    [string]$DllPath = (Join-Path $PSScriptRoot 'MQL5GPULibrary_LSTM.dll'),
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '..\..\dist')
)
$ErrorActionPreference = 'Stop'
$version = '2.0.0'
$artifactName = "RFNN-Remind-MT5-$version"
$expectedDll = '839A8715BDD50BF9814C5B61043A92E2351D805120DA2214F65DEE655657E5C0'
if ((Get-FileHash -LiteralPath $DllPath -Algorithm SHA256).Hash -ne $expectedDll) {
    throw 'The DLL does not match the tested 2.3.0 build.'
}
$binary = Join-Path $PSScriptRoot 'RFNN_Remind.ex5'
foreach ($source in @('RFNN_Remind.mq5','RFNN_RemindCore.mqh','MQL5GPULibrary.mqh')) {
    if ((Get-Item -LiteralPath $binary).LastWriteTimeUtc -lt (Get-Item -LiteralPath (Join-Path $PSScriptRoot $source)).LastWriteTimeUtc) {
        throw 'Compile RFNN_Remind.mq5 in MetaEditor before packaging.'
    }
}
$report = Join-Path $PSScriptRoot 'verification\native-mt5-report.txt'
if ((Get-Content -LiteralPath $report -Tail 1) -ne 'RESULT checks=108 failures=0') {
    throw 'The native verification report is incomplete or failed.'
}
$output = [IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Path $output -Force | Out-Null
$stage = Join-Path $output ($artifactName + '-stage-' + [guid]::NewGuid().ToString('N'))
$indicator = Join-Path $stage 'MQL5\Indicators\RFNN'
New-Item -ItemType Directory -Path $indicator -Force | Out-Null
foreach ($name in @('RFNN_Remind.mq5','RFNN_Remind.ex5','RFNN_RemindCore.mqh','MQL5GPULibrary.mqh','LICENSE_DLL.txt')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $indicator $name)
}
Copy-Item -LiteralPath $DllPath -Destination (Join-Path $indicator 'MQL5GPULibrary_LSTM.dll')
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'README.cs.md') -Destination (Join-Path $stage 'README.cs.md')
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'verification') -Destination (Join-Path $stage 'verification') -Recurse
$hashLines = Get-ChildItem -LiteralPath $stage -Recurse -File | Sort-Object FullName | ForEach-Object {
    $relative = $_.FullName.Substring($stage.Length + 1).Replace('\','/')
    (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() + '  ' + $relative
}
$hashLines | Set-Content -LiteralPath (Join-Path $stage 'SHA256SUMS.txt') -Encoding ascii
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath (Join-Path $output ($artifactName + '.zip')) -Force
Get-FileHash -LiteralPath (Join-Path $output ($artifactName + '.zip')) -Algorithm SHA256
