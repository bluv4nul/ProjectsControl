[CmdletBinding()]
param(
    [string]$Platform,
    [string]$VanessaEpf,
    [switch]$Verify,
    [switch]$Panel,
    [string]$PanelResult
)

$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($true)
$work = Join-Path $PSScriptRoot '.runs'
$features = Join-Path $PSScriptRoot 'features'
$report = $null
New-Item -ItemType Directory -Force -Path $work | Out-Null

try {
    if (!$Platform) {
        $candidates = foreach ($root in @($env:ProgramFiles, ${env:ProgramFiles(x86)}) | Select-Object -Unique) {
            Get-ChildItem -Path "$root\1cv8\8.3.*\bin\1cv8c.exe","$root\1cv8t\8.3.*\bin\1cv8ct.exe" -File -ErrorAction SilentlyContinue |
                Where-Object { $_ -is [IO.FileInfo] }
        }
        $Platform = $candidates | Sort-Object -Property @{Expression = {[version]$_.Directory.Parent.Name}} -Descending |
            Select-Object -First 1 -ExpandProperty FullName
    }
    if (!$Platform) { throw 'Укажите путь к тонкому клиенту 1С через -Platform.' }
    $Platform = (Resolve-Path -LiteralPath $Platform).Path

    if (!$Panel -and !$VanessaEpf) {
        $VanessaEpf = Join-Path $PSScriptRoot 'vanessa-automation-single.epf'
        $sha256 = [Security.Cryptography.SHA256]::Create()
        try {
            $stream = [IO.File]::OpenRead($VanessaEpf)
            try { $hash = [BitConverter]::ToString($sha256.ComputeHash($stream)).Replace('-', '') }
            finally { $stream.Dispose() }
        } finally {
            $sha256.Dispose()
        }
        if ($hash -ne 'D0AB6FA4DF0E10082CAEB1A9951F9EC1803D334CEC6DAEF521FC52D315C0CEC2') {
            throw 'Контрольная сумма обработки Vanessa не совпала с проверенной сборкой.'
        }
    }
    if (!$Panel) { $VanessaEpf = (Resolve-Path -LiteralPath $VanessaEpf).Path }

    $run = Join-Path $work ([guid]::NewGuid().ToString('N').Substring(0, 12))
    $manager = Join-Path $run 'manager'
    $testClient = Join-Path $run 'client'
    $report = Join-Path $run 'junit'
    New-Item -ItemType Directory -Path $manager,$testClient,$report -Force | Out-Null
    $demo = Get-Item -LiteralPath (Join-Path $PSScriptRoot '../HW-19.11/Демонстрация/VoltMarket-1C.zip')
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zipFile = [IO.Compression.ZipFile]::OpenRead($demo.FullName)
    try {
        $databaseEntry = $zipFile.Entries | Where-Object { $_.FullName -match '(^|[/\\])database[/\\]1Cv8\.1CD$' } | Select-Object -First 1
        if (!$databaseEntry) { throw 'В архиве отсутствует демонстрационная база.' }
        $databaseFile = Join-Path $manager '1Cv8.1CD'
        [IO.Compression.ZipFileExtensions]::ExtractToFile($databaseEntry, $databaseFile)
        if (!$Panel) { Copy-Item -LiteralPath $databaseFile -Destination $testClient }
    } finally {
        $zipFile.Dispose()
    }

    if ($Panel) {
        $panelEpf = Join-Path $PSScriptRoot 'АвтотестыВольтМаркета.epf'
        if (!(Test-Path -LiteralPath $panelEpf)) { throw "Отсутствует обработка $panelEpf" }
        $arguments = 'ENTERPRISE /F "{0}" /N "Администратор" /Lru /Execute "{1}" /C"VoltMarketPanel|{2}" /Out "{2}\panel.log" /DisableStartupDialogs /AllowExecuteScheduledJobs -Off' -f $manager,$panelEpf,$run
        $panelProcess = Start-Process -FilePath $Platform -ArgumentList $arguments -PassThru
        Write-Host "Панель автотестов: $run"
        while (!$panelProcess.WaitForExit(700)) {
            $request = Get-ChildItem -LiteralPath $run -Filter '*.request' -File | Select-Object -First 1
            if (!$request) { continue }
            Rename-Item -LiteralPath $request.FullName -NewName ($request.BaseName + '.accepted')
            $resultFile = Join-Path $run ($request.BaseName + '.json')
            try {
                & $PSCommandPath -Platform $Platform -PanelResult $resultFile
            } catch {
                Write-Warning $_.Exception.Message
            }
        }
        return
    }

    $waitForReport = $Verify.IsPresent -or [bool]$PanelResult
    $settings = @{
        КаталогФич = $features
        ВыполнитьСценарии = $true
        ИнтервалВыполненияШагаЗаданныйПользователем = $(if ($Verify) {0.1} else {0.65})
        junitcreatereport = $true
        junitpath = $report
        logerrorstotext = $true
        texterrorslogname = (Join-Path $run 'errors')
        getactiveformdataonerror = $false
        getallformsdataonerror = $false
        CollectDataOnVariableValues = $false
        ЗавершитьРаботуСистемыПослеВыполненияВсехСценариев = $waitForReport
        closetestclient = $waitForReport
        КлиентыТестирования = @(@{
            Имя = 'ВольтМаркет'
            ТипКлиента = 'Тонкий'
            ПутьКИнфобазе = $testClient
            ДопПараметры = '/Lru /DisableStartupDialogs /DisableStartupMessages /AllowExecuteScheduledJobs -Off'
            ИмяКомпьютера = 'localhost'
        })
    }
    $params = Join-Path $run 'VAParams.json'
    [IO.File]::WriteAllText($params, ($settings | ConvertTo-Json -Depth 5), $utf8)

    $arguments = 'ENTERPRISE /F "{0}" /N "Администратор" /Lru /TestManager /Execute "{1}" /C"StartFeaturePlayer;ShowMainForm;UseEditor=False;VAParams={2}" /Out "{3}" /DisableStartupDialogs /DisableStartupMessages /AllowExecuteScheduledJobs -Off' -f $manager,$VanessaEpf,$params,(Join-Path $run 'manager.log')
    Write-Host "Результаты запуска: $run"
    # Оба окна должны быть видны на защите.
    $process = Start-Process -FilePath $Platform -ArgumentList $arguments -PassThru
    if ($waitForReport -and !$process.WaitForExit(480000)) {
        throw "Менеджер тестирования не завершился за 8 минут. Проверьте окно 1С и журнал в $run."
    }
    if ($PanelResult) {
        & (Join-Path $PSScriptRoot 'Write-RunResult.ps1') -Path $PanelResult -Features $features -JUnit $report
    }
    if ($Verify) {
        $results = @(Get-ChildItem -LiteralPath $report -Filter '*.xml' -Recurse)
        $cases = foreach ($file in $results) { ([xml](Get-Content -Raw -LiteralPath $file.FullName)).SelectNodes('//testcase') }
        $scenarioCount = @(Get-ChildItem -LiteralPath $settings.КаталогФич -Filter '*.feature' -Recurse |
            Select-String -Encoding UTF8 -Pattern '^\s*Сценарий:').Count
        if (!$scenarioCount -or @($cases).Count -ne $scenarioCount -or @($cases | Where-Object { $_.SelectSingleNode('failure | error | skipped') }).Count) {
            throw "Часть сценариев завершилась ошибкой или отчёт отсутствует. Проверьте $run."
        }
        Write-Host "Пройдено сценариев: $(@($cases).Count)"
    }
} catch {
    if ($PanelResult -and !(Test-Path -LiteralPath $PanelResult)) {
        & (Join-Path $PSScriptRoot 'Write-RunResult.ps1') -Path $PanelResult -Features $features -JUnit $report -Problem $_.Exception.Message
    }
    throw
}
