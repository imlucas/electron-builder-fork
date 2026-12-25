# Checks the Windows statements of website/docs/features/deep-links.md. Run at the root of the compiled repository, on a Windows
# machine, as administrator (GitHub's Windows runners are): pwsh -File links-windows-check.ps1
# It builds three NSIS installers and a portable app of a small test app, installs silently, prints ok/FAIL per statement and
# exits with the number of failures.
$ErrorActionPreference = "Stop"
$repo = (Get-Location).Path
$work = Join-Path ([IO.Path]::GetTempPath()) "eb-links-check"
$script:failures = 0

function Check([string]$name, [bool]$ok, $detail = "") {
  if ($ok) { Write-Host "ok    $name" }
  else { $script:failures++; Write-Host "FAIL  $name  [$detail]" }
}
# default value of a key; $null when the key or the value does not exist
function RegDefault([string]$path) {
  $key = Get-Item -LiteralPath "Registry::$path" -ErrorAction SilentlyContinue
  if ($null -eq $key) { return $null }
  return $key.GetValue("")
}
function RegHas([string]$path) { return Test-Path -LiteralPath "Registry::$path" }
function WaitFor([scriptblock]$condition, [int]$seconds = 60) {
  $end = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $end) {
    if (& $condition) { return $true }
    Start-Sleep -Milliseconds 500
  }
  return [bool](& $condition)
}
function RunWait([string]$file, [string]$arguments) {
  $p = Start-Process -FilePath $file -ArgumentList $arguments -PassThru
  if (-not $p.WaitForExit(300000)) { Stop-Process -Id $p.Id -Force; throw "timeout: $file $arguments" }
  return $p.ExitCode
}
function StopApp([string]$name) {
  Get-Process -Name $name -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 2
}
function LogText([string]$file) {
  if (Test-Path -LiteralPath $file) { return [string](Get-Content -LiteralPath $file -Raw) }
  return ""
}

# The app is the example of the page, with a log instead of a window.
$mainJs = @'
const { app } = require("electron")
const fs = require("node:fs")
const path = require("node:path")
const cfg = require("./cfg.json")
const log = (...it) => fs.appendFileSync(cfg.log, it.join(" ") + "\n")
app.disableHardwareAcceleration()
function openFromArgv(from, argv, cwd) {
  for (const arg of argv.slice(1)) {
    if (arg.toLowerCase().startsWith(`${cfg.scheme}:`)) return log(from, arg)
    if (!arg.startsWith("-") && arg.toLowerCase().endsWith(`.${cfg.ext}`)) return log(from, path.resolve(cwd, arg))
  }
}
if (!app.requestSingleInstanceLock()) {
  app.quit()
} else {
  if (cfg.register && process.env.PORTABLE_EXECUTABLE_FILE == null) log("registered", app.setAsDefaultProtocolClient(cfg.scheme))
  log("execPath", process.execPath)
  app.on("second-instance", (_event, argv, cwd) => openFromArgv("second-instance", argv, cwd))
  openFromArgv("argv", process.argv, process.cwd())
  app.whenReady().then(() => log("ready"))
}
'@
$buildJs = @'
const path = require("node:path")
const { build, Platform, Arch } = require(path.join(process.argv[2], "packages", "electron-builder"))
const config = JSON.parse(require("node:fs").readFileSync(process.argv[4], "utf8"))
build({ projectDir: process.argv[3], targets: Platform.WINDOWS.createTarget(process.argv[5], Arch.x64), config }).catch(e => {
  console.error(e)
  process.exit(1)
})
'@
$nsh = @'
!macro customInstall
  WriteRegStr SHELL_CONTEXT "Software\Classes\@SCHEME@" "" "URL:My App link"
  WriteRegStr SHELL_CONTEXT "Software\Classes\@SCHEME@" "URL Protocol" ""
  WriteRegStr SHELL_CONTEXT "Software\Classes\@SCHEME@\shell\open\command" "" '"$appExe" "%1"'
!macroend

!macro customUnInstall
  DeleteRegKey SHELL_CONTEXT "Software\Classes\@SCHEME@"
!macroend
'@

# Builds one app and returns what the checks need. Every app has its own name, scheme and extension, so that the cases are independent.
function BuildApp([string]$id, [bool]$perMachine, [bool]$register, [bool]$include, [string]$target = "nsis") {
  $dir = Join-Path $work $id
  New-Item -ItemType Directory -Force (Join-Path $dir "build") | Out-Null
  $case = @{ Id = $id; Name = "eblink$id"; Dir = $dir; Scheme = "eblink$id"; Ext = "eb$id"; Log = (Join-Path $dir "app.log") }
  $utf8 = New-Object Text.UTF8Encoding $false
  [IO.File]::WriteAllText("$dir\main.js", $mainJs, $utf8)
  [IO.File]::WriteAllText("$dir\package.json", (@{ name = $case.Name; version = "1.0.0"; description = "links check"; author = "Test"; main = "main.js" } | ConvertTo-Json), $utf8)
  [IO.File]::WriteAllText("$dir\cfg.json", (@{ log = $case.Log; scheme = $case.Scheme; ext = $case.Ext; register = $register } | ConvertTo-Json), $utf8)
  if ($include) { [IO.File]::WriteAllText("$dir\build\installer.nsh", $nsh.Replace("@SCHEME@", $case.Scheme), $utf8) }
  $config = @{
    appId = "org.electron-builder.$($case.Name)"
    productName = $case.Name
    electronVersion = "42.4.0"
    compression = "store"
    publish = $null
    nativeModules = @{ npmRebuild = $false }
    fileOptions = @{ files = @("main.js", "cfg.json", "package.json") }
    protocols = @(@{ name = "My App link"; schemes = @($case.Scheme) })
    fileAssociations = @(@{ ext = $case.Ext; description = "My App document" })
    win = @{ sign = $null }
    nsis = @{ oneClick = $true; perMachine = $perMachine; runAfterFinish = $false }
  }
  [IO.File]::WriteAllText("$dir\config.json", ($config | ConvertTo-Json -Depth 8), $utf8)
  [IO.File]::WriteAllText("$work\build.cjs", $buildJs, $utf8)
  & node "$work\build.cjs" $repo $dir "$dir\config.json" $target | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "build of $id failed" }
  $case.Installer = (Get-ChildItem "$dir\dist\*.exe" | Where-Object { $_.Name -notlike "__*" } | Select-Object -First 1).FullName
  return $case
}

function CheckInstaller([string]$id, [bool]$perMachine, [bool]$register, [bool]$include) {
  $label = if ($perMachine) { "per-machine" } else { "per-user" }
  if ($include) { $label += " with installer.nsh" }
  $own = if ($perMachine) { "HKEY_LOCAL_MACHINE\Software\Classes" } else { "HKEY_CURRENT_USER\Software\Classes" }
  $other = if ($perMachine) { "HKEY_CURRENT_USER\Software\Classes" } else { "HKEY_LOCAL_MACHINE\Software\Classes" }
  Write-Host "`n== $label"
  $case = BuildApp $id $perMachine $register $include
  $scheme = $case.Scheme
  $code = RunWait $case.Installer "/S"
  Check "$label`: the silent installation succeeds" ($code -eq 0) $code

  $progId = RegDefault "$own\.$($case.Ext)"
  Check "$label`: the installer registers the extension in $own" (-not [string]::IsNullOrEmpty($progId)) $progId
  Check "$label`: and not in $other" (-not (RegHas "$other\.$($case.Ext)"))
  $command = RegDefault "$own\$progId\shell\open\command"
  Check "$label`: the open command passes the file to the app" ($command -like "*$($case.Name).exe*%1*") $command
  Check "$label`: description becomes the file type description" ((RegDefault "$own\$progId") -eq "My App document") (RegDefault "$own\$progId")
  $exe = if ($command -match '^"?(.+?\.exe)"?\s') { $Matches[1] } else { $null }
  Write-Host "info  $label`: open command: $command"
  Check "$label`: the app is installed" (($null -ne $exe) -and (Test-Path -LiteralPath $exe)) $exe
  if ($null -eq $exe) { return }

  if ($include) {
    Check "$label`: customInstall registers the scheme in $own" ((RegDefault "$own\$scheme\shell\open\command") -eq "`"$exe`" `"%1`"") (RegDefault "$own\$scheme\shell\open\command")
    # before the first start of the app
    Start-Process "${scheme}://cold/1"
    Check "$label`: a link opens the app before its first start, in process.argv" (WaitFor { (LogText $case.Log) -match "argv ${scheme}://cold/1" }) (LogText $case.Log)
  }
  else {
    Check "$label`: the installer does not register the URL scheme" (-not (RegHas "$own\$scheme") -and -not (RegHas "$other\$scheme"))
    Start-Process -FilePath $exe
    Check "$label`: the app starts" (WaitFor { (LogText $case.Log) -match "ready" }) (LogText $case.Log)
    Check "$label`: setAsDefaultProtocolClient returns true" ((LogText $case.Log) -match "registered true") (LogText $case.Log)
    $schemeCommand = RegDefault "HKEY_CURRENT_USER\Software\Classes\$scheme\shell\open\command"
    Check "$label`: after a start the scheme is registered in HKEY_CURRENT_USER" ($schemeCommand -like "*$exe*%1*") $schemeCommand
    Check "$label`: and not in HKEY_LOCAL_MACHINE" (-not (RegHas "HKEY_LOCAL_MACHINE\Software\Classes\$scheme"))
  }

  Check "$label`: the app is running" (WaitFor { (LogText $case.Log) -match "ready" }) (LogText $case.Log)
  Start-Process "${scheme}://warm/2"
  Check "$label`: a link reaches the running app in second-instance" (WaitFor { (LogText $case.Log) -match "second-instance ${scheme}://warm/2" }) (LogText $case.Log)
  $file = Join-Path $case.Dir "a b.$($case.Ext)"
  # by name: the temporary directory can be a short (8.3) path, which the shell may expand
  $filePattern = ".:\\.*\\a b\.$($case.Ext)\r?$"
  Set-Content -LiteralPath $file "x"
  Start-Process -FilePath $file
  Check "$label`: a file reaches the running app in second-instance" (WaitFor { (LogText $case.Log) -match "(?m)^second-instance $filePattern" }) (LogText $case.Log)
  StopApp $case.Name
  Start-Process -FilePath $file
  Check "$label`: a file starts the app, in process.argv" (WaitFor { (LogText $case.Log) -match "(?m)^argv $filePattern" }) (LogText $case.Log)
  StopApp $case.Name

  $uninstaller = Get-ChildItem (Split-Path $exe) -Filter "Uninstall*.exe" | Select-Object -First 1
  RunWait $uninstaller.FullName "/S" | Out-Null
  # the uninstaller copies itself to a temporary directory and returns early
  Check "$label`: the uninstaller removes the app" (WaitFor { -not (Test-Path -LiteralPath $exe) }) $exe
  Check "$label`: and the file association" (WaitFor { -not (RegHas "$own\$progId") }) $progId
  # Microsoft's rule: the default value of the extension stays, and Windows ignores it without its ProgID
  Write-Host "info  $label`: default of .$($case.Ext) after the uninstallation: $(RegDefault "$own\.$($case.Ext)")"
  if ($include) {
    Check "$label`: customUnInstall removes the scheme" (WaitFor { -not (RegHas "$own\$scheme") })
  }
  else {
    Check "$label`: the scheme that the app registered stays behind" (RegHas "HKEY_CURRENT_USER\Software\Classes\$scheme")
    Remove-Item -LiteralPath "Registry::HKEY_CURRENT_USER\Software\Classes\$scheme" -Recurse -Force -ErrorAction SilentlyContinue
  }
}

function CheckPortable {
  Write-Host "`n== portable"
  $case = BuildApp "port" $false $true $false "portable"
  $p = Start-Process -FilePath $case.Installer -PassThru
  Check "portable: the app starts" (WaitFor { (LogText $case.Log) -match "ready" } 120) (LogText $case.Log)
  $exe = if ((LogText $case.Log) -match "execPath (.+?)\r?\n") { $Matches[1] } else { "" }
  $temp = (Get-Item ([IO.Path]::GetTempPath())).FullName.TrimEnd("\")
  Check "portable: the running executable is in a temporary directory" ($exe.StartsWith($temp, [StringComparison]::OrdinalIgnoreCase) -or $exe -match "\\Temp\\") $exe
  foreach ($hive in "HKEY_CURRENT_USER", "HKEY_LOCAL_MACHINE") {
    Check "portable: nothing is registered in $hive" (-not (RegHas "$hive\Software\Classes\.$($case.Ext)") -and -not (RegHas "$hive\Software\Classes\$($case.Scheme)"))
  }
  # only the app, not the portable executable that waits for it and then deletes the directory
  Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -eq $exe } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  $p.WaitForExit(60000) | Out-Null
  Check "portable: the directory is deleted when the app quits" (($exe -ne "") -and (WaitFor { -not (Test-Path -LiteralPath $exe) })) $exe
}

if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory -Force $work | Out-Null
$cases = @(
  { CheckInstaller "user" $false $true $false },
  { CheckInstaller "machine" $true $true $false },
  { CheckInstaller "nsh" $true $false $true },
  { CheckPortable }
)
foreach ($run in $cases) {
  try { & $run }
  catch { $script:failures++; Write-Host "FAIL  aborted: $_`n$($_.ScriptStackTrace)" }
}
Write-Host "`nfailures: $script:failures"
exit $script:failures
