$ErrorActionPreference = 'Stop'
foreach ($part in @('Core','Policy','Indicator')) {
    $source = Join-Path $PSScriptRoot ('mt5\NeuralPredictor' + $part + '.mqh')
    $target = Join-Path $PSScriptRoot ('src\rf_mt5_' + $part.ToLowerInvariant() + '.inc')
    $lines = [IO.File]::ReadAllLines($source) | ForEach-Object { "S.Add('" + $_.Replace("'", "''") + "');" }
    [IO.File]::WriteAllLines($target, $lines, (New-Object Text.UTF8Encoding($false)))
}
