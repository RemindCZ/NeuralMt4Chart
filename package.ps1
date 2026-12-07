param([string]$Destination = 'dist\NN-Remind', [string]$BinaryFolder = 'bin')
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot
$binaryRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot $BinaryFolder))
if (-not $binaryRoot.StartsWith(([IO.Path]::GetFullPath($PSScriptRoot) + '\'), [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Binary folder must be inside the project.'
}
$stage = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot $Destination))
if (-not $stage.StartsWith(([IO.Path]::GetFullPath($PSScriptRoot) + '\'), [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Package destination must be inside the project.'
}
if (Test-Path -LiteralPath $stage) { throw 'Package directory already exists; choose a fresh -Destination.' }
New-Item -ItemType Directory -Path $stage -Force | Out-Null
foreach ($dir in @('src','tests','tools','docs','mt5','data','.github')) {
    $sourceRoot = Join-Path $PSScriptRoot $dir
    foreach ($sourceFile in (Get-ChildItem -LiteralPath $sourceRoot -Recurse -File)) {
        $relative = $sourceFile.FullName.Substring($sourceRoot.Length + 1)
        if ($relative -match '(^|[\\/])__pycache__([\\/]|$)' -or $relative -match '\.pyc$') { continue }
        $destinationFile = Join-Path (Join-Path $stage $dir) $relative
        New-Item -ItemType Directory -Path (Split-Path -Parent $destinationFile) -Force | Out-Null
        Copy-Item -LiteralPath $sourceFile.FullName -Destination $destinationFile
    }
}
foreach ($file in @('NeuralMT4chart.lpr','NeuralMT4chart.lpi','NeuralMT4chart.ico','app.rc','app.res','app.manifest',
    'build.ps1','build-lstm.ps1','build-autopilot.ps1','package.ps1','update-mt5-templates.ps1','THIRD_PARTY.txt','NN-Remind-LIVE.cmd',
    'README.md','AUTHORS.txt','.gitignore','.gitattributes')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $stage
}
New-Item -ItemType Directory -Path (Join-Path $stage 'bin\win32-cpu'),(Join-Path $stage 'external\MQL5GPULibrary_LSTM') -Force | Out-Null
foreach ($file in @('NeuralMT4chart.exe','MQL5GPULibrary_LSTM.dll','core_tests.exe','live_probe.exe',
    'autotrain.exe','strategy_export.exe','strategy_report.exe','walkforward.exe')) {
    Copy-Item -LiteralPath (Join-Path $binaryRoot $file) -Destination (Join-Path $stage 'bin')
}
Copy-Item -LiteralPath (Join-Path $binaryRoot 'win32-cpu\NeuralMT4chart.exe') -Destination (Join-Path $stage 'bin\win32-cpu')
# Export only versioned upstream sources. Test-terminal files and account stores stay out.
$vendor = Join-Path $stage 'external\MQL5GPULibrary_LSTM'
$vendorRoot = Join-Path $PSScriptRoot 'external\MQL5GPULibrary_LSTM'
if (Test-Path -LiteralPath (Join-Path $vendorRoot '.git')) {
    $tracked = git -C $vendorRoot ls-files
    if ($LASTEXITCODE -ne 0) { throw 'Cannot list upstream source files.' }
} else {
    $tracked = Get-ChildItem -LiteralPath $vendorRoot -Recurse -File | ForEach-Object {
        $_.FullName.Substring($vendorRoot.Length + 1).Replace('\','/')
    }
}
foreach ($relative in $tracked) {
    if ($relative -match '^(Relasex64|models|studio)/' -or $relative -match '\.(gif|pdf|ex5|dll|lib|exp|obj|exe)$') { continue }
    $source = Join-Path (Join-Path $PSScriptRoot 'external\MQL5GPULibrary_LSTM') $relative
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { continue }
    $target = Join-Path $vendor $relative
    New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
    Copy-Item -LiteralPath $source -Destination $target
}
$zip = $stage + '.zip'
if (Test-Path -LiteralPath $zip) { throw 'Archive already exists.' }
Compress-Archive -LiteralPath $stage -DestinationPath $zip -CompressionLevel Optimal
Get-FileHash -LiteralPath $zip -Algorithm SHA256 | Format-List
