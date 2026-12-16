# Builds Thozha-Beta2-Setup.exe on Windows 11 x64.
# Prerequisites (install yourself; nothing is installed by this script):
#   - Rust (rustup, target x86_64-pc-windows-msvc) + Visual Studio Build Tools (C++ workload)
#   - .NET 8 SDK
#   - Inno Setup 6 (iscc.exe on PATH or default install path)
# Usage:  powershell -ExecutionPolicy Bypass -File commercial\windows\build.ps1
$ErrorActionPreference = 'Stop'
$root = Resolve-Path "$PSScriptRoot\.."
$win  = "$PSScriptRoot\Thozha.Windows"
$out  = "$PSScriptRoot\dist"

Write-Host "==> Rust core (release, MSVC)"
Push-Location "$root\core-rs"
cargo build --release --target x86_64-pc-windows-msvc
if ($LASTEXITCODE) { throw "cargo build failed" }
Pop-Location
New-Item -ItemType Directory -Force "$win\native" | Out-Null
Copy-Item "$root\core-rs\target\x86_64-pc-windows-msvc\release\thozha_core.dll" "$win\native\thozha_core.dll" -Force

Write-Host "==> WPF app (self-contained, single file)"
dotnet publish "$win\Thozha.Windows.csproj" -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -o "$out\app"
if ($LASTEXITCODE) { throw "dotnet publish failed" }
Copy-Item "$win\native\thozha_core.dll" "$out\app\thozha_core.dll" -Force
Copy-Item "$root\THIRD_PARTY_COMPONENTS.md" "$out\app\" -Force
Copy-Item "$root\licenses" "$out\app\licenses" -Recurse -Force

Write-Host "==> Installer (Inno Setup)"
$iscc = (Get-Command iscc.exe -ErrorAction SilentlyContinue).Source
if (-not $iscc) { $iscc = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe" }
if (-not (Test-Path $iscc)) { throw "Inno Setup 6 not found. Install it from jrsoftware.org, then re-run." }
& $iscc "$PSScriptRoot\installer\thozha.iss" "/DSourceDir=$out\app" "/DOutDir=$out"
if ($LASTEXITCODE) { throw "iscc failed" }
Get-FileHash "$out\Thozha-Beta2-Setup.exe" -Algorithm SHA256 | ForEach-Object { "$($_.Hash.ToLower())  Thozha-Beta2-Setup.exe" } | Set-Content "$out\Thozha-Beta2-Setup.exe.sha256"
Write-Host "Built $out\Thozha-Beta2-Setup.exe"
Write-Host "Unsigned: SmartScreen will warn. Sign with signtool using your own certificate before distribution."
