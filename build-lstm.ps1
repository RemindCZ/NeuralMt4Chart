param([string]$CudaArchitecture='86')
$ErrorActionPreference='Stop'
Set-Location -LiteralPath $PSScriptRoot
$source=Join-Path $PSScriptRoot 'external\MQL5GPULibrary_LSTM'
if(-not(Test-Path -LiteralPath (Join-Path $source 'kernel.cu'))){throw 'Fetch the pinned external/MQL5GPULibrary_LSTM source first.'}
cmake -S $source -B 'build\cuda' -G 'Visual Studio 17 2022' -A x64 -DDN_BUILD_CUDA=ON -DBUILD_TESTING=OFF "-DCMAKE_CUDA_ARCHITECTURES=$CudaArchitecture"
if($LASTEXITCODE -ne 0){throw 'CUDA configuration failed.'}
cmake --build 'build\cuda' --config Release --target MQL5GPULibrary_LSTM --parallel 4
if($LASTEXITCODE -ne 0){throw 'CUDA library build failed.'}
Copy-Item -LiteralPath 'build\cuda\Release\MQL5GPULibrary_LSTM.dll' -Destination 'bin\MQL5GPULibrary_LSTM.dll' -Force
Write-Output 'Built bin/MQL5GPULibrary_LSTM.dll. The CUDA and NVIDIA runtimes must be installed.'
