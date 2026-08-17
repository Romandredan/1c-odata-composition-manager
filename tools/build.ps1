<#
.SYNOPSIS
    Собирает внешнюю обработку «Настройка состава OData» из XML-исходников.

.DESCRIPTION
    Запускает конфигуратор в пакетном режиме с ключом
    /LoadExternalDataProcessorOrReportFromFiles.

    Обработка не использует типов прикладной конфигурации: единственный ссылочный
    тип в её форме — ExternalDataProcessorObject.НастройкаСоставаOData, то есть она
    сама. Поэтому сборка идёт против пустой временной базы, и разворачивать
    УТ/ERP/БП ради сборки не нужно. Временная база создаётся и удаляется скриптом.

    Путь к платформе определяется автоматически: берётся старшая версия из
    C:\Program Files\1cv8 и C:\Program Files (x86)\1cv8. Задать явно — параметр -V8Path.

.PARAMETER V8Path
    Каталог bin платформы либо полный путь к 1cv8.exe. По умолчанию — автоопределение.

.PARAMETER InfoBasePath
    Каталог существующей файловой базы. По умолчанию создаётся временная пустая база.

.PARAMETER SourceFile
    Корневой XML исходников обработки.

.PARAMETER OutputFile
    Путь к собираемому EPF.

.PARAMETER Release
    После успешной сборки скопировать результат в releases/ — каталог публикуемых
    сборок, единственный, откуда .epf попадает в git.

.EXAMPLE
    powershell -NoProfile -File tools/build.ps1

.EXAMPLE
    powershell -NoProfile -File tools/build.ps1 -Release

.EXAMPLE
    powershell -NoProfile -File tools/build.ps1 -InfoBasePath "C:\Bases\Test" -V8Path "C:\Program Files (x86)\1cv8\8.3.27.1688"
#>
[CmdletBinding()]
param(
    [string]$V8Path,
    [string]$InfoBasePath,
    [string]$SourceFile = "src/epf/НастройкаСоставаOData.xml",
    [string]$OutputFile = "build/НастройкаСоставаOData.epf",
    [switch]$Release
)

$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot

function Resolve-RepoPath {
    param([string]$Path)
    if ([System.IO.Path]::IsPathRooted($Path)) { return $Path }
    return (Join-Path $RepoRoot $Path)
}

function Find-Platform {
    param([string]$Hint)

    if ($Hint) {
        if ($Hint -like "*1cv8.exe") {
            if (-not (Test-Path $Hint)) { throw "Не найден 1cv8.exe по указанному пути: $Hint" }
            return $Hint
        }
        foreach ($candidate in @((Join-Path $Hint "1cv8.exe"), (Join-Path $Hint "bin\1cv8.exe"))) {
            if (Test-Path $candidate) { return $candidate }
        }
        throw "В каталоге не найден 1cv8.exe: $Hint"
    }

    $roots = @("C:\Program Files\1cv8", "C:\Program Files (x86)\1cv8") | Where-Object { Test-Path $_ }
    $found = @()
    foreach ($root in $roots) {
        $found += Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^\d+\.\d+\.\d+\.\d+$' -and (Test-Path (Join-Path $_.FullName "bin\1cv8.exe")) } |
            ForEach-Object { [PSCustomObject]@{ Version = [version]$_.Name; Exe = (Join-Path $_.FullName "bin\1cv8.exe") } }
    }
    if ($found.Count -eq 0) {
        throw "Платформа 1С:Предприятие не найдена. Укажите путь параметром -V8Path."
    }
    return ($found | Sort-Object Version -Descending | Select-Object -First 1).Exe
}

$exe = Find-Platform -Hint $V8Path
Write-Host "Платформа: $exe"

$sourcePath = Resolve-RepoPath $SourceFile
if (-not (Test-Path $sourcePath)) { throw "Не найден файл исходников: $sourcePath" }

$outputPath = Resolve-RepoPath $OutputFile
$outputDir = Split-Path -Parent $outputPath
if (-not (Test-Path $outputDir)) { New-Item -ItemType Directory -Path $outputDir -Force | Out-Null }
if (Test-Path $outputPath) { Remove-Item $outputPath -Force }

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("odata_epf_build_" + [System.Guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
$logFile = Join-Path $tempRoot "build.log"

$createdInfoBase = $null
try {
    if (-not $InfoBasePath) {
        $createdInfoBase = Join-Path $tempRoot "infobase"
        New-Item -ItemType Directory -Path $createdInfoBase -Force | Out-Null
        Write-Host "Создаю временную пустую базу: $createdInfoBase"
        $createArgs = @("CREATEINFOBASE", "File=`"$createdInfoBase`";", "/DisableStartupDialogs", "/Out", "`"$logFile`"")
        $createProc = Start-Process -FilePath $exe -ArgumentList $createArgs -NoNewWindow -Wait -PassThru
        if ($createProc.ExitCode -ne 0) {
            if (Test-Path $logFile) { Write-Host (Get-Content $logFile -Raw) }
            throw "Не удалось создать временную базу (код $($createProc.ExitCode))."
        }
        $InfoBasePath = $createdInfoBase
    }

    Write-Host "База сборки: $InfoBasePath"
    Write-Host "Исходники:   $sourcePath"
    Write-Host "Результат:   $outputPath"

    $buildArgs = @(
        "DESIGNER",
        "/F", "`"$InfoBasePath`"",
        "/LoadExternalDataProcessorOrReportFromFiles", "`"$sourcePath`"", "`"$outputPath`"",
        "/Out", "`"$logFile`"",
        "/DisableStartupDialogs"
    )
    $buildProc = Start-Process -FilePath $exe -ArgumentList $buildArgs -NoNewWindow -Wait -PassThru
    $exitCode = $buildProc.ExitCode

    if (Test-Path $logFile) {
        $log = Get-Content $logFile -Raw -ErrorAction SilentlyContinue
        if ($log -and $log.Trim()) {
            Write-Host "--- Лог конфигуратора ---"
            Write-Host $log
            Write-Host "--- Конец лога ---"
        }
    }

    # Нулевой код возврата без файла на выходе — ложный успех, конфигуратор так умеет.
    $built = (Test-Path $outputPath) -and ((Get-Item $outputPath).Length -gt 0)
    if ($exitCode -ne 0) { throw "Сборка завершилась с ошибкой (код $exitCode)." }
    if (-not $built) { throw "Код возврата 0, но файл $outputPath не создан либо пуст." }

    $info = Get-Item $outputPath
    Write-Host "Собрано: $($info.FullName) ($($info.Length) байт, $($info.LastWriteTime))" -ForegroundColor Green

    if ($Release) {
        $releaseDir = Join-Path $RepoRoot "releases"
        if (-not (Test-Path $releaseDir)) { New-Item -ItemType Directory -Path $releaseDir -Force | Out-Null }
        $releasePath = Join-Path $releaseDir $info.Name
        Copy-Item $outputPath $releasePath -Force
        Write-Host "Опубликовано в релизы: $releasePath" -ForegroundColor Green
    }
}
finally {
    if (Test-Path $tempRoot) {
        Remove-Item $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
