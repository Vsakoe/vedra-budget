#Requires -Version 7.0
[CmdletBinding()]
param(
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9-]*$')]
    [string]$Owner,

    [ValidatePattern('^[a-zA-Z0-9_-][a-zA-Z0-9._-]{0,99}$')]
    [string]$Name = 'vedra-budget'
)

$ErrorActionPreference = 'Stop'
$sourceOwner = 'artemkisel841-png'
$sourceRepo = "$sourceOwner/vedra-budget"
$budgetBranch = 'budget-data'
$workflowFile = 'update-budget.yml'

if (-not (Get-Command gh -ErrorAction SilentlyContinue)) {
    throw 'Установите GitHub CLI и войдите через gh auth login --hostname github.com --web.'
}
$token = & gh auth token --hostname github.com
if ($LASTEXITCODE -ne 0 -or -not $token) {
    throw 'Войдите в GitHub через gh auth login --hostname github.com --web.'
}
$forkHeaders = @{
    Authorization = "Bearer $token"
    Accept = 'application/vnd.github+json'
    'User-Agent' = 'vedra-fork-setup'
}

function Invoke-ForkApi([string]$Method, [string]$Path, [hashtable]$Body, [int[]]$AllowStatus = @()) {
    $options = @{
        Uri = "https://api.github.com/$Path"
        Method = $Method
        Headers = $forkHeaders
        SkipHttpErrorCheck = $true
        TimeoutSec = 20
    }
    if ($null -ne $Body) {
        $options['ContentType'] = 'application/json; charset=utf-8'
        $options['Body'] = $Body | ConvertTo-Json -Compress -Depth 8
    }
    $response = Invoke-WebRequest @options
    $data = if ($response.Content) { $response.Content | ConvertFrom-Json }
    if (($response.StatusCode -lt 200 -or $response.StatusCode -ge 300) -and
        $response.StatusCode -notin $AllowStatus) {
        throw "GitHub: $Method $Path — HTTP $($response.StatusCode). $($data.message)"
    }
    return @{ Status = $response.StatusCode; Data = $data }
}

function Wait-ForkSetup([scriptblock]$Read, [string]$Failure, [int]$Attempts = 24) {
    for ($attempt = 0; $attempt -lt $Attempts; $attempt++) {
        $result = & $Read
        if ($null -ne $result) { return $result }
        if ($attempt -lt $Attempts - 1) { Start-Sleep -Seconds 5 }
    }
    throw $Failure
}

$account = (Invoke-ForkApi GET 'user').Data.login
if (-not $Owner) { $Owner = $account }
if ($Owner -ieq $sourceOwner) {
    throw 'Для форка выберите другой аккаунт или организацию, где вам разрешено создавать репозитории.'
}
$targetRepo = "$Owner/$Name"
$repoPath = "repos/$targetRepo"
$existing = Invoke-ForkApi GET $repoPath -AllowStatus 404
if ($existing.Status -eq 404) {
    Write-Host "Создаю форк $targetRepo…"
    $forkOptions = @{ name = $Name; default_branch_only = $true }
    if ($Owner -ine $account) { $forkOptions['organization'] = $Owner }
    $created = (Invoke-ForkApi POST "repos/$sourceRepo/forks" $forkOptions).Data
    if ($created.full_name -ine $targetRepo) {
        throw "GitHub вернул другой репозиторий: $($created.full_name). Настройка остановлена."
    }
}

$repo = Wait-ForkSetup {
    $result = Invoke-ForkApi GET $repoPath -AllowStatus 404
    if ($result.Status -eq 200 -and $result.Data.default_branch) { $result.Data }
} "GitHub ещё создаёт $targetRepo. Повторите запуск той же команды."
if (-not $repo.fork -or $repo.parent.full_name -ine $sourceRepo -or -not $repo.permissions.admin) {
    throw "Нужны права администратора прямого форка $sourceRepo. Репозиторий $targetRepo не подходит."
}
$mainBranch = $repo.default_branch
$encodedMain = [Uri]::EscapeDataString($mainBranch)
$mainRef = Wait-ForkSetup {
    $result = Invoke-ForkApi GET "$repoPath/git/ref/heads/$encodedMain" -AllowStatus 404,409
    if ($result.Status -eq 200) { $result.Data }
} "В форке пока нет ветки $mainBranch. Повторите запуск той же команды."
$portableFiles = Invoke-ForkApi GET "$repoPath/contents/docs/repository.js?ref=$encodedMain" -AllowStatus 404
if ($portableFiles.Status -eq 404) {
    throw 'Обновите основную ветку форка через Sync fork и запустите скрипт повторно.'
}

$pages = Invoke-ForkApi GET "$repoPath/pages" -AllowStatus 404
if ($pages.Status -eq 200 -and ($pages.Data.source.branch -ne $mainBranch -or
    $pages.Data.source.path -ne '/docs' -or $pages.Data.cname)) {
    throw 'У форка уже есть другая конфигурация Pages. Проверьте Settings → Pages перед продолжением.'
}

$budgetRef = Invoke-ForkApi GET "$repoPath/git/ref/heads/$budgetBranch" -AllowStatus 404
if ($budgetRef.Status -eq 404) {
    $null = Invoke-ForkApi POST "$repoPath/git/refs" @{
        ref = "refs/heads/$budgetBranch"
        sha = $mainRef.object.sha
    }
}
$budgetFile = Invoke-ForkApi GET "$repoPath/contents/budget.json?ref=$budgetBranch" -AllowStatus 404
if ($budgetFile.Status -eq 404) {
    $state = @{ amount = $null; revision = 0; appliedRuns = @(); repository = $targetRepo } |
        ConvertTo-Json -Compress
    $null = Invoke-ForkApi PUT "$repoPath/contents/budget.json" @{
        message = 'Initialize independent widget budget'
        branch = $budgetBranch
        content = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("$state`n"))
    }
} else {
    $state = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($budgetFile.Data.content)) |
        ConvertFrom-Json
    if ($state.repository -ine $targetRepo) {
        throw 'В budget-data уже есть бюджет без метки этого форка. Проверьте копирование веток перед настройкой. Файл сохранён.'
    }
}

Write-Host 'Настраиваю форму модератора и GitHub Pages…'
$actions = (Invoke-ForkApi GET "$repoPath/actions/permissions").Data
if (-not $actions.enabled) {
    $policy = @{ enabled = $true }
    if ($actions.allowed_actions) { $policy['allowed_actions'] = $actions.allowed_actions }
    if ($null -ne $actions.sha_pinning_required) { $policy['sha_pinning_required'] = $actions.sha_pinning_required }
    $null = Invoke-ForkApi PUT "$repoPath/actions/permissions" $policy
}
$workflow = Wait-ForkSetup {
    $result = Invoke-ForkApi GET "$repoPath/actions/workflows/$workflowFile" -AllowStatus 404
    if ($result.Status -eq 200) { $result.Data }
} "GitHub пока не зарегистрировал форму. Проверьте https://github.com/$targetRepo/actions." 12
if ($workflow.state -ne 'active') {
    $null = Invoke-ForkApi PUT "$repoPath/actions/workflows/$workflowFile/enable"
}

if ($pages.Status -eq 404) {
    $pages = Invoke-ForkApi POST "$repoPath/pages" @{
        build_type = 'legacy'
        source = @{ branch = $mainBranch; path = '/docs' }
    }
}
$siteUrl = $pages.Data.html_url
if (-not $siteUrl) { throw "GitHub не вернул адрес. Откройте Settings → Pages в $targetRepo." }
$expectedHost = "$Owner.github.io"
if (([Uri]$siteUrl).Host -ine $expectedHost) {
    throw "Виджет рассчитан на стандартный адрес $expectedHost. GitHub вернул $siteUrl."
}
$moderatorUrl = "https://github.com/$targetRepo/actions/workflows/$workflowFile"
Write-Host "Сайт: $siteUrl"
Write-Host "Форма модератора: $moderatorUrl"
Write-Host 'Жду первую публикацию сайта…'
$null = Wait-ForkSetup {
    try {
        $page = Invoke-WebRequest -Uri $siteUrl -SkipHttpErrorCheck -TimeoutSec 10
        if ($page.StatusCode -eq 200 -and $page.Content -match 'id="amount-art"') { $true }
    } catch {
        Write-Verbose $_.Exception.Message
    }
} "Публикация ещё не подтверждена. Проверьте https://github.com/$targetRepo/settings/pages или повторите ту же команду."
Write-Host 'Виджет доступен. Для первой записи выберите «Установить» в форме модератора.'
