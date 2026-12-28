$ErrorActionPreference = "Stop"
$root = "C:\ebruc"; New-Item -ItemType Directory -Force $root, "$root\logs" | Out-Null
$repo = (Get-Location).Path
$tpl = "$repo\packages\app-builder-lib\templates\msi\template.xml"
Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" | Format-List EnableLUA, ConsentPromptBehavior*, FilterAdministratorToken | Out-String | Write-Host

# one app per template variant, two versions each
$app = "$root\app"; New-Item -ItemType Directory -Force $app | Out-Null
Set-Content "$app\main.js" "require('electron').app.quit()"
$variants = "pr", "base", "hklm"
$first = $true
foreach ($v in $variants) {
  Copy-Item "$repo\.github\tmp\$v.xml" $tpl -Force
  foreach ($version in "1.0.0", "2.0.0") {
    @{ name = "ebruc-$v"; version = $version; main = "main.js"; description = "t"; author = "t" } | ConvertTo-Json | Set-Content "$app\package.json"
    $cfg = @{ appId = "build.electron.test.ruc.$v"; productName = "EbRuc $v"; electronVersion = "42.4.0"; compression = "store"; publish = $null
      directories = @{ output = "$root\out\$v-$version" }; msi = @{ oneClick = $true; perMachine = $true; runAfterFinish = $false; artifactName = "app.msi" } }
    $cfg | ConvertTo-Json -Depth 5 | Set-Content "$root\cfg.json"
    node "$repo\packages\electron-builder\cli.js" --win msi --x64 --publish never --projectDir $app --config "$root\cfg.json" 2>&1 | Select-Object -Last 4 | Write-Host
    if (-not (Test-Path "$root\out\$v-$version\app.msi")) { throw "no MSI for $v $version" }
  }
}

# a standard user, and AlwaysInstallElevated in both hives
$pw = "Eb!" + [guid]::NewGuid().ToString("N").Substring(0, 12) + "aA1"
$sec = ConvertTo-SecureString $pw -AsPlainText -Force
New-LocalUser ebstd -Password $sec -PasswordNeverExpires | Out-Null
Add-LocalGroupMember -Group "Users" -Member ebstd -ErrorAction SilentlyContinue
$cred = New-Object PSCredential("$env:COMPUTERNAME\ebstd", $sec)
# an administrator whose processes start with a filtered token (UAC on, consent without a prompt)
New-LocalUser ebadm -Password $sec -PasswordNeverExpires | Out-Null
Add-LocalGroupMember -Group "Administrators" -Member ebadm
$credAdm = New-Object PSCredential("$env:COMPUTERNAME\ebadm", $sec)
icacls $root /grant "ebadm:(OI)(CI)M" /T /Q | Out-Null
Start-Process powershell -Credential $credAdm -LoadUserProfile -WorkingDirectory $root -Wait -ArgumentList "-NoProfile", "-Command", "whoami /groups | Out-File $root\logs\adm-token.txt"
Get-Content "$root\logs\adm-token.txt" | Select-String "Mandatory|S-1-5-32-544" | ForEach-Object { $_.Line } | Write-Host
icacls $root /grant "ebstd:(OI)(CI)M" /T /Q | Out-Null
$keep = Start-Process powershell -Credential $cred -LoadUserProfile -WorkingDirectory $root -PassThru -ArgumentList "-NoProfile", "-Command", "Start-Sleep 3000"
Start-Sleep 8
$sid = (Get-LocalUser ebstd).SID.Value
reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows\Installer" /v AlwaysInstallElevated /t REG_DWORD /d 1 /f | Out-Null
reg add "HKU\$sid\SOFTWARE\Policies\Microsoft\Windows\Installer" /v AlwaysInstallElevated /t REG_DWORD /d 1 /f | Out-Null

$results = @()
function Msi([string]$who, [string]$log, [string]$arguments) {
  $a = "$arguments /l*v `"$root\logs\$log.log`""
  $p = if ($who -eq "uac") { Start-Process msiexec.exe -Credential $credAdm -LoadUserProfile -WorkingDirectory $root -PassThru -ArgumentList $a } elseif ($who -eq "std") { Start-Process msiexec.exe -Credential $cred -LoadUserProfile -WorkingDirectory $root -PassThru -ArgumentList $a } else { Start-Process msiexec.exe -PassThru -ArgumentList $a }
  $null = $p.Handle
  if (-not $p.WaitForExit(240000)) { $p.Kill(); return "timeout" }
  return $p.ExitCode
}
function Where-Installed($v) {
  $found = @("C:\ebdirs\$v-custom", "C:\Program Files\EbRuc $v", "C:\Program Files (x86)\EbRuc $v") | Where-Object { Test-Path "$_\EbRuc $v.exe" }
  return ($found -join " + ")
}
function Restricted($log) {
  $t = Get-Content "$root\logs\$log.log" -ErrorAction SilentlyContinue
  $r = [bool]($t | Select-String "RestrictedUserControl property. Its value is|Property\(.\): RestrictedUserControl = 1")
  $d = ($t | Select-String "disallowed property" | ForEach-Object { $_.Line -replace ".*disallowed property ", "" } | Select-Object -Unique) -join ","
  return "restricted=$r ignored=[$d]"
}
function Remove-App($v) {
  foreach ($version in "2.0.0", "1.0.0") { $null = Msi "admin" "x-$v-$version" "/x `"$root\out\$v-$version\app.msi`" /qn /norestart" }
  if (Where-Installed $v) { throw "$v is still installed" }
}
foreach ($v in $variants) {
  $m1 = "$root\out\$v-1.0.0\app.msi"; $m2 = "$root\out\$v-2.0.0\app.msi"; $custom = "C:\ebdirs\$v-custom"
  $c = Msi "std" "$v-fresh" "/i `"$m1`" /qn /norestart INSTALLDIR=`"$custom`""
  $results += [pscustomobject]@{ template = $v; case = "standard user, first install, INSTALLDIR"; exit = $c; installed = Where-Installed $v; note = Restricted "$v-fresh" }
  Remove-App $v
  $c = Msi "uac" "$v-uacfresh" "/i `"$m1`" /qr /norestart INSTALLDIR=`"$custom`""
  $results += [pscustomobject]@{ template = $v; case = "UAC-elevated administrator, first install /qr, INSTALLDIR"; exit = $c; installed = Where-Installed $v; note = Restricted "$v-uacfresh" }
  Remove-App $v
  foreach ($case in @(@("uac", "/qr"), @("uac", "/qb"), @("std", "/qn"), @("std", "/qr"), @("admin", "/qn"), @("admin", "/qr"))) {
    $who, $ui = $case; $n = "$v-$who-$($ui.Substring(1))"
    $c1 = Msi "admin" "$n-1" "/i `"$m1`" /qn /norestart INSTALLDIR=`"$custom`""
    $before = Where-Installed $v
    $c2 = Msi $who "$n-2" "/i `"$m2`" $ui /norestart"
    $results += [pscustomobject]@{ template = $v; case = "$who upgrades with $ui, installed by admin in $before"; exit = "$c1/$c2"; installed = Where-Installed $v; note = Restricted "$n-2" }
    Remove-App $v
  }
  # a standard user must not be able to steer the elevated upgrade through the lookup property
  $c1 = Msi "admin" "$v-inject-1" "/i `"$m1`" /qn /norestart"
  $c2 = Msi "std" "$v-inject-2" "/i `"$m2`" /qn /norestart REMEMBEREDINSTALLDIRMACHINE=`"$custom`""
  $results += [pscustomobject]@{ template = $v; case = "std passes REMEMBEREDINSTALLDIRMACHINE, installed in default"; exit = "$c1/$c2"; installed = Where-Installed $v; note = Restricted "$v-inject-2" }
  Remove-App $v
}
$results | ForEach-Object { "RESULT | $($_.template) | $($_.case) | exit $($_.exit) | $($_.installed) | $($_.note)" } | Write-Host
foreach ($l in "pr-std-qn-2", "pr-std-qr-2", "pr-uac-qr-2") { "==== $l"; Get-Content "$root\logs\$l.log" | Select-String "RestrictedUserControl|disallowed|AlwaysInstallElevated|SetRemembered|APPLICATIONFOLDER property|REMEMBEREDINSTALLDIR|Privileged|elevated" | Select-Object -First 40 | ForEach-Object { $_.Line } | Write-Host }
Stop-Process -Id $keep.Id -Force -ErrorAction SilentlyContinue
Remove-LocalUser ebstd; Remove-LocalUser ebadm
