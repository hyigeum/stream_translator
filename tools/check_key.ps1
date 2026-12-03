# check_key.ps1 - API 키와 모델이 "앱과 상관없이" 실제로 동작하는지 확인합니다. (인터넷 필요)
#   check_key.bat 더블클릭  또는  powershell -ExecutionPolicy Bypass -File .\tools\check_key.ps1
# 앱 문제인지, 키/모델 문제인지 나누는 용도예요. 키는 화면에 출력하지 않습니다.

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Ok($msg)   { Write-Host "[OK]   $msg" -ForegroundColor Green }
function Info($msg) { Write-Host "[안내] $msg" -ForegroundColor Cyan }
function Warn($msg) { Write-Host "[주의] $msg" -ForegroundColor Yellow }
function Bad($msg)  { Write-Host "[실패] $msg" -ForegroundColor Red }

$root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $root

$envPath = Join-Path $root 'env.json'
if (-not (Test-Path $envPath)) { Bad 'env.json 이 없어요. setup.bat 을 먼저 실행하세요.'; exit 1 }
try {
    $cfg = [System.IO.File]::ReadAllText($envPath, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF) | ConvertFrom-Json
    $key = [string]$cfg.GEMINI_API_KEY
} catch {
    Bad 'env.json 을 읽지 못했어요. JSON 형식(따옴표, 쉼표)을 확인하세요. setup.bat 을 다시 실행하면 새로 만들어 줘요.'
    exit 1
}
if (($key -eq '') -or ($key -like '*여기에*')) { Bad 'env.json 에 키가 비어 있어요. setup.bat 을 다시 실행하세요.'; exit 1 }
Ok ('키를 읽었어요 (길이 ' + $key.Length + '자, 앞 3글자 ' + $key.Substring(0, 3) + ')')

function Show-Error($e) {
    $code = ''
    try { $code = [int]$e.Exception.Response.StatusCode } catch { }
    $msg = ''
    if ($e.ErrorDetails -and $e.ErrorDetails.Message) { $msg = $e.ErrorDetails.Message } else { $msg = $e.Exception.Message }
    $msg = ($msg -replace '\s+', ' ')
    if ($msg.Length -gt 260) { $msg = $msg.Substring(0, 260) }
    Bad ("HTTP $code - " + $msg)
    if ($msg -like '*ACCESS_TOKEN_TYPE_UNSUPPORTED*') {
        Warn '이 AQ. 키가 이 프로젝트에서 인증되지 않아요. AI Studio 에서 다른 프로젝트로 키를 새로 만들어 보세요.'
    } elseif (($code -eq 400) -or ($code -eq 401) -or ($code -eq 403)) {
        Warn '키가 잘렸거나 틀렸을 수 있어요. AI Studio 에서 키를 다시 복사해 setup.bat 으로 다시 넣어 보세요.'
    } elseif ($code -eq 404) {
        Warn '이 모델은 이 키로 쓸 수 없어요(종료/미지원). 아래에서 OK 가 나온 모델을 lib\core\app_config.dart 맨 위에 두세요.'
    } elseif ($code -eq 429) {
        Warn '이 모델의 무료 사용 한도가 찼어요. 잠시 뒤 다시 하거나 다른 모델을 쓰세요.'
    }
}

$headers = @{ 'x-goog-api-key' = $key }

# ---- 1) 키 자체가 유효한지 (모델 목록 조회)
Write-Host ''
Info '1) 키 확인 - 사용 가능한 모델 목록을 가져옵니다...'
$available = @()
try {
    $r = Invoke-WebRequest -Uri 'https://generativelanguage.googleapis.com/v1beta/models?pageSize=200' -Headers $headers -UseBasicParsing -TimeoutSec 30
    $j = [System.Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()) | ConvertFrom-Json
    $available = @($j.models | ForEach-Object { $_.name -replace '^models/', '' })
    Ok ("키가 유효해요. 모델 " + $available.Count + "개를 볼 수 있어요.")
} catch {
    Show-Error $_
    Bad '키 확인에 실패했어요. 위 안내대로 키를 먼저 해결하세요.'
    exit 1
}

# ---- 2) 앱이 쓰는 모델 후보를 하나씩 시험 번역
Write-Host ''
Info '2) 앱이 쓰는 모델 후보로 짧은 번역을 시험합니다...'
$cfgPath = Join-Path $root 'lib\core\app_config.dart'
$models = @()
if (Test-Path $cfgPath) {
    $src = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8)
    $models = @([regex]::Matches($src, "'(gemini-[A-Za-z0-9.\-]+)'") | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
}
if ($models.Count -eq 0) { $models = @('gemini-3.5-flash-lite') }

$bodyObj = @{ contents = @(@{ role = 'user'; parts = @(@{ text = '"안녕하세요"를 일본어로 번역해 줘. 번역문만 한 줄로.' }) }) }
$bodyBytes = [System.Text.Encoding]::UTF8.GetBytes(($bodyObj | ConvertTo-Json -Depth 8))

$okModels = @()
foreach ($m in $models) {
    $inList = $available -contains $m
    Write-Host ("  - " + $m + $(if ($inList) { '' } else { '  (이 키의 모델 목록에는 없음)' }))
    try {
        $uri = "https://generativelanguage.googleapis.com/v1beta/models/${m}:generateContent"
        $r = Invoke-WebRequest -Uri $uri -Method Post -Headers $headers -ContentType 'application/json; charset=utf-8' -Body $bodyBytes -UseBasicParsing -TimeoutSec 90
        $j = [System.Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()) | ConvertFrom-Json
        $text = ($j.candidates[0].content.parts | ForEach-Object { $_.text }) -join ''
        Ok ("    성공 -> " + $text.Trim())
        $okModels += $m
    } catch {
        Show-Error $_
    }
}

Write-Host ''
if ($okModels.Count -gt 0) {
    Ok ('동작하는 모델: ' + ($okModels -join ', '))
    Info '앱이 이 모델들을 순서대로 쓰므로, 하나만 성공해도 번역은 동작해요.'
} else {
    Bad '시험한 모델이 모두 실패했어요. 위의 안내를 확인하세요. (이 결과를 그대로 알려주시면 원인을 짚어 드릴 수 있어요)'
    exit 1
}
