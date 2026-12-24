$ErrorActionPreference = "Stop"
$repo = (Get-Location).Path
$guid = "7f1c2b9e-0b7e-4c55-9a53-0d5b1f3c8a11"
$name = "EB Docs App"
$failed = $false
function Check($label, $ok) { if ($ok) { "ok:   $label" } else { "FAIL: $label"; $script:failed = $true } }

# the scripts exactly as published, with the placeholders filled in
$md = Get-Content -Raw website/docs/nsis.md
$blocks = [regex]::Matches($md, '(?s)```powershell\r?\n(.*?)```') | ForEach-Object { $_.Groups[1].Value }
$work = Join-Path $env:RUNNER_TEMP "docs-scripts"; New-Item -ItemType Directory $work | Out-Null
$detect = Join-Path $work "detect.ps1"; $uninstall = Join-Path $work "uninstall.ps1"
($blocks | Where-Object { $_ -match '-as \[version\]' }).Replace("<GUID>", $guid) | Set-Content $detect
($blocks | Where-Object { $_ -match 'OpenBaseKey' }).Replace("<GUID>", $guid).Replace("Uninstall My App.exe", "Uninstall $name.exe") | Set-Content $uninstall

function Build($arch, $targets) {
  $dir = Join-Path $work "app-$arch"; New-Item -ItemType Directory $dir | Out-Null
  '{"name":"eb-docs-app","version":"1.2.3","description":"docs check","author":"Test","main":"index.js"}' | Set-Content "$dir/package.json"
  'require("electron").app.quit()' | Set-Content "$dir/index.js"
  @{ appId = "org.example.eb-docs-app"; productName = $name; electronVersion = "42.4.0"; compression = "store"; nativeModules = @{ npmRebuild = $false }
     win = @{ target = $targets }; nsis = @{ guid = $guid; oneClick = $true; perMachine = $true }
     msiWrapped = @{ perMachine = $true; wrappedInstallerArgs = "/S"; artifactName = '${productName} Setup ${version}.${ext}' } } | ConvertTo-Json -Depth 6 | Set-Content "$dir/builder.json"
  node "$repo/packages/electron-builder/cli.js" --win "--$arch" --projectDir $dir --config "$dir/builder.json" --publish never | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "build $arch failed" }
  $dir
}
$shells = [ordered]@{
  "Windows PowerShell 64-bit" = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
  "Windows PowerShell 32-bit" = "$env:WINDIR\SysWOW64\WindowsPowerShell\v1.0\powershell.exe"
  "PowerShell 7" = (Get-Command pwsh).Source
}
function Run($exe, $file) { $o = & $exe -NoProfile -ExecutionPolicy Bypass -File $file 2>&1; $c = $LASTEXITCODE; if ($o) { Write-Host "      $o" }; $c }

$dirs = @{ x64 = (Build x64 @("nsis", "msiWrapped")); ia32 = (Build ia32 @("nsis")) }
foreach ($arch in "x64", "ia32") {
  $setup = Join-Path $dirs[$arch] "dist\$name Setup 1.2.3.exe"
  $root = if ($arch -eq "x64") { $env:ProgramFiles } else { ${env:ProgramFiles(x86)} }
  $exe = Join-Path $root "$name\$name.exe"
  foreach ($shell in $shells.Keys) {
    $p = Start-Process $setup -ArgumentList "/S" -Wait -PassThru
    Check "$arch installed to $exe ($($p.ExitCode))" (Test-Path $exe)
    $is32 = $shell -match "32-bit"
    $expected = if (($arch -eq "ia32") -eq $is32) { 0 } else { 1 }
    $code = Run $shells[$shell] $detect
    Check "$arch detection, $shell, exit $code, documented $expected" ($code -eq $expected)
    $code = Run $shells[$shell] $uninstall
    Check "$arch uninstall, $shell, exit $code" ($code -eq 0)
    Check "$arch app removed when the script returns" (-not (Test-Path $exe))
    $left = @("HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$guid", "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$guid") | Where-Object { Test-Path $_ }
    Check "$arch registration removed" (-not $left)
    $code = Run $shells[$shell] $uninstall
    Check "$arch uninstall when not installed, exit $code" ($code -eq 1)
  }
}

# msi-wrapped.md: the wrapper is not registered as an installed product
$msi = Get-ChildItem "$($dirs.x64)\dist\*.msi" | Select-Object -First 1
$exe = Join-Path $env:ProgramFiles "$name\$name.exe"
function Products { $i = New-Object -ComObject WindowsInstaller.Installer; foreach ($c in $i.Products) { try { $n = $i.ProductInfo($c, "ProductName") } catch { $n = "?" }; if ($n -like "*$name*") { "$c $n" } } }
$p = Start-Process msiexec -ArgumentList "/i `"$($msi.FullName)`" /qn /norestart /l*v `"$work\wrapped.log`"" -Wait -PassThru
for ($i = 0; $i -lt 60 -and -not (Test-Path $exe); $i++) { Start-Sleep 1 }
Check "wrapper installs the app with /S, exit $($p.ExitCode)" (($p.ExitCode -eq 0) -and (Test-Path $exe))
Start-Sleep 5
$products = @(Products)
Check "wrapper is not a registered product: [$products]" ($products.Count -eq 0)
$p = Start-Process msiexec -ArgumentList "/x `"$($msi.FullName)`" /qn /norestart" -Wait -PassThru
Start-Sleep 5
Check "msiexec /x of the wrapper leaves the app installed, exit $($p.ExitCode)" (Test-Path $exe)
$code = Run $shells["Windows PowerShell 32-bit"] $uninstall
Check "NSIS uninstall after the wrapper, exit $code" (($code -eq 0) -and -not (Test-Path $exe))
if ($failed) { exit 1 }
