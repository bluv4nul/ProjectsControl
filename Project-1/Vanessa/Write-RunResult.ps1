param(
    [Parameter(Mandatory)][string]$Path,
    [string]$Features,
    [string]$JUnit,
    [string]$Problem
)

$expected = foreach ($feature in Get-ChildItem -LiteralPath $Features -Filter '*.feature' -Recurse | Sort-Object Name) {
    foreach ($line in Select-String -LiteralPath $feature.FullName -Encoding UTF8 -Pattern '^\s*Сценарий:\s*(.+)$') {
        $line.Matches[0].Groups[1].Value.Trim()
    }
}
$results = @{}
$failedSteps = @{}
if ($JUnit -and (Test-Path -LiteralPath $JUnit)) {
    foreach ($file in Get-ChildItem -LiteralPath $JUnit -Filter '*.xml' -Recurse) {
        $document = New-Object System.Xml.XmlDocument
        $document.Load($file.FullName)
        foreach ($case in $document.SelectNodes('//testcase')) {
            $failure = $case.SelectSingleNode('failure | error')
            $skipped = $case.SelectSingleNode('skipped')
            $status = if ($failure) { 'Ошибка' } elseif ($skipped) { 'Пропущен' } else { 'Успешно' }
            $details = if ($failure) { ($failure.InnerText -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -First 1) } else { '' }
            $results[$case.GetAttribute('name')] = @{ status = $status; seconds = $case.GetAttribute('time'); details = $details }
        }
    }
    $diagnostics = Join-Path (Split-Path -Parent $JUnit) 'errors'
    if (Test-Path -LiteralPath $diagnostics) {
        foreach ($file in Get-ChildItem -LiteralPath $diagnostics -Filter '*.json') {
            try {
                $diagnostic = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($diagnostic.ИмяСценария -and $diagnostic.ИмяШага) {
                    $failedSteps[$diagnostic.ИмяСценария] = $diagnostic.ИмяШага
                }
            } catch {
                Write-Warning "Не удалось прочитать подробности в $($file.Name)."
            }
        }
    }
}

$lines = foreach ($name in $expected) {
    if (!$results.ContainsKey($name)) { "Не выполнен  ·  $name"; continue }
    $item = $results[$name]
    "$($item.status)  ·  $name ($($item.seconds) с)"
    if ($item.status -eq 'Ошибка' -and $failedSteps[$name]) { "    Шаг: $($failedSteps[$name])" }
    if ($item.details) { "    $($item.details)" }
}
$passed = @($expected | Where-Object { $results[$_].status -eq 'Успешно' }).Count
$failed = @($expected | Where-Object { $results[$_].status -eq 'Ошибка' }).Count
$skipped = @($expected | Where-Object { $results[$_].status -eq 'Пропущен' }).Count
$missing = @($expected).Count - $passed - $failed - $skipped
$status = if ($Problem -or $missing) { 'Прогон не завершён' } elseif ($failed -or $skipped) { 'Есть ошибки или пропуски' } else { 'Успешно' }
$summary = "$status  ·  $passed из $(@($expected).Count) прошли"
$details = @("Ошибок: $failed   Пропущено: $skipped   Без результата: $missing", '') + @($lines)
if ($Problem) { $details += @('', $Problem) }
if ($JUnit) { $details += @('', "Отчёт JUnit: $JUnit") }
$output = @{ summary = $summary; details = ($details -join [Environment]::NewLine) }
$temp = "$Path.tmp"
[IO.File]::WriteAllText($temp, ($output | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($true)))
Move-Item -LiteralPath $temp -Destination $Path
