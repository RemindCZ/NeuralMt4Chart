param(
    [string]$DllPath = (Join-Path $PSScriptRoot 'MQL5GPULibrary_LSTM.dll'),
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '..\..\dist')
)
$ErrorActionPreference = 'Stop'
$name = 'RFNN-Trend-H1-1.0.0'
$bin = Join-Path $PSScriptRoot 'RFNN_Trend_H1.ex5'
if ((Get-FileHash -LiteralPath $DllPath).Hash -ne '839A8715BDD50BF9814C5B61043A92E2351D805120DA2214F65DEE655657E5C0') {
    throw 'Expected REMIND.CZ CUDA DLL 2.3.0.'
}
if ((Get-FileHash -LiteralPath $bin).Hash -ne '6FBDE299D856C3918C6F533F3FCCB8623375D22C952790E3B64793EEA33B7289') {
    throw 'EX5 differs from the tested build. Run native verification before updating the checksum.'
}
$results = Join-Path $PSScriptRoot 'trend-results'
if ((Get-Content -LiteralPath (Join-Path $results 'native-report.txt') -Tail 1) -ne 'RESULT checks=17 failures=0') {
    throw 'Missing native verification.'
}
$plan = Get-Content -LiteralPath (Join-Path $results 'plan.json') -Raw | ConvertFrom-Json
if ((Get-FileHash -LiteralPath (Join-Path $PSScriptRoot 'RFNN_Trend.weights')).Hash -ne $plan.weights_sha256) {
    throw 'Weights differ from frozen plan.'
}
$output = [IO.Path]::GetFullPath($OutputDirectory)
$stage = Join-Path $output ($name + '-stage-' + [guid]::NewGuid().ToString('N'))
$indicator = Join-Path $stage 'MQL5\Indicators\RFNN'
$reports = Join-Path $stage 'trend-results'
$tools = Join-Path $stage 'tools'
foreach ($folder in @($indicator,$reports,$tools)) {New-Item -ItemType Directory -Path $folder -Force | Out-Null}
foreach ($file in @('RFNN_Trend_H1.mq5','RFNN_Trend_H1.ex5','RFNN_TrendCore.mqh','RFNN_TrendWeights.mqh',
                     'RFNN_Trend.weights','MQL5GPULibrary.mqh','LICENSE_DLL.txt')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $indicator
}
Copy-Item -LiteralPath $DllPath -Destination (Join-Path $indicator 'MQL5GPULibrary_LSTM.dll')
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'README-Trend.cs.md') -Destination $stage
Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\..\tools\rfnn_paper.py') -Destination $tools
foreach ($file in @('audit.json','daily.csv','equity.png','eur-aud-test.json','native-report.txt',
                     'plan.json','preview.png','screening.csv','ticks.json','training.json')) {
    Copy-Item -LiteralPath (Join-Path $results $file) -Destination $reports
}
$hashes = Get-ChildItem -LiteralPath $stage -Recurse -File | Sort-Object FullName | ForEach-Object {
    (Get-FileHash -LiteralPath $_.FullName).Hash.ToLowerInvariant() + '  ' + $_.FullName.Substring($stage.Length + 1).Replace('\','/')
}
$hashes | Set-Content -LiteralPath (Join-Path $stage 'SHA256SUMS.txt') -Encoding ascii
$zip = Join-Path $output ($name + '.zip')
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip -Force
Get-FileHash -LiteralPath $zip | Format-List Path,Hash
