<#
    QwenSessions.ps1 — мультисессии Chrome (монитор 1) + Firefox (монитор 2)
    -------------------------------------------------------------------------
    Chrome : N сессий Qwen-1..Qwen-N на основном мониторе (chat.qwen.ai)
    Firefox: N сессий Qwen-1..Qwen-N на втором мониторе (temporary-mail.net)
             + автоматическая установка Censor Tracker и прокси для доменов
               из $ProxyDomains (по умолчанию temporary-mail.net)
    Профили (логины, cookies, вкладки) сохраняются между запусками.

    Автопомощник QwenHelper (расширение, подключается автоматически):
      • сайт не загрузился за 10 секунд — Chrome откроет новую вкладку с тем же
        сайтом, Firefox перезагрузит вкладку (во время капчи повторы на паузе);
      • Qwen — сразу нажимает «Зарегистрироваться»;
      • temporary-mail — жмёт «Change», пока в поле не появится адрес @gmail.com,
        затем «Activate».

    Пункт меню 7 «Помоги ИИ доделать»: Chrome + Firefox с расширением
    BlockSpy — кликаете по блокам страницы и копируете их HTML/CSS/XPath,
    чтобы передать ИИ для автоматизации.

    Запуск:  QwenSessions.bat              -> меню
             QwenSessions.bat 2            -> Chrome x2 + Firefox x2
             QwenSessions.bat 4            -> Chrome x4 + Firefox x4
             QwenSessions.bat 3 chrome     -> только Chrome
             QwenSessions.bat 2 firefox    -> только Firefox
#>

param(
    [int]$Count = 0,
    [ValidateSet('both', 'chrome', 'firefox')]
    [string]$Target = 'both'
)

$ErrorActionPreference = 'Stop'

# ============================== НАСТРОЙКИ ==============================
$ChromeUrl   = 'https://chat.qwen.ai/'          # адрес для сессий Chrome
$FirefoxUrl  = 'https://temporary-mail.net/'    # адрес для сессий Firefox

# Censor Tracker: автоустановка в Firefox + какие домены гнать через прокси
$CensorTrackerEnabled = $true
$ProxyDomains         = @('temporary-mail.net')
$CensorTrackerId      = '{5d0d1f87-5991-42d3-98c3-54878ead1ed1}'
$CensorTrackerXpiUrl  = 'https://addons.mozilla.org/firefox/downloads/latest/censor-tracker/latest.xpi'

# Автопомощник QwenHelper (расширение подключается автоматически):
#   • не загрузился за 10 секунд — Chrome откроет новую вкладку с тем же сайтом,
#     Firefox перезагрузит вкладку (во время капчи повторы ставятся на паузу);
#   • Qwen — автоклик по кнопке «Зарегистрироваться»;
#   • temporary-mail — «Change», пока не появится адрес @gmail.com, затем «Activate».
$HelperEnabled = $true

$MaxSessions = 12                               # максимум сессий за раз
$Gap         = 2                                # зазор между окнами, px

$RootDir     = Join-Path $env:LOCALAPPDATA 'QwenSessions'
$ChromeRoot  = Join-Path $RootDir 'Chrome'
$FirefoxRoot = Join-Path $RootDir 'Firefox'
$FirefoxApp  = Join-Path $RootDir 'FirefoxRuntime'
# =======================================================================

# ------------------------------- вывод ---------------------------------
function Write-Info { param([string]$m) Write-Host $m -ForegroundColor Cyan }
function Write-Ok   { param([string]$m) Write-Host $m -ForegroundColor Green }
function Write-Warn { param([string]$m) Write-Host $m -ForegroundColor Yellow }
function Write-Err  { param([string]$m) Write-Host $m -ForegroundColor Red }

# --------------------------- Win32 / DPI -------------------------------
function Initialize-Native {
    if ('Qwen.Native' -as [type]) { return }

    Add-Type -Namespace Qwen -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
[DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int value);
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
'@

    # Делаем процесс DPI-aware, чтобы координаты окон были в реальных пикселях
    $ok = $false
    try { $ok = [Qwen.Native]::SetProcessDpiAwarenessContext([IntPtr]::new(-4)) } catch { }
    if (-not $ok) {
        try { [void][Qwen.Native]::SetProcessDpiAwareness(2) } catch {
            try { [void][Qwen.Native]::SetProcessDPIAware() } catch { }
        }
    }

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
}

# ----------------------------- мониторы --------------------------------
function Get-ScreensInfo {
    $all = [System.Windows.Forms.Screen]::AllScreens
    $primary = $all | Where-Object { $_.Primary } | Select-Object -First 1
    $secondary = $all | Where-Object { -not $_.Primary } | Sort-Object { $_.Bounds.X } | Select-Object -First 1
    return [pscustomobject]@{
        All       = $all
        Primary   = $primary
        Secondary = $secondary
    }
}

# --------------------------- поиск браузеров ---------------------------
function Get-AppPathValue {
    param([string]$ExeName)
    $keys = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\$ExeName",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\App Paths\$ExeName",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\$ExeName"
    )
    foreach ($k in $keys) {
        try {
            $v = (Get-ItemProperty -Path $k -ErrorAction Stop).'(default)'
            if ($v) { return $v }
        } catch { }
    }
    return $null
}

function Find-BrowserPath {
    param([string]$Kind)

    if ($Kind -eq 'chrome') {
        $exe = 'chrome.exe'
        $manual = @()
        if ($env:ProgramFiles)        { $manual += Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe' }
        if (${env:ProgramFiles(x86)}) { $manual += Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe' }
        if ($env:LOCALAPPDATA)        { $manual += Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe' }
    } else {
        $exe = 'firefox.exe'
        $manual = @()
        if ($env:ProgramFiles)        { $manual += Join-Path $env:ProgramFiles 'Mozilla Firefox\firefox.exe' }
        if (${env:ProgramFiles(x86)}) { $manual += Join-Path ${env:ProgramFiles(x86)} 'Mozilla Firefox\firefox.exe' }
    }

    $candidates = @(Get-AppPathValue -ExeName $exe) + $manual
    foreach ($p in $candidates) {
        if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    }
    return $null
}

# ------------------------- раскладка окон ------------------------------
function Get-Tiles {
    param(
        [System.Drawing.Rectangle]$Area,
        [int]$N,
        [int]$Gap = 2
    )

    if ($N -le 1)     { $cols = 1; $rows = 1 }
    elseif ($N -eq 2) { $cols = 2; $rows = 1 }
    else              { $cols = 2; $rows = [int][Math]::Ceiling($N / 2.0) }

    $cellW = [int][Math]::Floor(($Area.Width  - $Gap * ($cols + 1)) / $cols)
    $cellH = [int][Math]::Floor(($Area.Height - $Gap * ($rows + 1)) / $rows)

    $tiles = New-Object System.Collections.Generic.List[System.Drawing.Rectangle]
    for ($r = 0; $r -lt $rows; $r++) {
        for ($c = 0; $c -lt $cols; $c++) {
            if ($tiles.Count -ge $N) { break }
            $x = $Area.X + $Gap + $c * ($cellW + $Gap)
            $y = $Area.Y + $Gap + $r * ($cellH + $Gap)
            $tiles.Add([System.Drawing.Rectangle]::new($x, $y, $cellW, $cellH))
        }
    }
    return $tiles
}

# ---------------- Censor Tracker: приватная копия Firefox ---------------
function Test-FirefoxRuntimeBusy {
    try {
        $procs = Get-CimInstance -ClassName Win32_Process -Filter "Name='firefox.exe'" -ErrorAction Stop
    } catch { return $false }
    foreach ($p in $procs) {
        if ($p.CommandLine -and $p.CommandLine.IndexOf($FirefoxApp, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $true
        }
    }
    return $false
}

function Copy-FirefoxInstallation {
    param([string]$SourceDir)

    $staging = Join-Path $RootDir 'FirefoxRuntime.new'
    if (Test-Path -LiteralPath $staging) {
        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
    }
    New-Item -ItemType Directory -Force -Path $staging | Out-Null

    $roboExe = Join-Path $env:SystemRoot 'System32\robocopy.exe'
    if (-not (Test-Path -LiteralPath $roboExe)) { $roboExe = 'robocopy.exe' }
    & $roboExe $SourceDir $staging /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
    $code = $LASTEXITCODE

    if ($code -ge 8 -or -not (Test-Path -LiteralPath (Join-Path $staging 'firefox.exe'))) {
        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
        return $false
    }

    if (Test-Path -LiteralPath $FirefoxApp) {
        try {
            Remove-Item -LiteralPath $FirefoxApp -Recurse -Force -ErrorAction Stop
        } catch {
            Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
            return $false
        }
    }

    try {
        Rename-Item -LiteralPath $staging -NewName 'FirefoxRuntime' -ErrorAction Stop
    } catch {
        return $false
    }
    return $true
}

function Ensure-FirefoxRuntime {
    param([string]$SourceExe)

    $sourceDir  = Split-Path -Parent $SourceExe
    $runtimeExe = Join-Path $FirefoxApp 'firefox.exe'
    $needCopy   = -not (Test-Path -LiteralPath $runtimeExe)

    if (-not $needCopy) {
        try {
            $srcVer = (Get-Item -LiteralPath $SourceExe).VersionInfo.ProductVersion
            $dstVer = (Get-Item -LiteralPath $runtimeExe).VersionInfo.ProductVersion
            if ($srcVer -and $dstVer -and ($srcVer -ne $dstVer)) { $needCopy = $true }
        } catch { }
    }

    if ($needCopy) {
        if (Test-FirefoxRuntimeBusy) {
            Write-Warn '   Firefox: движок занят открытыми сессиями — копию обновлю после их закрытия.'
        } else {
            Write-Info '   Firefox: готовлю приватную копию браузера (один раз, ~250 МБ)...'
            if (-not (Copy-FirefoxInstallation -SourceDir $sourceDir)) {
                if (Test-Path -LiteralPath $runtimeExe) {
                    Write-Warn '   Firefox: не удалось обновить копию — использую предыдущую.'
                }
            }
        }
    }

    if (Test-Path -LiteralPath $runtimeExe) { return $runtimeExe }
    return $null
}

function Initialize-FirefoxRuntime {
    param([string]$SourceExe)

    $runtimeExe = Ensure-FirefoxRuntime -SourceExe $SourceExe
    if (-not $runtimeExe) {
        if ($CensorTrackerEnabled) {
            Write-Warn '   Firefox: копию подготовить не удалось, запущу обычный Firefox.'
            Write-Warn '   Расширение Censor Tracker придётся поставить вручную (ссылка в README).'
        }
        return $SourceExe
    }

    if (-not $CensorTrackerEnabled) { return $runtimeExe }

    # Политика: автоустановка Censor Tracker с addons.mozilla.org
    $extensionSettings = @{}
    $extensionSettings[$CensorTrackerId] = [ordered]@{
        installation_mode = 'force_installed'
        install_url       = $CensorTrackerXpiUrl
        default_area      = 'navbar'
    }

    $policy = [ordered]@{
        policies = [ordered]@{
            DisableAppUpdate  = $true
            ExtensionSettings = $extensionSettings
        }
    }

    $distDir = Join-Path $FirefoxApp 'distribution'
    New-Item -ItemType Directory -Force -Path $distDir | Out-Null
    $json = $policy | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText((Join-Path $distDir 'policies.json'), $json, (New-Object System.Text.UTF8Encoding($false)))

    return $runtimeExe
}

# --------------------------- профили Chrome ----------------------------
function Set-ChromeRestorePref {
    param([string]$PrefsPath)

    try {
        $obj = Get-Content -LiteralPath $PrefsPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    } catch {
        return
    }

    $current = $null
    if ($obj.PSObject.Properties['session'] -and $obj.session.PSObject.Properties['restore_on_startup']) {
        $current = $obj.session.restore_on_startup
    }
    if ($current -eq 1) { return }

    try {
        if (-not $obj.PSObject.Properties['session']) {
            $obj | Add-Member -NotePropertyName session -NotePropertyValue ([pscustomobject]@{})
        }
        $obj.session | Add-Member -NotePropertyName restore_on_startup -NotePropertyValue 1 -Force
        $json = $obj | ConvertTo-Json -Depth 64
        [System.IO.File]::WriteAllText($PrefsPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

function Initialize-ChromeProfile {
    param([int]$Index)

    $profilePath = Join-Path $ChromeRoot ("Qwen-{0}" -f $Index)
    $defaultDir  = Join-Path $profilePath 'Default'
    $prefsPath   = Join-Path $defaultDir 'Preferences'
    $isNew       = -not (Test-Path -LiteralPath $prefsPath)

    New-Item -ItemType Directory -Force -Path $defaultDir | Out-Null

    if ($isNew) {
        # Имя профиля Qwen-N + восстановление последней сессии при старте
        $prefs = [ordered]@{
            profile = [ordered]@{ name = "Qwen-$Index" }
            session = [ordered]@{ restore_on_startup = 1 }
        }
        $json = $prefs | ConvertTo-Json -Depth 5
        [System.IO.File]::WriteAllText($prefsPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    } else {
        # миграция профилей, созданных прошлой версией скрипта
        Set-ChromeRestorePref -PrefsPath $prefsPath
    }
    return [pscustomobject]@{ Path = $profilePath; IsNew = $isNew }
}

# Профиль _AI-Inspector для пункта 7: имя профиля + восстановление вкладок
function Initialize-ChromeInspectorProfile {
    param([string]$ProfilePath)

    $defaultDir = Join-Path $ProfilePath 'Default'
    $prefsPath  = Join-Path $defaultDir 'Preferences'
    $isNew      = -not (Test-Path -LiteralPath $prefsPath)

    New-Item -ItemType Directory -Force -Path $defaultDir | Out-Null

    if ($isNew) {
        $prefs = [ordered]@{
            profile = [ordered]@{ name = 'AI-Inspector' }
            session = [ordered]@{ restore_on_startup = 1 }
        }
        $json = $prefs | ConvertTo-Json -Depth 5
        [System.IO.File]::WriteAllText($prefsPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    } else {
        Set-ChromeRestorePref -PrefsPath $prefsPath
    }
    return [pscustomobject]@{ Path = $ProfilePath; IsNew = $isNew }
}

# BlockSpy уже загружен в профиль вручную («Загрузить распакованное»)?
function Test-ChromeBlockSpyInstalled {
    param(
        [string]$ProfilePath,
        [string]$ExtensionPath
    )

    $prefsPath = Join-Path (Join-Path $ProfilePath 'Default') 'Preferences'
    if (-not (Test-Path -LiteralPath $prefsPath)) { return $false }

    try {
        $obj = Get-Content -LiteralPath $prefsPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if (-not $obj.PSObject.Properties['extensions']) { return $false }
        $settings = $obj.extensions.settings
        if (-not $settings) { return $false }
        $want = $ExtensionPath.TrimEnd('\')
        foreach ($prop in $settings.PSObject.Properties) {
            $s = $prop.Value
            if (-not $s) { continue }
            $path = $s.path
            if ($path -and ([string]$path).TrimEnd('\').Equals($want, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
            if ($s.manifest -and $s.manifest.name) {
                if (([string]$s.manifest.name).IndexOf('BlockSpy', [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
            }
        }
    } catch { }
    return $false
}

# --------------------------- профили Firefox ---------------------------
function Set-FirefoxProfileFiles {
    param([string]$ProfilePath)

    New-Item -ItemType Directory -Force -Path $ProfilePath | Out-Null

    # user.js применяется при каждом старте профиля — всегда перезаписываем
    $homeLine = 'user_pref("browser.startup.homepage", "' + $FirefoxUrl + '");'
    $lines = @(
        'user_pref("browser.aboutwelcome.enabled", false);',
        'user_pref("browser.shell.checkDefaultBrowser", false);',
        'user_pref("browser.startup.firstrunSkipsHomepage", true);',
        'user_pref("browser.startup.homepage_override.mstone", "ignore");',
        'user_pref("browser.startup.page", 3);',
        'user_pref("browser.sessionstore.resume_from_crash", true);',
        'user_pref("browser.tabs.warnOnClose", false);',
        'user_pref("browser.tabs.warnOnCloseOtherTabs", false);',
        'user_pref("datareporting.policy.dataSubmissionEnabled", false);',
        'user_pref("toolkit.telemetry.reportingpolicy.firstRun", false);',
        'user_pref("extensions.webextensions.ExtensionStorageIDB.enabled", false);',
        $homeLine
    )
    [System.IO.File]::WriteAllLines((Join-Path $ProfilePath 'user.js'), [string[]]$lines, (New-Object System.Text.UTF8Encoding($false)))

    # Предустановленные настройки Censor Tracker: согласие + прокси для $ProxyDomains
    if ($CensorTrackerEnabled) {
        $extDataDir  = Join-Path $ProfilePath ('browser-extension-data\' + $CensorTrackerId)
        $storageFile = Join-Path $extDataDir 'storage.js'
        if (-not (Test-Path -LiteralPath $storageFile)) {
            New-Item -ItemType Directory -Force -Path $extDataDir | Out-Null
            $seed = [ordered]@{
                dataConsent          = [ordered]@{ version = 1; accepted = $true }
                consentPromptVersion = 1
                enableExtension      = $true
                useProxy             = $true
                proxyAll             = $false
                useRegistry          = $true
                proxyRecoveryEnabled = $true
                showNotifications    = $false
                customProxiedDomains = @($ProxyDomains)
                useOwnProxy          = $false
                useLocalProxy        = $false
            }
            $json = $seed | ConvertTo-Json -Depth 6
            [System.IO.File]::WriteAllText($storageFile, $json, (New-Object System.Text.UTF8Encoding($false)))
        }
    }
}

function Initialize-FirefoxProfile {
    param([int]$Index)

    $profilePath = Join-Path $FirefoxRoot ("Qwen-{0}" -f $Index)
    $isNew       = -not (Test-Path -LiteralPath (Join-Path $profilePath 'prefs.js'))
    Set-FirefoxProfileFiles -ProfilePath $profilePath
    return [pscustomobject]@{ Path = $profilePath; IsNew = $isNew }
}

# Профиль _AI-Inspector для пункта 7: те же user.js и предустановки Censor Tracker
function Initialize-FirefoxInspectorProfile {
    param([string]$ProfilePath)

    $isNew = -not (Test-Path -LiteralPath (Join-Path $ProfilePath 'prefs.js'))
    Set-FirefoxProfileFiles -ProfilePath $ProfilePath
    return [pscustomobject]@{ Path = $ProfilePath; IsNew = $isNew }
}

# ------------------- BlockSpy: инспектор блоков для ИИ ------------------
function Get-ExeMajorVersion {
    param([string]$Path)
    try {
        $v = (Get-Item -LiteralPath $Path).VersionInfo.ProductVersion
        return ([version]$v).Major
    } catch {
        return 0
    }
}

function Get-ManifestVersion {
    param([string]$ManifestPath)
    try {
        $m = Get-Content -LiteralPath $ManifestPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        return [string]$m.version
    } catch {
        return ''
    }
}

function Sync-Extension {
    param([string]$Name)

    $src      = Join-Path $PSScriptRoot $Name
    $manifest = Join-Path $src 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifest)) {
        throw ("Не найдена папка {0} рядом со скриптом (нет manifest.json)." -f $Name)
    }

    $dst         = Join-Path $RootDir $Name
    $dstManifest = Join-Path $dst 'manifest.json'
    New-Item -ItemType Directory -Force -Path $dst | Out-Null

    $needCopy = -not (Test-Path -LiteralPath $dstManifest)
    if (-not $needCopy) {
        try {
            $srcVer = Get-ManifestVersion -ManifestPath $manifest
            $dstVer = Get-ManifestVersion -ManifestPath $dstManifest
            if ($srcVer -and ($srcVer -ne $dstVer)) {
                $needCopy = $true
            }
        } catch { }
    }
    if (-not $needCopy) {
        try {
            $srcFiles = @(Get-ChildItem -LiteralPath $src -Recurse -File)
            $dstFiles = @(Get-ChildItem -LiteralPath $dst -Recurse -File)
            if ($srcFiles.Count -ne $dstFiles.Count) {
                $needCopy = $true
            } else {
                $srcTime = ($srcFiles | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1).LastWriteTimeUtc
                $dstTime = ($dstFiles | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1).LastWriteTimeUtc
                if ($srcTime -gt $dstTime) { $needCopy = $true }
            }
        } catch { }
    }

    if ($needCopy) {
        $roboExe = Join-Path $env:SystemRoot 'System32\robocopy.exe'
        if (-not (Test-Path -LiteralPath $roboExe)) { $roboExe = 'robocopy.exe' }
        & $roboExe $src $dst /MIR /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) {
            Write-Warn ("   {0}: не удалось обновить копию расширения (возможно, оно занято браузером)." -f $Name)
        }
    }

    if (-not (Test-Path -LiteralPath $dstManifest)) {
        throw ("Не удалось подготовить папку расширения {0}." -f $Name)
    }
    return $dst
}

function Sync-BlockSpy {
    return Sync-Extension -Name 'BlockSpy'
}

function Sync-QwenHelper {
    return Sync-Extension -Name 'QwenHelper'
}

# AutoConfig: Firefox из приватной копии при старте сам подключит переданные
# расширения (BlockSpy, QwenHelper) как временные дополнения — без кликов
function Initialize-FirefoxAutoConfig {
    param(
        [string]$RuntimeDir,
        [string[]]$ExtensionPaths
    )

    $prefDir = Join-Path $RuntimeDir 'defaults\pref'
    New-Item -ItemType Directory -Force -Path $prefDir | Out-Null

    $prefs = @(
        '// QwenSessions autoconfig',
        'pref("general.config.obscure_value", 0);',
        'pref("general.config.filename", "mozilla.cfg");',
        'pref("general.config.sandbox_enabled", false);'
    )
    [System.IO.File]::WriteAllLines((Join-Path $prefDir 'autoconfig.js'), [string[]]$prefs, (New-Object System.Text.UTF8Encoding($false)))

    $paths = @($ExtensionPaths | Where-Object { $_ } | ForEach-Object { ([string]$_).Replace('\', '\\') })

    $cfg = New-Object System.Collections.Generic.List[string]
    $cfg.Add('// QwenSessions: автозагрузка расширений при старте Firefox')
    $cfg.Add('var QwenAddonPaths = [')
    for ($i = 0; $i -lt $paths.Count; $i++) {
        $tail = ','
        if ($i -eq ($paths.Count - 1)) { $tail = '' }
        $cfg.Add('  "' + $paths[$i] + '"' + $tail)
    }
    $cfg.Add('];')
    $cfg.Add('var QwenAddonDone = [];')
    $cfg.Add('')
    $cfg.Add('function QwenAddonModules() {')
    $cfg.Add('  var mods = { AddonManager: null, FileUtils: null };')
    $cfg.Add('  try { if (typeof AddonManager !== "undefined") { mods.AddonManager = AddonManager; } } catch (e) {}')
    $cfg.Add('  try { if (typeof FileUtils !== "undefined") { mods.FileUtils = FileUtils; } } catch (e) {}')
    $cfg.Add('  if (!mods.AddonManager) {')
    $cfg.Add('    try { mods.AddonManager = ChromeUtils.importESModule("resource://gre/modules/AddonManager.sys.mjs").AddonManager; } catch (e) {}')
    $cfg.Add('  }')
    $cfg.Add('  if (!mods.FileUtils) {')
    $cfg.Add('    try { mods.FileUtils = ChromeUtils.importESModule("resource://gre/modules/FileUtils.sys.mjs").FileUtils; } catch (e) {}')
    $cfg.Add('  }')
    $cfg.Add('  if (!mods.AddonManager) {')
    $cfg.Add('    try { mods.AddonManager = Components.utils.import("resource://gre/modules/AddonManager.jsm").AddonManager; } catch (e) {}')
    $cfg.Add('  }')
    $cfg.Add('  if (!mods.FileUtils) {')
    $cfg.Add('    try { mods.FileUtils = Components.utils.import("resource://gre/modules/FileUtils.jsm").FileUtils; } catch (e) {}')
    $cfg.Add('  }')
    $cfg.Add('  return mods;')
    $cfg.Add('}')
    $cfg.Add('')
    $cfg.Add('function QwenAddonsAllDone() {')
    $cfg.Add('  for (var i = 0; i < QwenAddonPaths.length; i++) {')
    $cfg.Add('    if (!QwenAddonDone[i]) { return false; }')
    $cfg.Add('  }')
    $cfg.Add('  return true;')
    $cfg.Add('}')
    $cfg.Add('')
    $cfg.Add('function QwenInstallOne(idx, mods) {')
    $cfg.Add('  if (QwenAddonDone[idx]) { return; }')
    $cfg.Add('  QwenAddonDone[idx] = true;')
    $cfg.Add('  try {')
    $cfg.Add('    var file = new mods.FileUtils.File(QwenAddonPaths[idx]);')
    $cfg.Add('    if (!file.exists()) {')
    $cfg.Add('      Components.utils.reportError("QwenSessions: path not found: " + QwenAddonPaths[idx]);')
    $cfg.Add('      return;')
    $cfg.Add('    }')
    $cfg.Add('    var task = mods.AddonManager.installTemporaryAddon(file);')
    $cfg.Add('    if (task && task.then) {')
    $cfg.Add('      task.then(')
    $cfg.Add('        function () {},')
    $cfg.Add('        function (e) { QwenAddonDone[idx] = false; Components.utils.reportError("QwenSessions addon: " + e); }')
    $cfg.Add('      );')
    $cfg.Add('    }')
    $cfg.Add('  } catch (e) {')
    $cfg.Add('    QwenAddonDone[idx] = false;')
    $cfg.Add('    Components.utils.reportError("QwenSessions addon: " + e);')
    $cfg.Add('  }')
    $cfg.Add('}')
    $cfg.Add('')
    $cfg.Add('function QwenInstallAddons() {')
    $cfg.Add('  if (QwenAddonsAllDone()) { return true; }')
    $cfg.Add('  var mods = QwenAddonModules();')
    $cfg.Add('  if (!mods.AddonManager || !mods.FileUtils) { return false; }')
    $cfg.Add('  for (var i = 0; i < QwenAddonPaths.length; i++) {')
    $cfg.Add('    QwenInstallOne(i, mods);')
    $cfg.Add('  }')
    $cfg.Add('  return QwenAddonsAllDone();')
    $cfg.Add('}')
    $cfg.Add('')
    $cfg.Add('var QwenObserverService = null;')
    $cfg.Add('try {')
    $cfg.Add('  QwenObserverService = Components.classes["@mozilla.org/observer-service;1"]')
    $cfg.Add('    .getService(Components.interfaces.nsIObserverService);')
    $cfg.Add('} catch (e) {}')
    $cfg.Add('')
    $cfg.Add('if (QwenObserverService) {')
    $cfg.Add('  var QwenObserver = {')
    $cfg.Add('    observe: function (subject, topic) {')
    $cfg.Add('      QwenInstallAddons();')
    $cfg.Add('      if (QwenAddonsAllDone()) {')
    $cfg.Add('        try { QwenObserverService.removeObserver(QwenObserver, "final-ui-startup"); } catch (e) {}')
    $cfg.Add('        try { QwenObserverService.removeObserver(QwenObserver, "sessionstore-windows-restored"); } catch (e) {}')
    $cfg.Add('      }')
    $cfg.Add('    }')
    $cfg.Add('  };')
    $cfg.Add('  try { QwenObserverService.addObserver(QwenObserver, "final-ui-startup"); } catch (e) {}')
    $cfg.Add('  try { QwenObserverService.addObserver(QwenObserver, "sessionstore-windows-restored"); } catch (e) {}')
    $cfg.Add('}')
    $cfg.Add('')
    $cfg.Add('QwenInstallAddons();')

    [System.IO.File]::WriteAllLines((Join-Path $RuntimeDir 'mozilla.cfg'), [string[]]$cfg.ToArray(), (New-Object System.Text.UTF8Encoding($false)))
}

function Get-ChromeForTesting {
    $dir = Join-Path $RootDir 'ChromeForTesting'
    $exe = Join-Path $dir 'chrome.exe'
    if (Test-Path -LiteralPath $exe) { return $exe }

    $zip = Join-Path $env:TEMP 'qwen-chrome-for-testing.zip'
    $tmp = Join-Path $env:TEMP 'qwen-chrome-for-testing'
    $oldProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'

    try {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        } catch { }

        $meta   = Invoke-RestMethod -Uri 'https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json' -TimeoutSec 60
        $stable = $meta.channels.Stable
        $dl     = @($stable.downloads.chrome) | Where-Object { $_.platform -eq 'win64' } | Select-Object -First 1
        if (-not $dl -or -not $dl.url) { throw 'в каталоге нет сборки win64' }

        Write-Info ("   Chrome: скачиваю Chrome for Testing {0} (~170 МБ, один раз)..." -f $stable.version)
        Invoke-WebRequest -Uri $dl.url -OutFile $zip -UseBasicParsing -TimeoutSec 900

        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, $tmp)

        $found = Get-ChildItem -LiteralPath $tmp -Recurse -Filter 'chrome.exe' -File | Select-Object -First 1
        if (-not $found) { throw 'chrome.exe не найден в архиве' }

        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $roboExe = Join-Path $env:SystemRoot 'System32\robocopy.exe'
        if (-not (Test-Path -LiteralPath $roboExe)) { $roboExe = 'robocopy.exe' }
        & $roboExe $found.Directory.FullName $dir /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8 -or -not (Test-Path -LiteralPath $exe)) { throw 'не удалось распаковать архив' }

        Write-Ok '   Chrome: Chrome for Testing готов.'
        return $exe
    } catch {
        Write-Warn ('   Chrome: скачать Chrome for Testing не удалось — ' + $_.Exception.Message)
        return $null
    } finally {
        $ProgressPreference = $oldProgress
        Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Resolve-ChromeForInspector {
    param(
        [string]$InstalledChrome,
        [int]$Major
    )

    if ($InstalledChrome -and $Major -gt 0 -and $Major -lt 137) {
        return [pscustomobject]@{ Exe = $InstalledChrome; AutoLoad = $true; Label = 'Chrome' }
    }

    $cft = Join-Path $RootDir 'ChromeForTesting\chrome.exe'
    if (Test-Path -LiteralPath $cft) {
        return [pscustomobject]@{ Exe = $cft; AutoLoad = $true; Label = 'Chrome for Testing' }
    }

    if ($InstalledChrome) {
        Write-Info '   Chrome: версия 137+ не поддерживает загрузку расширений из командной строки.'
    }
    $cft = Get-ChromeForTesting
    if ($cft) {
        return [pscustomobject]@{ Exe = $cft; AutoLoad = $true; Label = 'Chrome for Testing' }
    }

    if ($InstalledChrome) {
        return [pscustomobject]@{ Exe = $InstalledChrome; AutoLoad = $false; Label = 'Chrome' }
    }
    return $null
}

# Chrome для обычных сессий: в Chrome 137+ --load-extension отключён, поэтому
# для автопомощника берём Chrome for Testing (скачивается один раз)
function Resolve-ChromeForSessions {
    param(
        [string]$InstalledChrome,
        [int]$Major
    )

    if ($InstalledChrome -and $Major -gt 0 -and $Major -lt 137) {
        return [pscustomobject]@{ Exe = $InstalledChrome; AutoLoad = $true; Label = 'Chrome' }
    }

    $cft = Join-Path $RootDir 'ChromeForTesting\chrome.exe'
    if (Test-Path -LiteralPath $cft) {
        return [pscustomobject]@{ Exe = $cft; AutoLoad = $true; Label = 'Chrome for Testing' }
    }

    if ($InstalledChrome) {
        Write-Info '   Chrome: версия 137+ не поддерживает загрузку расширений из командной строки.'
    }
    $cft = Get-ChromeForTesting
    if ($cft) {
        return [pscustomobject]@{ Exe = $cft; AutoLoad = $true; Label = 'Chrome for Testing' }
    }

    if ($InstalledChrome) {
        return [pscustomobject]@{ Exe = $InstalledChrome; AutoLoad = $false; Label = 'Chrome' }
    }
    return $null
}

# Есть ли в профиле сохранённые веб-вкладки (сессия), которые Chrome реально восстановит
function Test-ChromeSessionExists {
    param([string]$ProfilePath)

    $defaultDir = Join-Path $ProfilePath 'Default'
    $prefsPath  = Join-Path $defaultDir 'Preferences'
    if (-not (Test-Path -LiteralPath $prefsPath)) { return $false }

    try {
        $prefs = Get-Content -LiteralPath $prefsPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        $restore = $null
        if ($prefs.PSObject.Properties['session'] -and $prefs.session.PSObject.Properties['restore_on_startup']) {
            $restore = $prefs.session.restore_on_startup
        }
        if ($restore -ne 1) { return $false }
    } catch {
        return $false
    }

    $sessionsDir = Join-Path $defaultDir 'Sessions'
    if (-not (Test-Path -LiteralPath $sessionsDir)) { return $false }
    try {
        # Проверяем только активные файлы Session_* (Tabs_* хранят историю закрытых вкладок)
        $sessionFiles = @(Get-ChildItem -LiteralPath $sessionsDir -File -Filter 'Session_*' -ErrorAction Stop |
            Sort-Object LastWriteTimeUtc -Descending)
        if ($sessionFiles.Count -eq 0) { return $false }

        $latest = $sessionFiles[0]
        if ($latest.Length -lt 64) { return $false }

        # Убеждаемся, что в последней сессии действительно есть открытый веб-адрес (http/https)
        $bytes = [System.IO.File]::ReadAllBytes($latest.FullName)
        $ascii = [System.Text.Encoding]::ASCII.GetString($bytes)
        if ($ascii.IndexOf('http://', [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $ascii.IndexOf('https://', [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $true
        }
        $utf16 = [System.Text.Encoding]::Unicode.GetString($bytes)
        if ($utf16.IndexOf('http://', [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $utf16.IndexOf('https://', [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $true
        }
        return $false
    } catch {
        return $false
    }
}

# Есть ли в профиле Firefox сохранённая сессия, которую браузер восстановит при старте
function Test-FirefoxSessionExists {
    param([string]$ProfilePath)

    $prefsPath = Join-Path $ProfilePath 'prefs.js'
    if (-not (Test-Path -LiteralPath $prefsPath)) { return $false }
    try {
        $prefsText = Get-Content -LiteralPath $prefsPath -Raw -ErrorAction Stop
        if ($prefsText -notmatch 'user_pref\("browser\.startup\.page",\s*3\);') { return $false }
    } catch {
        return $false
    }

    $candidates = @(
        (Join-Path $ProfilePath 'sessionstore-backups\recovery.jsonlz4'),
        (Join-Path $ProfilePath 'sessionstore.jsonlz4')
    )
    foreach ($p in $candidates) {
        if (Test-Path -LiteralPath $p) {
            try {
                if ((Get-Item -LiteralPath $p -ErrorAction Stop).Length -ge 128) {
                    return $true
                }
            } catch { }
        }
    }
    return $false
}

function Invoke-InspectorMode {
    Write-Host ''
    Write-Info 'Режим «Помоги ИИ доделать»: Chrome + Firefox с инспектором блоков BlockSpy.'
    Write-Host ''

    New-Item -ItemType Directory -Force -Path $ChromeRoot  | Out-Null
    New-Item -ItemType Directory -Force -Path $FirefoxRoot | Out-Null

    $extDir = Sync-BlockSpy
    Write-Host ("   BlockSpy: {0}" -f $extDir) -ForegroundColor DarkGray

    # Куда ставить окна: Chrome — монитор 1, Firefox — монитор 2;
    # если монитор один — делим его пополам (Chrome слева, Firefox справа).
    $screens     = Get-ScreensInfo
    $primaryArea = $screens.Primary.WorkingArea
    $chromeRect  = $null
    $ffRect      = $null
    if ($screens.Secondary) {
        $chromeRect = $primaryArea
        $ffRect     = $screens.Secondary.WorkingArea
    } else {
        $half = [int][Math]::Floor(($primaryArea.Width - 3 * $Gap) / 2)
        $h    = $primaryArea.Height - 2 * $Gap
        if ($half -gt 0 -and $h -gt 0) {
            $chromeRect = [System.Drawing.Rectangle]::new($primaryArea.X + $Gap, $primaryArea.Y + $Gap, $half, $h)
            $ffRect     = [System.Drawing.Rectangle]::new($primaryArea.X + 2 * $Gap + $half, $primaryArea.Y + $Gap, $primaryArea.Width - $half - 3 * $Gap, $h)
        }
    }

    # ------------------------------ Chrome ------------------------------
    $chromeExe   = Find-BrowserPath -Kind 'chrome'
    $chromeMajor = 0
    if ($chromeExe) { $chromeMajor = Get-ExeMajorVersion -Path $chromeExe }

    $chrome = Resolve-ChromeForInspector -InstalledChrome $chromeExe -Major $chromeMajor

    $chromeProfile = Join-Path $ChromeRoot '_AI-Inspector'
    Initialize-ChromeInspectorProfile -ProfilePath $chromeProfile | Out-Null

    if ($chrome) {
        $argList = @(
            "--user-data-dir=`"$chromeProfile`"",
            '--no-first-run',
            '--no-default-browser-check'
        )
        if ($chromeRect) {
            $argList += ("--window-position={0},{1}" -f $chromeRect.X, $chromeRect.Y)
            $argList += ("--window-size={0},{1}" -f $chromeRect.Width, $chromeRect.Height)
        } else {
            $argList += '--start-maximized'
        }

        $chromeSince = (Get-Date).AddSeconds(-2)

        if ($chrome.AutoLoad) {
            $argList += "--load-extension=`"$extDir`""
            $argList += '--new-window'
            $argList += $ChromeUrl
            Start-Process -FilePath $chrome.Exe -ArgumentList $argList | Out-Null
            Write-Ok ("   Chrome: окно с BlockSpy открыто ({0})." -f $chrome.Label)
        } elseif (Test-ChromeBlockSpyInstalled -ProfilePath $chromeProfile -ExtensionPath $extDir) {
            # расширение уже загружено вручную в этот профиль — просто открываем сайт
            $argList += '--new-window'
            $argList += $ChromeUrl
            Start-Process -FilePath $chrome.Exe -ArgumentList $argList | Out-Null
            Write-Ok '   Chrome: BlockSpy уже подключён в профиле AI-Inspector — окно открыто.'
        } else {
            $helpPath = Join-Path $extDir 'help.html'
            try { $helpUrl = ([System.Uri]::new($helpPath)).AbsoluteUri } catch { $helpUrl = $helpPath }
            $argList += '--new-window'
            $argList += $helpUrl
            Start-Process -FilePath $chrome.Exe -ArgumentList $argList | Out-Null
            Write-Warn '   Chrome: расширение не удалось подключить автоматически.'
            Write-Warn '   Открыл инструкцию: включите режим разработчика и загрузите папку BlockSpy (один раз).'
        }

        if ($chromeRect) {
            Set-WindowForProfile -ProcessName 'chrome' -ProfilePath $chromeProfile -Rect $chromeRect -Since $chromeSince -Label 'Chrome (инспектор)'
        }
    } else {
        Write-Warn '   Chrome: не найден, и Chrome for Testing скачать не удалось.'
    }

    # ------------------------------ Firefox -----------------------------
    $firefoxExe = Find-BrowserPath -Kind 'firefox'
    if (-not $firefoxExe) {
        Write-Warn '   Firefox: не найден. Chrome-часть работает без него.'
    } else {
        $firefoxLaunchExe = $firefoxExe
        $runtimeExe       = $null

        try {
            if ($CensorTrackerEnabled) {
                # приватная копия FirefoxRuntime + политика Censor Tracker (как в обычных сессиях)
                $runtimeExe = Initialize-FirefoxRuntime -SourceExe $firefoxExe
            } else {
                $runtimeExe = Ensure-FirefoxRuntime -SourceExe $firefoxExe
            }
        } catch {
            Write-Warn ('   Firefox: не удалось подготовить приватную копию — ' + $_.Exception.Message)
            $runtimeExe = $null
        }
        if ($runtimeExe -and ($runtimeExe -eq $firefoxExe)) { $runtimeExe = $null }   # копия не удалась

        if ($runtimeExe) {
            $firefoxLaunchExe = $runtimeExe
            if ($CensorTrackerEnabled) {
                Write-Ok '   Firefox: Censor Tracker и прокси для temporary-mail.net включены (как в обычных сессиях).'
            }
            try {
                Initialize-FirefoxAutoConfig -RuntimeDir (Split-Path -Parent $runtimeExe) -ExtensionPaths @($extDir)
                Write-Ok '   Firefox: BlockSpy подключится автоматически при старте.'
            } catch {
                Write-Warn ('   Firefox: не удалось настроить автозагрузку BlockSpy — ' + $_.Exception.Message)
            }
        } else {
            Write-Warn '   Firefox: приватная копия недоступна, расширение придётся загрузить вручную (about:debugging).'
        }

        # профиль _AI-Inspector: те же user.js и предустановки Censor Tracker, что у обычных сессий
        $ffInfo  = Initialize-FirefoxInspectorProfile -ProfilePath (Join-Path $FirefoxRoot '_AI-Inspector')
        $ffSince = (Get-Date).AddSeconds(-2)
        $ffArgs  = @('-no-remote', '-profile', "`"$($ffInfo.Path)`"")
        if ($ffInfo.IsNew) { $ffArgs += $FirefoxUrl }
        Start-Process -FilePath $firefoxLaunchExe -ArgumentList $ffArgs | Out-Null
        Write-Ok '   Firefox: окно открыто.'
        if ($ffRect) {
            Set-WindowForProfile -ProcessName 'firefox' -ProfilePath $ffInfo.Path -Rect $ffRect -Since $ffSince -Label 'Firefox (инспектор)'
        }
    }

    Write-Host ''
    Write-Ok 'Инспектор запущен.'
    Write-Host ''
    Write-Host '   Как пользоваться:' -ForegroundColor White
    Write-Host '   1. В браузере нажмите на иконку 🧩 BlockSpy на панели.'
    Write-Host '   2. «Включить выбор блоков» → кликните по нужным блокам страницы.'
    Write-Host '   3. «Копировать всё» → вставьте текст в чат с ИИ.'
    Write-Host ''
    Write-Host '   Chrome — монитор 1 (chat.qwen.ai), Firefox — монитор 2 (temporary-mail.net).' -ForegroundColor DarkGray
    Write-Host '   Профили: ...\QwenSessions\Chrome\_AI-Inspector и ...\QwenSessions\Firefox\_AI-Inspector.' -ForegroundColor DarkGray
    Write-Host (("   Папка расширения: {0}") -f $extDir) -ForegroundColor DarkGray
    Write-Host ''
}

# ---------------------------- запуск Chrome ----------------------------
function Start-ChromeSessions {
    param(
        [int]$N,
        [string]$Exe,
        [System.Drawing.Rectangle]$Area,
        [string]$ExtensionPath
    )

    $tiles = @(Get-Tiles -Area $Area -N $N -Gap $Gap)

    for ($i = 1; $i -le $N; $i++) {
        $info        = Initialize-ChromeProfile -Index $i
        $profilePath = $info.Path
        $tile        = $tiles[$i - 1]

        $argList = @(
            "--user-data-dir=`"$profilePath`"",
            '--no-first-run',
            '--no-default-browser-check',
            '--disable-session-crashed-bubble',
            '--hide-crash-restore-bubble',
            '--disable-features=ChromeWhatsNewUI'
        )
        if ($ExtensionPath) {
            $argList += "--load-extension=`"$ExtensionPath`""
        }
        # Сайт открываем при первом запуске профиля или если сохранённых
        # вкладок нет (например, вкладку закрыли вручную). Иначе браузер
        # сам восстановит вкладки прошлой сессии.
        if ($info.IsNew -or (-not (Test-ChromeSessionExists -ProfilePath $profilePath))) {
            $argList += '--new-window'
            $argList += $ChromeUrl
        }
        $argList += "--window-position=$($tile.X),$($tile.Y)"
        $argList += "--window-size=$($tile.Width),$($tile.Height)"

        Start-Process -FilePath $Exe -ArgumentList $argList | Out-Null
        Write-Host ("   Chrome  Qwen-{0}   окно {1}x{2} @ {3},{4}" -f $i, $tile.Width, $tile.Height, $tile.X, $tile.Y) -ForegroundColor DarkGray
        Start-Sleep -Milliseconds 500
    }
}

# ---------------------------- запуск Firefox ---------------------------
function Start-FirefoxSessions {
    param(
        [int]$N,
        [string]$Exe
    )

    $since = (Get-Date).AddSeconds(-2)

    for ($i = 1; $i -le $N; $i++) {
        $info = Initialize-FirefoxProfile -Index $i
        $argList = @('-no-remote', '-profile', "`"$($info.Path)`"")
        if ($info.IsNew -or (-not (Test-FirefoxSessionExists -ProfilePath $info.Path))) {
            $argList += $FirefoxUrl
        }
        Start-Process -FilePath $Exe -ArgumentList $argList | Out-Null
        Write-Host ("   Firefox Qwen-{0}   профиль {1}" -f $i, $info.Path) -ForegroundColor DarkGray
        Start-Sleep -Milliseconds 400
    }
    return $since
}

# --------------- поиск окон браузера по профилю Qwen-N -----------------
function Get-BrowserWindowMap {
    param(
        [string]$ProcessName,   # chrome / firefox
        [string]$PathMarker,    # ...\QwenSessions\Chrome  или  ...\QwenSessions\Firefox
        [datetime]$Since
    )

    $map = @{}
    try {
        $procs = Get-CimInstance -ClassName Win32_Process -Filter ("Name='{0}.exe'" -f $ProcessName) -ErrorAction Stop
    } catch {
        return $map
    }

    foreach ($p in $procs) {
        $cl = $p.CommandLine
        if (-not $cl) { continue }
        if ($cl.IndexOf($PathMarker, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }

        $m = [regex]::Match($cl, 'Qwen-(\d+)')
        if (-not $m.Success) { continue }
        $idx = [int]$m.Groups[1].Value

        $proc = Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
        if (-not $proc) { continue }

        $st = $null
        try { $st = $proc.StartTime } catch { continue }
        if ($st -lt $Since) { continue }

        if ($proc.MainWindowHandle.ToInt64() -eq 0) { continue }
        if (-not $map.ContainsKey($idx)) {
            $map[$idx] = [pscustomobject]@{
                Handle    = $proc.MainWindowHandle
                StartTime = $st
                ProcessId = $proc.ProcessId
            }
        }
    }
    return $map
}

# ------------------- раскладка окон по сетке монитора ------------------
function Set-BrowserWindowLayout {
    param(
        [string]$ProcessName,
        [string]$PathMarker,
        [int]$Expected,
        [System.Drawing.Rectangle[]]$Tiles,
        [datetime]$Since,
        [string]$Label
    )

    Write-Host ("   {0}: размещаю окна по сетке..." -f $Label) -ForegroundColor DarkGray

    $deadline = (Get-Date).AddSeconds(45)
    $map = @{}
    while ((Get-Date) -lt $deadline) {
        $map = Get-BrowserWindowMap -ProcessName $ProcessName -PathMarker $PathMarker -Since $Since
        if ($map.Count -ge $Expected) { break }
        Start-Sleep -Milliseconds 700
    }

    if ($map.Count -eq 0) {
        Write-Warn ("   {0}: окна не найдены. Возможно, браузер уже был запущен с этими профилями — закройте его и попробуйте снова." -f $Label)
        return
    }

    # применяем дважды: браузер может восстановить своё положение после старта
    for ($pass = 1; $pass -le 2; $pass++) {
        foreach ($idx in $map.Keys) {
            $tileIndex = $idx - 1
            if ($tileIndex -lt 0 -or $tileIndex -ge $Tiles.Count) { continue }
            $t = $Tiles[$tileIndex]
            $flags = 0x0004 -bor 0x0010   # SWP_NOZORDER | SWP_NOACTIVATE
            [void][Qwen.Native]::SetWindowPos($map[$idx].Handle, [IntPtr]::Zero, $t.X, $t.Y, $t.Width, $t.Height, $flags)
        }
        if ($pass -lt 2) { Start-Sleep -Milliseconds 1500 }
    }

    if ($map.Count -lt $Expected) {
        Write-Warn ("   {0}: размещено окон {1} из {2}." -f $Label, $map.Count, $Expected)
    } else {
        Write-Ok ("   {0}: окон размещено: {1}." -f $Label, $map.Count)
    }
}

# --------- окно браузера, запущенного с отдельным профилем (пункт 7) ----
function Set-WindowForProfile {
    param(
        [string]$ProcessName,
        [string]$ProfilePath,
        [System.Drawing.Rectangle]$Rect,
        [datetime]$Since,
        [string]$Label
    )

    if (-not $ProfilePath -or $Rect.Width -le 0 -or $Rect.Height -le 0) { return }

    $handle   = [IntPtr]::Zero
    $deadline = (Get-Date).AddSeconds(45)

    while ((Get-Date) -lt $deadline) {
        try {
            $procs = Get-CimInstance -ClassName Win32_Process -Filter ("Name='{0}.exe'" -f $ProcessName) -ErrorAction Stop
        } catch {
            $procs = @()
        }

        foreach ($p in $procs) {
            $cl = $p.CommandLine
            if (-not $cl) { continue }
            if ($cl.IndexOf($ProfilePath, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }

            $proc = Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
            if (-not $proc) { continue }

            try { if ($proc.StartTime -lt $Since) { continue } } catch { continue }
            if ($proc.MainWindowHandle.ToInt64() -eq 0) { continue }

            $handle = $proc.MainWindowHandle
            break
        }

        if ($handle -ne [IntPtr]::Zero) { break }
        Start-Sleep -Milliseconds 700
    }

    if ($handle -eq [IntPtr]::Zero) {
        Write-Warn ("   {0}: окно не найдено — поставьте его вручную." -f $Label)
        return
    }

    # применяем дважды: браузер может восстановить своё положение после старта
    for ($pass = 1; $pass -le 2; $pass++) {
        $flags = 0x0004 -bor 0x0010   # SWP_NOZORDER | SWP_NOACTIVATE
        [void][Qwen.Native]::SetWindowPos($handle, [IntPtr]::Zero, $Rect.X, $Rect.Y, $Rect.Width, $Rect.Height, $flags)
        if ($pass -lt 2) { Start-Sleep -Milliseconds 1500 }
    }
    Write-Ok ("   {0}: окно размещено." -f $Label)
}

# ----------------------------- основной запуск --------------------------
function Invoke-Launch {
    param(
        [int]$SessionCount,
        [string]$TargetKind
    )

    if ($SessionCount -lt 1 -or $SessionCount -gt $MaxSessions) {
        throw "Количество сессий должно быть от 1 до $MaxSessions."
    }

    $screens = Get-ScreensInfo
    $primaryArea = $screens.Primary.WorkingArea

    Write-Host ''
    Write-Info ("Монитор 1 (основной): {0}x{1} @ {2},{3}" -f $primaryArea.Width, $primaryArea.Height, $primaryArea.X, $primaryArea.Y)
    if ($screens.Secondary) {
        $secArea = $screens.Secondary.WorkingArea
        Write-Info ("Монитор 2:            {0}x{1} @ {2},{3}" -f $secArea.Width, $secArea.Height, $secArea.X, $secArea.Y)
    } else {
        Write-Warn 'Монитор 2 не найден — окна Firefox откроются в обычном месте.'
    }
    Write-Host ''

    New-Item -ItemType Directory -Force -Path $ChromeRoot  | Out-Null
    New-Item -ItemType Directory -Force -Path $FirefoxRoot | Out-Null

    if ($TargetKind -eq 'both' -or $TargetKind -eq 'chrome') {
        $chromeExe = Find-BrowserPath -Kind 'chrome'
        if (-not $chromeExe) { throw 'Google Chrome не найден. Установите Chrome.' }

        $chromeMajor  = Get-ExeMajorVersion -Path $chromeExe
        $chromeLaunch = Resolve-ChromeForSessions -InstalledChrome $chromeExe -Major $chromeMajor

        $chromeExt = $null
        if ($HelperEnabled) {
            try {
                $helperDir = Sync-QwenHelper
                if ($chromeLaunch.AutoLoad) {
                    $chromeExt = $helperDir
                    Write-Ok ("   Chrome: автопомощник QwenHelper подключён ({0})." -f $chromeLaunch.Label)
                } else {
                    Write-Warn '   Chrome: автопомощник QwenHelper не подключить (нет Chrome for Testing) — сессии запустятся без него.'
                }
            } catch {
                Write-Warn ('   Chrome: QwenHelper — ' + $_.Exception.Message)
            }
        }

        $chromeSince = (Get-Date).AddSeconds(-2)
        Write-Info ("Chrome: запускаю сессий: {0}" -f $SessionCount)
        Start-ChromeSessions -N $SessionCount -Exe $chromeLaunch.Exe -Area $primaryArea -ExtensionPath $chromeExt
        $chromeTiles = @(Get-Tiles -Area $primaryArea -N $SessionCount -Gap $Gap)
        Set-BrowserWindowLayout -ProcessName 'chrome' -PathMarker $ChromeRoot -Expected $SessionCount -Tiles $chromeTiles -Since $chromeSince -Label 'Chrome'
    }

    if ($TargetKind -eq 'both' -or $TargetKind -eq 'firefox') {
        $firefoxExe = Find-BrowserPath -Kind 'firefox'
        if (-not $firefoxExe) { throw 'Mozilla Firefox не найден. Установите Firefox.' }

        # Расширения, которые AutoConfig приватной копии подключит при старте
        $ffAutoExts = @()
        if ($HelperEnabled) {
            try { $ffAutoExts += (Sync-QwenHelper) } catch { Write-Warn ('   Firefox: QwenHelper — ' + $_.Exception.Message) }
        }
        try { $ffAutoExts += (Sync-BlockSpy) } catch { }

        $firefoxLaunchExe = $firefoxExe
        if ($CensorTrackerEnabled -or $ffAutoExts.Count -gt 0) {
            try {
                $firefoxLaunchExe = Initialize-FirefoxRuntime -SourceExe $firefoxExe
            } catch {
                Write-Warn ('   Firefox: не удалось подготовить приватную копию — ' + $_.Exception.Message)
                $firefoxLaunchExe = $firefoxExe
            }
            if ($firefoxLaunchExe -eq $firefoxExe) {
                if ($CensorTrackerEnabled) {
                    Write-Warn '   Firefox: расширение Censor Tracker автоматически не установится (см. README).'
                }
                if ($ffAutoExts.Count -gt 0) {
                    Write-Warn '   Firefox: автопомощник не подключить — не удалось подготовить копию FirefoxRuntime.'
                }
            } else {
                if ($CensorTrackerEnabled) {
                    Write-Ok '   Firefox: Censor Tracker будет установлен автоматически (политика браузера).'
                }
                if ($ffAutoExts.Count -gt 0) {
                    try {
                        Initialize-FirefoxAutoConfig -RuntimeDir (Split-Path -Parent $firefoxLaunchExe) -ExtensionPaths $ffAutoExts
                        Write-Ok '   Firefox: автопомощник QwenHelper подключится автоматически при старте.'
                    } catch {
                        Write-Warn ('   Firefox: не удалось настроить автозагрузку расширений — ' + $_.Exception.Message)
                    }
                }
            }
        }

        Write-Info ("Firefox: запускаю сессий: {0}" -f $SessionCount)
        $ffSince = Start-FirefoxSessions -N $SessionCount -Exe $firefoxLaunchExe

        if ($screens.Secondary) {
            $ffTiles = @(Get-Tiles -Area $screens.Secondary.WorkingArea -N $SessionCount -Gap $Gap)
            Set-BrowserWindowLayout -ProcessName 'firefox' -PathMarker $FirefoxRoot -Expected $SessionCount -Tiles $ffTiles -Since $ffSince -Label 'Firefox'
        }
    }

    Write-Host ''
    Write-Ok 'Готово. Окна открыты, все сессии сохранены.'
    Write-Host ("Папка сессий: {0}" -f $RootDir) -ForegroundColor DarkGray
    Write-Host ''
}

# -------------------------------- меню ----------------------------------
function Read-SessionCount {
    while ($true) {
        $n = Read-Host ("Сколько сессий? (1-{0})" -f $MaxSessions)
        if ($n -match '^\d+$') {
            $val = [int]$n
            if ($val -ge 1 -and $val -le $MaxSessions) { return $val }
        }
        Write-Warn ("Введите число от 1 до {0}." -f $MaxSessions)
    }
}

function Show-MainMenu {
    while ($true) {
        Clear-Host
        Write-Host ''
        Write-Host '  =====================================================' -ForegroundColor DarkCyan
        Write-Host '    QWEN MULTI SESSIONS' -ForegroundColor Cyan
        Write-Host '    Chrome — монитор 1   |   Firefox — монитор 2' -ForegroundColor DarkCyan
        Write-Host '  =====================================================' -ForegroundColor DarkCyan
        Write-Host ''
        Write-Host '   1.  2 сессии      Chrome x2  +  Firefox x2'
        Write-Host '   2.  4 сессии      Chrome x4  +  Firefox x4'
        Write-Host '   3.  Другое количество (Chrome + Firefox)'
        Write-Host '   4.  Только Chrome'
        Write-Host '   5.  Только Firefox'
        Write-Host '   6.  Открыть папку сессий'
        Write-Host '   7.  Помоги ИИ доделать  (Chrome + Firefox, инспектор блоков)' -ForegroundColor Magenta
        Write-Host '   0.  Выход'
        Write-Host ''
        $choice = Read-Host '  Выбор'

        switch ($choice) {
            '1' { return @{ Sessions = 2; Kind = 'both' } }
            '2' { return @{ Sessions = 4; Kind = 'both' } }
            '3' { return @{ Sessions = (Read-SessionCount); Kind = 'both' } }
            '4' { return @{ Sessions = (Read-SessionCount); Kind = 'chrome' } }
            '5' { return @{ Sessions = (Read-SessionCount); Kind = 'firefox' } }
            '6' {
                New-Item -ItemType Directory -Force -Path $RootDir | Out-Null
                Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $RootDir) | Out-Null
            }
            '7' { return @{ Mode = 'inspector' } }
            '0' { return $null }
            default { }
        }
    }
}

# -------------------------------- main ---------------------------------
Initialize-Native

$selection = $null
if ($Count -ge 1) {
    $selection = @{ Sessions = $Count; Kind = $Target }
} else {
    $selection = Show-MainMenu
}

if ($selection) {
    try {
        if ($selection.Mode -eq 'inspector') {
            Invoke-InspectorMode
        } else {
            Invoke-Launch -SessionCount $selection.Sessions -TargetKind $selection.Kind
        }
    } catch {
        Write-Err ''
        Write-Err ('ОШИБКА: ' + $_.Exception.Message)
        Write-Err ''
        exit 1
    }
}
