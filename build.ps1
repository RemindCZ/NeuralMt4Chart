param([string]$LazarusRoot = '', [switch]$Tests, [switch]$DebugBuild, [switch]$TraceBuild, [string]$OutputFolder = 'bin')
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot
& (Join-Path $PSScriptRoot 'update-mt5-templates.ps1')
if (-not $LazarusRoot) {
    foreach ($candidate in @('H:\lazarus','G:\lazarus','C:\lazarus')) {
        if (Test-Path -LiteralPath (Join-Path $candidate 'lcl')) { $LazarusRoot = $candidate; break }
    }
}
if (-not $LazarusRoot) { throw 'Supply -LazarusRoot pointing to a Lazarus installation.' }
$compiler = Get-ChildItem -LiteralPath (Join-Path $LazarusRoot 'fpc') -Recurse -Filter 'ppc386.exe' | Select-Object -First 1
$target = 'i386-win32'
if (-not $compiler) {
    $compiler = Get-ChildItem -LiteralPath (Join-Path $LazarusRoot 'fpc') -Recurse -Filter 'ppcx64.exe' | Select-Object -First 1
    $target = 'x86_64-win64'
}
if (-not $compiler) { throw 'Bundled FPC compiler not found.' }
$compilerBin = $compiler.DirectoryName
$fpcRoot = Split-Path -Parent (Split-Path -Parent $compilerBin)
$outputDir = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot $OutputFolder))
$unitDir = Join-Path $PSScriptRoot ('build\' + $target + $(if ($DebugBuild) { '-debug' } else { '-release' }))
New-Item -ItemType Directory -Path $outputDir,$unitDir -Force | Out-Null
$rtlArgs = @(('-Fu' + (Join-Path $fpcRoot ('units\' + $target + '\*'))))
$argsCommon = @('-n','-B','-Mobjfpc','-Sh',('-FD' + $compilerBin),
    ('-Fu' + (Join-Path $PSScriptRoot 'src')), ('-FU' + $unitDir), ('-FE' + $outputDir))
if ($DebugBuild) { $argsCommon += @('-O1','-gl','-Cr','-Co','-Ci') }
elseif ($TraceBuild) { $argsCommon += @('-O2','-gl') }
else { $argsCommon += @('-O2','-Xs') }
if ($Tests) {
    & $compiler.FullName @argsCommon @rtlArgs 'tests\core_tests.lpr'
    if ($LASTEXITCODE -ne 0) { throw 'Test compilation failed.' }
    & (Join-Path $outputDir 'core_tests.exe')
    if ($LASTEXITCODE -ne 0) { throw 'Core tests failed.' }
}
& (Join-Path $compilerBin 'windres.exe') ('--preprocessor=' + (Join-Path $compilerBin 'cpp.exe')) '-i' 'app.rc' '-o' 'app.res' '-O' 'res'
if ($LASTEXITCODE -ne 0) { throw 'Windows resource compilation failed.' }
$guiArgs = $argsCommon + @('-WG','-dLCL','-dLCLwin32',
    ('-Fu' + (Join-Path $LazarusRoot ('lcl\units\' + $target))),
    ('-Fu' + (Join-Path $LazarusRoot ('lcl\units\' + $target + '\win32'))),
    ('-Fu' + (Join-Path $LazarusRoot ('components\lazutils\lib\' + $target))),
    ('-Fu' + (Join-Path $LazarusRoot ('packager\units\' + $target))),
    ('-Fi' + (Join-Path $PSScriptRoot 'src')))
& $compiler.FullName @guiArgs @rtlArgs 'NeuralMT4chart.lpr'
if ($LASTEXITCODE -ne 0) { throw 'Application compilation failed.' }
Write-Output ('Built: ' + (Join-Path $outputDir 'NeuralMT4chart.exe'))
