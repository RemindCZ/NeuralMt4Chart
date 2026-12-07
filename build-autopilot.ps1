param([string]$LazarusRoot='H:\lazarus',[string]$OutputFolder='bin\autopilot-dev',[switch]$Tests,[switch]$DebugBuild)
$ErrorActionPreference='Stop'
Set-Location -LiteralPath $PSScriptRoot
$compiler=Get-ChildItem -LiteralPath (Join-Path $LazarusRoot 'fpc') -Recurse -Filter ppcx64.exe | Select-Object -First 1
$target='x86_64-win64'
if (-not $compiler) { $compiler=Get-ChildItem -LiteralPath (Join-Path $LazarusRoot 'fpc') -Recurse -Filter ppc386.exe | Select-Object -First 1; $target='i386-win32' }
if (-not $compiler) { throw 'FPC not found' }
$compilerBin=$compiler.DirectoryName
$fpcRoot=Split-Path -Parent (Split-Path -Parent $compilerBin)
$outputDir=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot $OutputFolder))
$unitDir=Join-Path $PSScriptRoot ('build\autopilot-'+$target+$(if($DebugBuild){'-debug'}else{'-release'}))
New-Item -ItemType Directory -Path $outputDir,$unitDir -Force | Out-Null
$compilerArgs=@('-n','-B','-Mobjfpc','-Sh',('-FD'+$compilerBin),('-Fu'+(Join-Path $fpcRoot ('units\'+$target+'\*'))),'-Fusrc',('-FU'+$unitDir),('-FE'+$outputDir))
if($DebugBuild){$compilerArgs+=@('-O1','-gl','-Cr','-Co','-Ci')}else{$compilerArgs+=@('-O2','-Xs')}
if($Tests){
  & $compiler.FullName @compilerArgs 'tests\strategy_tests.lpr'
  if($LASTEXITCODE -ne 0){throw 'Strategy tests compilation failed'}
  & (Join-Path $outputDir 'strategy_tests.exe')
  if($LASTEXITCODE -ne 0){throw 'Strategy tests failed'}
    & $compiler.FullName @compilerArgs 'tests\walkforward_tests.lpr'
    if($LASTEXITCODE -ne 0){throw 'Walk-forward tests compilation failed'}
    & (Join-Path $outputDir 'walkforward_tests.exe')
    if($LASTEXITCODE -ne 0){throw 'Walk-forward tests failed'}
}
& $compiler.FullName @compilerArgs 'tools\autotrain.lpr'
if($LASTEXITCODE -ne 0){throw 'Autonomous trainer compilation failed'}
Write-Output ('Built: '+(Join-Path $outputDir 'autotrain.exe'))
& $compiler.FullName @compilerArgs 'tools\strategy_export.lpr'
if($LASTEXITCODE -ne 0){throw 'Strategy exporter compilation failed'}
& $compiler.FullName @compilerArgs 'tools\strategy_report.lpr'
if($LASTEXITCODE -ne 0){throw 'Strategy report compilation failed'}
& $compiler.FullName @compilerArgs 'tools\walkforward.lpr'
if($LASTEXITCODE -ne 0){throw 'Walk-forward trainer compilation failed'}
