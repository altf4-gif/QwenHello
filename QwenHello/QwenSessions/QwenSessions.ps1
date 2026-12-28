<#
    QwenSessions.ps1 — мультисессии Chrome (монитор 1) + Firefox (монитор 2)
    -------------------------------------------------------------------------
    Chrome : N сессий Qwen-1..Qwen-N (или любые выбранные/новые Qwen-5, 6, ...)
             на основном мониторе (chat.qwen.ai)
    Firefox: N сессий Qwen-1..Qwen-N (или новые Qwen-5, 6, ...)
             на втором мониторе (temporary-mail.net)
             + автоматическая установка Censor Tracker и прокси для доменов
               из $ProxyDomains (по умолчанию temporary-mail.net)
    Профили (логины, cookies, вкладки) сохраняются между запусками.

    Автопомощник QwenHelper (расширение, подключается автоматически):
      • сайт не загрузился за 10 секунд — сначала активно проверяет вкладку
        (работает и для уже авторизованных сессий Qwen, не открывая лишних
        вкладок на загруженных страницах; во время капчи повторы на паузе),
        а если страница действительно не загрузилась — Chrome откроет новую
        вкладку с тем же сайтом, Firefox перезагрузит вкладку;
      • Qwen — сразу нажимает «Зарегистрироваться» (если вход ещё не выполнен);
      • temporary-mail — жмёт «Change», пока в поле не появится адрес @gmail.com,
        затем «Activate».

    Пункт меню 7 «Помоги ИИ доделать»: Chrome + Firefox с расширением
    BlockSpy — кликаете по блокам страницы и копируете их HTML/CSS/XPath,
    чтобы передать ИИ для автоматизации.

    Пункт меню 8 «Создать новые сессии далее»: автоматически продолжает
    нумерацию после уже существующих профилей (например Qwen-5, Qwen-6, ...),
    не трогая уже созданные и авторизованные Qwen-1..4, либо открывает
    указанный диапазон (напр. 5-8) / список номеров (напр. 5,6,9).

    Запуск:  QwenSessions.bat                  -> меню
             QwenSessions.bat 2                -> Chrome x2 + Firefox x2 (Qwen-1..2)
             QwenSessions.bat 4                -> Chrome x4 + Firefox x4 (Qwen-1..4)
             QwenSessions.bat 3 chrome         -> только Chrome (Qwen-1..3)
             QwenSessions.bat 2 firefox        -> только Firefox (Qwen-1..2)
             QwenSessions.bat new 2            -> 2 новых профиля после существующих (напр. Qwen-5, 6)
             QwenSessions.bat 2 new chrome     -> 2 новых профиля только Chrome
             QwenSessions.bat 5-8              -> открыть/создать профили Qwen-5..Qwen-8
             QwenSessions.bat 5-8 firefox      -> открыть/создать Qwen-5..Qwen-8 только в Firefox
#>

param(
    [string]$Arg1 = '',
    [string]$Arg2 = '',
    [string]$Arg3 = ''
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
#   • не загрузился за 10 секунд — активная проверка готовности (не трогает
#     уже загруженные и авторизованные сессии и капчу), затем повтор;
#   • Qwen — автоклик по кнопке «Зарегистрироваться» (если не выполнен вход);
#   • temporary-mail — «Change», пока не появится адрес @gmail.com, затем «Activate».
$HelperEnabled = $true

$MaxSessions = 12                               # максимум окон за один запуск (номера Qwen-N не ограничены 12)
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
        # Открываем с FileShare.ReadWrite, чтобы не спотыкаться о временную блокировку файла
        $fs = [System.IO.FileStream]::new($latest.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $bytes = New-Object byte[] $fs.Length
            [void]$fs.Read($bytes, 0, $bytes.Length)
        } finally {
            $fs.Dispose()
        }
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

function Test-ChromeProfileRunning {
    param([string]$ProfilePath)

    try {
        $procs = Get-CimInstance -ClassName Win32_Process -Filter "Name='chrome.exe'" -ErrorAction Stop
    } catch {
        return $false
    }

    $needleQuote = $ProfilePath + '"'
    $needleSlash = $ProfilePath + '\'
    $needleSpace = $ProfilePath + ' '
    foreach ($p in $procs) {
        $cl = $p.CommandLine
        if (-not $cl) { continue }
        if ($cl.IndexOf($needleQuote, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $cl.IndexOf($needleSlash, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $cl.IndexOf($needleSpace, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $cl.TrimEnd().EndsWith($ProfilePath, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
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
        [int[]]$ProfileNumbers,
        [string]$Exe,
        [System.Drawing.Rectangle]$Area,
        [string]$ExtensionPath
    )

    $launched = New-Object System.Collections.Generic.List[int]
    if ($ProfileNumbers.Count -eq 0) {
        return [pscustomobject]@{ Launched = $launched.ToArray() }
    }

    $tiles = @(Get-Tiles -Area $Area -N $ProfileNumbers.Count -Gap $Gap)

    for ($k = 0; $k -lt $ProfileNumbers.Count; $k++) {
        $idx         = $ProfileNumbers[$k]
        $info        = Initialize-ChromeProfile -Index $idx
        $profilePath = $info.Path
        $tile        = $tiles[$k]

        if (Test-ChromeProfileRunning -ProfilePath $profilePath) {
            Write-Warn ("   Chrome  Qwen-{0}   уже запущен — пропускаю (закройте окно, чтобы перезапустить)." -f $idx)
            continue
        }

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
        $launched.Add($idx)
        Write-Host ("   Chrome  Qwen-{0}   окно {1}x{2} @ {3},{4}" -f $idx, $tile.Width, $tile.Height, $tile.X, $tile.Y) -ForegroundColor DarkGray
        Start-Sleep -Milliseconds 500
    }

    return [pscustomobject]@{ Launched = $launched.ToArray() }
}

# ---------------------------- запуск Firefox ---------------------------
function Start-FirefoxSessions {
    param(
        [int[]]$ProfileNumbers,
        [string]$Exe
    )

    $since    = (Get-Date).AddSeconds(-2)
    $launched = New-Object System.Collections.Generic.List[int]

    foreach ($idx in $ProfileNumbers) {
        $info = Initialize-FirefoxProfile -Index $idx
        $argList = @('-no-remote', '-profile', "`"$($info.Path)`"")
        if ($info.IsNew -or (-not (Test-FirefoxSessionExists -ProfilePath $info.Path))) {
            $argList += $FirefoxUrl
        }
        Start-Process -FilePath $Exe -ArgumentList $argList | Out-Null
        $launched.Add($idx)
        Write-Host ("   Firefox Qwen-{0}   профиль {1}" -f $idx, $info.Path) -ForegroundColor DarkGray
        Start-Sleep -Milliseconds 400
    }
    return [pscustomobject]@{ Since = $since; Launched = $launched.ToArray() }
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

        $m = [regex]::Match($cl, '[\\/]Qwen-(\d+)(?=["\s\\/]|$)')
        if (-not $m.Success) {
            $m = [regex]::Match($cl, 'Qwen-(\d+)')
            if (-not $m.Success) { continue }
        }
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
        [int[]]$ProfileNumbers,
        [System.Drawing.Rectangle[]]$Tiles,
        [datetime]$Since,
        [string]$Label
    )

    $expected = $ProfileNumbers.Count
    if ($expected -eq 0) { return }

    $tileByProfile = @{}
    for ($k = 0; $k -lt $expected; $k++) {
        $tileByProfile[$ProfileNumbers[$k]] = $Tiles[$k]
    }

    Write-Host ("   {0}: размещаю окна по сетке..." -f $Label) -ForegroundColor DarkGray

    $deadline = (Get-Date).AddSeconds(45)
    $map = @{}
    $found = 0
    while ((Get-Date) -lt $deadline) {
        $map = Get-BrowserWindowMap -ProcessName $ProcessName -PathMarker $PathMarker -Since $Since
        $found = 0
        foreach ($idx in $ProfileNumbers) {
            if ($map.ContainsKey($idx)) { $found++ }
        }
        if ($found -ge $expected) { break }
        Start-Sleep -Milliseconds 700
    }

    if ($found -eq 0) {
        Write-Warn ("   {0}: окна не найдены. Возможно, браузер уже был запущен с этими профилями — закройте его и попробуйте снова." -f $Label)
        return
    }

    # применяем дважды: браузер может восстановить своё положение после старта
    for ($pass = 1; $pass -le 2; $pass++) {
        foreach ($idx in $ProfileNumbers) {
            if (-not $map.ContainsKey($idx)) { continue }
            $t = $tileByProfile[$idx]
            $flags = 0x0004 -bor 0x0010   # SWP_NOZORDER | SWP_NOACTIVATE
            [void][Qwen.Native]::SetWindowPos($map[$idx].Handle, [IntPtr]::Zero, $t.X, $t.Y, $t.Width, $t.Height, $flags)
        }
        if ($pass -lt 2) { Start-Sleep -Milliseconds 1500 }
    }

    if ($found -lt $expected) {
        Write-Warn ("   {0}: размещено окон {1} из {2}." -f $Label, $found, $expected)
    } else {
        Write-Ok ("   {0}: окон размещено: {1}." -f $Label, $found)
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

# ----------------------- профили и выбор номеров ------------------------
function Format-ProfileList {
    param([int[]]$Numbers)

    if (-not $Numbers -or $Numbers.Count -eq 0) { return 'нет' }
    if ($Numbers.Count -gt 8 -and (($Numbers[$Numbers.Count - 1] - $Numbers[0] + 1) -eq $Numbers.Count)) {
        return ("Qwen-{0}..Qwen-{1}" -f $Numbers[0], $Numbers[$Numbers.Count - 1])
    }
    return (($Numbers | ForEach-Object { "Qwen-$_" }) -join ', ')
}

function Get-ExistingProfiles {
    param([string]$BaseDir)

    $nums = New-Object System.Collections.Generic.List[int]
    if (-not (Test-Path -LiteralPath $BaseDir)) { return ,@() }

    try {
        $dirs = @(Get-ChildItem -LiteralPath $BaseDir -Directory -Filter 'Qwen-*' -ErrorAction Stop)
        foreach ($d in $dirs) {
            if ($d.Name -match '^Qwen-(\d+)$') {
                $n = [int]$Matches[1]
                if ($n -ge 1) { $nums.Add($n) }
            }
        }
    } catch { }

    return ,@($nums | Sort-Object -Unique)
}

function Get-ProfileSummary {
    $chromeNums  = @(Get-ExistingProfiles -BaseDir $ChromeRoot)
    $firefoxNums = @(Get-ExistingProfiles -BaseDir $FirefoxRoot)
    $combined    = @($chromeNums) + @($firefoxNums)
    $unique      = @($combined | Sort-Object -Unique)

    $maxNum = 0
    if ($unique.Count -gt 0) {
        $maxNum = [int](($unique | Measure-Object -Maximum).Maximum)
    }

    return [pscustomobject]@{
        ChromeExisting  = $chromeNums
        FirefoxExisting = $firefoxNums
        AllExisting     = $unique
        MaxNumber       = $maxNum
        NextNumber      = $maxNum + 1
    }
}

function Resolve-NewProfileNumbers {
    param(
        [string]$Spec,
        [int]$StartNumber = 1
    )

    $clean = ($Spec -replace '(?i)\bqwen-', '').Trim()
    if ($clean -eq '') { $clean = '2' }

    if ($StartNumber -lt 1) { $StartNumber = 1 }

    # Диапазон: например 5-8 или 5..8
    if ($clean -match '^\s*(\d+)\s*(?:-|\.\.)\s*(\d+)\s*$') {
        $from = [int]$Matches[1]
        $to   = [int]$Matches[2]
        if ($from -lt 1) { throw 'Номер профиля должен быть не меньше 1.' }
        if ($to -lt $from) { throw 'Конечный номер диапазона должен быть не меньше начального.' }
        $span = $to - $from + 1
        if ($span -gt $MaxSessions) {
            throw "За один запуск можно открыть не больше $MaxSessions окон (в диапазоне $from-$to — $span)."
        }
        return ,@($from..$to)
    }

    # Список через запятую/точку с запятой: например 5,6,9
    if ($clean -match '[,;]') {
        $parts = @($clean -split '[,;]')
        $list  = New-Object System.Collections.Generic.List[int]
        foreach ($p in $parts) {
            $t = $p.Trim()
            if ($t -eq '') { continue }
            if ($t -notmatch '^\d+$') {
                throw "Некорректный номер профиля: '$t'. Укажите числа через запятую, например 5,6,9."
            }
            $v = [int]$t
            if ($v -lt 1) { throw 'Номер профиля должен быть не меньше 1.' }
            if (-not $list.Contains($v)) { $list.Add($v) }
        }
        if ($list.Count -eq 0) {
            throw 'Укажите хотя бы один номер профиля.'
        }
        if ($list.Count -gt $MaxSessions) {
            throw "За один запуск можно открыть не больше $MaxSessions окон."
        }
        return ,@($list.ToArray() | Sort-Object)
    }

    # Одно число N -> N новых профилей, начиная с $StartNumber
    if ($clean -match '^\d+$') {
        $cnt = [int]$clean
        if ($cnt -lt 1 -or $cnt -gt $MaxSessions) {
            throw "Введите количество от 1 до $MaxSessions, диапазон (напр. 5-8) или список через запятую (напр. 5,6,9)."
        }
        $end = $StartNumber + $cnt - 1
        return ,@($StartNumber..$end)
    }

    throw "Не удалось разобрать '$Spec'. Введите число (напр. 2 или 4), диапазон (напр. 5-8) или список через запятую (напр. 5,6,9)."
}

function Test-IsTargetKind {
    param([string]$Value)
    return ($Value -eq 'both' -or $Value -eq 'chrome' -or $Value -eq 'firefox')
}

function Read-TargetKind {
    Write-Host ''
    Write-Host '   Браузеры:' -ForegroundColor DarkCyan
    Write-Host '     1. Chrome + Firefox (Enter)'
    Write-Host '     2. Только Chrome'
    Write-Host '     3. Только Firefox'
    $t = [string](Read-Host '   Выбор')
    $t = $t.Trim()
    switch ($t) {
        ''  { return 'both' }
        '1' { return 'both' }
        '2' { return 'chrome' }
        '3' { return 'firefox' }
        default {
            Write-Warn 'Неизвестный выбор — использую Chrome + Firefox.'
            return 'both'
        }
    }
}

function Read-NewProfilesSelection {
    $summary = Get-ProfileSummary
    Write-Host ''
    if ($summary.AllExisting.Count -gt 0) {
        Write-Host ('   Уже есть профили: {0}' -f (Format-ProfileList -Numbers $summary.AllExisting)) -ForegroundColor DarkGray
        Write-Host ('   Следующие свободные: с Qwen-{0}' -f $summary.NextNumber) -ForegroundColor Cyan
    } else {
        Write-Host '   Пока нет созданных профилей — нумерация начнётся с Qwen-1.' -ForegroundColor DarkGray
    }
    Write-Host ''

    $nums = $null
    while ($true) {
        $hintFrom = $summary.NextNumber
        $hintTo   = $summary.NextNumber + 3
        $raw = [string](Read-Host ("   Сколько новых сессий создать? (Enter = 2, можно число напр. 4, диапазон напр. {0}-{1}, 0 = назад)" -f $hintFrom, $hintTo))
        $raw = $raw.Trim()
        if ($raw -eq '0') { return $null }

        if ($raw -eq '') {
            $nums = @(Resolve-NewProfileNumbers -Spec '2' -StartNumber $summary.NextNumber)
            break
        }
        try {
            $nums = @(Resolve-NewProfileNumbers -Spec $raw -StartNumber $summary.NextNumber)
            break
        } catch {
            Write-Warn $_.Exception.Message
        }
    }

    $existingSet = @{}
    foreach ($e in $summary.AllExisting) { $existingSet[$e] = $true }
    $newNums = @($nums | Where-Object { -not $existingSet.ContainsKey($_) })
    $oldNums = @($nums | Where-Object { $existingSet.ContainsKey($_) })

    Write-Host ''
    if ($newNums.Count -gt 0 -and $oldNums.Count -gt 0) {
        Write-Info ('   Будут открыты: {0} (новые: {1}; уже существующие: {2})' -f (Format-ProfileList -Numbers $nums), (Format-ProfileList -Numbers $newNums), (Format-ProfileList -Numbers $oldNums))
    } elseif ($newNums.Count -gt 0) {
        Write-Info ('   Будут созданы и открыты новые профили: {0}' -f (Format-ProfileList -Numbers $nums))
    } else {
        Write-Info ('   Будут открыты существующие профили: {0}' -f (Format-ProfileList -Numbers $nums))
    }

    $target = Read-TargetKind
    return @{ ProfileNumbers = $nums; Kind = $target }
}

function Resolve-CliSelection {
    param(
        [string]$A1,
        [string]$A2,
        [string]$A3
    )

    $s1 = $A1.Trim()
    $s2 = $A2.Trim()
    $s3 = $A3.Trim()

    $target = 'both'
    if (Test-IsTargetKind -Value $s2.ToLowerInvariant()) { $target = $s2.ToLowerInvariant() }
    if (Test-IsTargetKind -Value $s3.ToLowerInvariant()) { $target = $s3.ToLowerInvariant() }

    $isNewMode = ($s1.ToLowerInvariant() -eq 'new' -or $s1.ToLowerInvariant() -eq 'next' -or
                  $s2.ToLowerInvariant() -eq 'new' -or $s2.ToLowerInvariant() -eq 'next')
    if ($isNewMode) {
        $summary = Get-ProfileSummary
        $spec = ''
        if ($s1.ToLowerInvariant() -eq 'new' -or $s1.ToLowerInvariant() -eq 'next') {
            if ($s2 -ne '' -and -not (Test-IsTargetKind -Value $s2.ToLowerInvariant())) {
                $spec = $s2
            }
        } else {
            $spec = $s1
        }
        if ($spec -eq '') { $spec = '2' }
        $nums = @(Resolve-NewProfileNumbers -Spec $spec -StartNumber $summary.NextNumber)
        return @{ ProfileNumbers = $nums; Kind = $target }
    }

    if ($s1 -eq '') { return $null }

    if (Test-IsTargetKind -Value $s1.ToLowerInvariant()) {
        throw "Неизвестный режим запуска: '$s1'. Укажите число (напр. 2), диапазон (напр. 5-8) или 'new'."
    }

    if ($s1 -match '[-,;.]') {
        $nums = @(Resolve-NewProfileNumbers -Spec $s1 -StartNumber 1)
        return @{ ProfileNumbers = $nums; Kind = $target }
    }

    if ($s1 -match '^\d+$') {
        $val = [int]$s1
        if ($val -lt 1 -or $val -gt $MaxSessions) {
            throw "Количество сессий должно быть от 1 до $MaxSessions (для профилей с большими номерами используйте диапазон, напр. 13-$($MaxSessions + 4), или режим new)."
        }
        return @{ ProfileNumbers = @(1..$val); Kind = $target }
    }

    throw "Не удалось разобрать аргументы: '$s1'. Примеры: QwenSessions.bat 2 | QwenSessions.bat new 2 | QwenSessions.bat 5-8"
}

# ----------------------------- основной запуск --------------------------
function Invoke-Launch {
    param(
        [int[]]$ProfileNumbers,
        [string]$TargetKind
    )

    $ProfileNumbers = @($ProfileNumbers | Where-Object { $_ -ge 1 } | Sort-Object -Unique)
    if ($ProfileNumbers.Count -lt 1 -or $ProfileNumbers.Count -gt $MaxSessions) {
        throw "Количество сессий за один запуск должно быть от 1 до $MaxSessions."
    }

    $listLabel   = Format-ProfileList -Numbers $ProfileNumbers
    $screens     = Get-ScreensInfo
    $primaryArea = $screens.Primary.WorkingArea

    Write-Host ''
    Write-Info ("Профили к запуску: {0}" -f $listLabel)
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
        Write-Info ("Chrome: запускаю сессий: {0} ({1})" -f $ProfileNumbers.Count, $listLabel)
        $chromeRes      = Start-ChromeSessions -ProfileNumbers $ProfileNumbers -Exe $chromeLaunch.Exe -Area $primaryArea -ExtensionPath $chromeExt
        $chromeLaunched = @($chromeRes.Launched)
        if ($chromeLaunched.Count -gt 0) {
            $chromeTiles = @(Get-Tiles -Area $primaryArea -N $chromeLaunched.Count -Gap $Gap)
            Set-BrowserWindowLayout -ProcessName 'chrome' -PathMarker $ChromeRoot -ProfileNumbers $chromeLaunched -Tiles $chromeTiles -Since $chromeSince -Label 'Chrome'
        }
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

        Write-Info ("Firefox: запускаю сессий: {0} ({1})" -f $ProfileNumbers.Count, $listLabel)
        $ffRes      = Start-FirefoxSessions -ProfileNumbers $ProfileNumbers -Exe $firefoxLaunchExe
        $ffLaunched = @($ffRes.Launched)

        if ($screens.Secondary -and $ffLaunched.Count -gt 0) {
            $ffTiles = @(Get-Tiles -Area $screens.Secondary.WorkingArea -N $ffLaunched.Count -Gap $Gap)
            Set-BrowserWindowLayout -ProcessName 'firefox' -PathMarker $FirefoxRoot -ProfileNumbers $ffLaunched -Tiles $ffTiles -Since $ffRes.Since -Label 'Firefox'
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
        $summary = Get-ProfileSummary

        Write-Host ''
        Write-Host '  =====================================================' -ForegroundColor DarkCyan
        Write-Host '    QWEN MULTI SESSIONS' -ForegroundColor Cyan
        Write-Host '    Chrome — монитор 1   |   Firefox — монитор 2' -ForegroundColor DarkCyan
        Write-Host '  =====================================================' -ForegroundColor DarkCyan
        Write-Host ''
        if ($summary.AllExisting.Count -gt 0) {
            Write-Host ('   Профили: {0}  (следующий новый: Qwen-{1})' -f (Format-ProfileList -Numbers $summary.AllExisting), $summary.NextNumber) -ForegroundColor DarkGray
            Write-Host ''
        }
        Write-Host '   1.  2 сессии      Chrome x2  +  Firefox x2  (Qwen-1..2)'
        Write-Host '   2.  4 сессии      Chrome x4  +  Firefox x4  (Qwen-1..4)'
        Write-Host '   3.  Другое количество (Chrome + Firefox, с Qwen-1)'
        Write-Host '   4.  Только Chrome'
        Write-Host '   5.  Только Firefox'
        Write-Host '   6.  Открыть папку сессий'
        Write-Host '   7.  Помоги ИИ доделать  (Chrome + Firefox, инспектор блоков)' -ForegroundColor Magenta
        Write-Host ('   8.  Создать новые сессии далее (с Qwen-{0}, диапазон или список)' -f $summary.NextNumber) -ForegroundColor Green
        Write-Host '   0.  Выход'
        Write-Host ''
        $choice = Read-Host '  Выбор'

        switch ($choice) {
            '1' { return @{ ProfileNumbers = @(1, 2); Kind = 'both' } }
            '2' { return @{ ProfileNumbers = @(1, 2, 3, 4); Kind = 'both' } }
            '3' { return @{ ProfileNumbers = @(1..(Read-SessionCount)); Kind = 'both' } }
            '4' { return @{ ProfileNumbers = @(1..(Read-SessionCount)); Kind = 'chrome' } }
            '5' { return @{ ProfileNumbers = @(1..(Read-SessionCount)); Kind = 'firefox' } }
            '6' {
                New-Item -ItemType Directory -Force -Path $RootDir | Out-Null
                Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $RootDir) | Out-Null
            }
            '7' { return @{ Mode = 'inspector' } }
            '8' {
                $sel = Read-NewProfilesSelection
                if ($sel) { return $sel }
            }
            '0' { return $null }
            default { }
        }
    }
}

# -------------------------------- main ---------------------------------
Initialize-Native

$selection = $null
try {
    $selection = Resolve-CliSelection -A1 $Arg1 -A2 $Arg2 -A3 $Arg3
    if (-not $selection) {
        $selection = Show-MainMenu
    }
} catch {
    Write-Err ''
    Write-Err ('ОШИБКА: ' + $_.Exception.Message)
    Write-Err ''
    exit 1
}

if ($selection) {
    try {
        if ($selection.Mode -eq 'inspector') {
            Invoke-InspectorMode
        } else {
            Invoke-Launch -ProfileNumbers $selection.ProfileNumbers -TargetKind $selection.Kind
        }
    } catch {
        Write-Err ''
        Write-Err ('ОШИБКА: ' + $_.Exception.Message)
        Write-Err ''
        exit 1
    }
}
