param([string]$CudaArchitecture='86', [string]$OutputFolder='bin')
$ErrorActionPreference='Stop'
Set-Location -LiteralPath $PSScriptRoot
$source=Join-Path $PSScriptRoot 'external\MQL5GPULibrary_LSTM'
if(-not(Test-Path -LiteralPath (Join-Path $source 'kernel.cu'))){throw 'Fetch the pinned external/MQL5GPULibrary_LSTM source first.'}
cmake -S $source -B 'build\cuda' -G 'Visual Studio 17 2022' -A x64 -DDN_BUILD_CUDA=ON -DBUILD_TESTING=OFF "-DCMAKE_CUDA_ARCHITECTURES=$CudaArchitecture"
if($LASTEXITCODE -ne 0){throw 'CUDA configuration failed.'}
cmake --build 'build\cuda' --config Release --target MQL5GPULibrary_LSTM --parallel 4
if($LASTEXITCODE -ne 0){throw 'CUDA library build failed.'}
New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null
Copy-Item -LiteralPath 'build\cuda\Release\MQL5GPULibrary_LSTM.dll' -Destination (Join-Path $OutputFolder 'MQL5GPULibrary_LSTM.dll') -Force
Write-Output ('Built ' + (Join-Path $OutputFolder 'MQL5GPULibrary_LSTM.dll'))
