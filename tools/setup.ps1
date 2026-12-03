# setup.ps1 - stream_translator 설정 도우미 (Windows PowerShell 5.1 이상)
#
# 어느 폴더에서 실행해도 됩니다. (이 파일이 들어 있는 tools 폴더의 "부모 폴더"를 프로젝트로 봅니다)
#   방법 1) 프로젝트 폴더의 setup.bat 을 더블클릭
#   방법 2) powershell -ExecutionPolicy Bypass -File C:\dev\projects\stream_translator\tools\setup.ps1
#
# 하는 일 (모두 되돌릴 수 있고, 여러 번 실행해도 안전합니다):
#   1) 위치/파일/패키지 점검
#   2) 예전 버전 파일·기본 예제 테스트·중첩된 kit 폴더를 "백업 폴더"로 이동 (삭제하지 않음)
#   3) API 키를 물어보고 env.json 만들기
#   4) .gitignore 에 env.json 추가
#   5) AndroidManifest.xml 에 INTERNET·마이크(RECORD_AUDIO) 권한 + TTS 설정 추가 (원본 .bak 백업)
#   6) flutter pub get
#   7) flutter analyze 로 코드 오류가 없는지 확인 (9차)
#
# [9차 수정] setup 을 돌리면 코드 오류가 나던 문제
#   원인) 8차에서 새로 넣은 lib\core\lang_detect.dart · test\lang_detect_test.dart 가 아래 "키트 파일 목록"에 빠져 있어서
#         setup 이 그 파일들을 "예전 버전 파일"로 보고 백업 폴더로 옮겨 버렸어요.
#         → 그 파일을 쓰는 4개 파일(ai_agent·실시간·유튜브·사진 탭)에서 "파일을 찾을 수 없음" 오류가 줄줄이 났어요.
#   해결) - 목록을 바로잡고, 목록에 없더라도 "키트의 다른 파일이 import 하는 파일"은 절대 옮기지 않음
#         - 경로 계산을 Resolve-Path 로 바꿔 폴더 이름 대소문자·바로가기 경로 차이로 엉뚱한 파일을 옮기지 않음
#         - 예전 setup 이 잘못 옮긴 파일이 백업 폴더에 있고 프로젝트에 없으면 되돌려 놓음
#         - 마지막에 flutter analyze 를 돌려 오류가 있으면 어느 파일인지 바로 보여 줌

param([string]$ProjectDir = '')

$ErrorActionPreference = 'Stop'

function Ok($msg)   { Write-Host "[OK]   $msg" -ForegroundColor Green }
function Info($msg) { Write-Host "[안내] $msg" -ForegroundColor Cyan }
function Warn($msg) { Write-Host "[주의] $msg" -ForegroundColor Yellow }
function Stop-Setup($msg) { Write-Host "[중단] $msg" -ForegroundColor Red; exit 1 }

Write-Host ''
Write-Host '=== stream_translator 설정을 시작합니다 ===' -ForegroundColor White

# ---------------------------------------------------------------- 0) 작업 폴더 정하기
if ($ProjectDir -eq '') {
    $root = Split-Path -Parent $PSScriptRoot
} else {
    $root = (Resolve-Path $ProjectDir).Path
}
Set-Location -LiteralPath $root
Info "작업 폴더: $root"

# ---------------------------------------------------------------- 1) 상태 점검
if (-not (Test-Path 'pubspec.yaml')) {
    Stop-Setup "이 폴더에는 pubspec.yaml 이 없어요 (${root}). 이 키트는 flutter create 로 만든 프로젝트 폴더 안에 풀어야 해요."
}
$pub = Get-Content 'pubspec.yaml' -Raw -Encoding UTF8
if ($pub -notmatch '(?m)^name:\s*stream_translator\s*$') {
    Stop-Setup 'pubspec.yaml 의 name 이 stream_translator 가 아니에요. 프로젝트 이름을 stream_translator 로 다시 만들어 주세요.'
}
Ok '프로젝트 폴더 위치가 맞아요'

$required = @(
    'lib\main.dart', 'lib\app.dart', 'lib\core\app_config.dart',
    'lib\core\app_exception.dart', 'lib\core\youtube_url.dart', 'lib\core\time_code.dart',
    'lib\core\hls.dart', 'lib\core\ts_audio.dart', 'lib\core\clip_range.dart',
    'lib\models\direction.dart', 'lib\models\translation_result.dart', 'lib\models\caption_line.dart',
    'lib\models\sub_line.dart', 'lib\models\live_models.dart', 'lib\services\ai_agent.dart',
    'lib\services\youtube_service.dart', 'lib\services\tts_service.dart', 'lib\services\live_audio_source.dart',
    'lib\services\live_session.dart', 'lib\ui\home_page.dart', 'lib\ui\busy_mixin.dart',
    'lib\ui\tabs\text_tab.dart', 'lib\ui\tabs\media_tab.dart', 'lib\ui\tabs\youtube_tab.dart',
    'lib\ui\tabs\live_tab.dart', 'lib\ui\widgets\result_card.dart', 'lib\ui\widgets\caption_tile.dart',
    'lib\ui\widgets\typewriter_text.dart', 'lib\ui\widgets\pinned_header.dart', 'test\ai_agent_test.dart',
    'test\youtube_url_test.dart', 'test\time_code_test.dart', 'test\hls_test.dart',
    'test\ts_audio_test.dart', 'test\live_test.dart', 'test\clip_range_test.dart',
    'lib\core\wav.dart', 'lib\services\live_sound_source.dart', 'lib\services\pcm_mic.dart',
    'lib\services\mic_audio_source.dart', 'test\wav_test.dart', 'test\mic_audio_source_test.dart',
    'lib\core\lang_detect.dart', 'test\lang_detect_test.dart',
    'lib\core\speech_cut.dart', 'lib\core\caption_merge.dart', 'lib\ui\widgets\script_panel.dart',
    'test\speech_cut_test.dart', 'test\caption_merge_test.dart'
)
# [9차] 예전 setup(8차)이 잘못 옮긴 파일(lang_detect)이 백업 폴더에 남아 있고 지금 프로젝트에 없으면 되돌려 놓습니다.
$parentDir = Split-Path -Parent $root
foreach ($f in @('lib\core\lang_detect.dart', 'test\lang_detect_test.dart')) {
    if (Test-Path -LiteralPath $f) { continue }
    $old = Get-ChildItem -Path $parentDir -Directory -Filter 'stream_translator_backup_*' -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending |
        ForEach-Object { Join-Path $_.FullName $f } |
        Where-Object { Test-Path -LiteralPath $_ } |
        Select-Object -First 1
    if ($old) {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent (Join-Path $root $f)) | Out-Null
        Copy-Item -LiteralPath $old -Destination (Join-Path $root $f)
        Warn "예전 setup 이 잘못 옮겼던 파일을 되돌렸어요: ${f}"
    }
}

foreach ($f in $required) {
    if (-not (Test-Path $f)) {
        Stop-Setup "${f} 파일이 없어요. 압축 파일을 이 프로젝트 폴더에 풀었는지 확인하세요. (폴더가 한 겹 더 생겨 ...\stream_translator_kit_v6\lib 처럼 풀리면 안 돼요)"
    }
}
$mainText = Get-Content 'lib\main.dart' -Raw -Encoding UTF8
if ($mainText -notmatch 'TranslatorApp') {
    Stop-Setup 'lib\main.dart 가 아직 기본 예제 코드예요. 압축을 풀 때 "덮어쓰기"를 선택했는지 확인하세요.'
}
Ok ('소스 파일 ' + $required.Count + '개가 모두 제자리에 있어요')

$packages = @('http', 'image_picker', 'flutter_tts', 'youtube_explode_dart', 'youtube_player_iframe', 'record')
$missing = @()
foreach ($p in $packages) {
    if ($pub -notmatch "(?m)^\s+${p}:") { $missing += $p }
}
if ($missing.Count -gt 0) {
    Warn ('pubspec.yaml 에 없는 패키지: ' + ($missing -join ', '))
    $addCmd = 'flutter pub add ' + ($missing -join ' ')
    if (Get-Command flutter -ErrorAction SilentlyContinue) {
        Info "패키지를 추가합니다 (인터넷 필요, 잠시 걸려요): $addCmd"
        $ErrorActionPreference = 'Continue'
        & flutter pub add $missing
        $addExit = $LASTEXITCODE
        $ErrorActionPreference = 'Stop'
        if ($addExit -eq 0) {
            Ok ('패키지를 추가했어요: ' + ($missing -join ', '))
        } else {
            Warn "패키지 추가에 실패했어요 (코드 ${addExit}). 인터넷을 확인하고 프로젝트 폴더에서 직접 실행하세요:  $addCmd"
        }
    } else {
        Info "flutter 명령을 찾지 못했어요. 새 터미널에서 직접 실행하세요:  $addCmd"
    }
} else {
    Ok ('필요한 패키지 ' + $packages.Count + '개가 pubspec.yaml 에 들어 있어요')
}

# 7차: 마이크가 유튜브 소리 때문에 멈추지 않게 하는 설정(audioInterruption)은 record 7 이상에 있어요.
$pub = Get-Content 'pubspec.yaml' -Raw -Encoding UTF8
$recMatch = [regex]::Match($pub, '(?m)^\s+record:\s*["'']?\^?(\d+)\.')
if ($recMatch.Success -and [int]$recMatch.Groups[1].Value -lt 7) {
    Warn ('record 패키지가 예전 버전(' + $recMatch.Groups[1].Value + '.x)이에요. 7 이상으로 올립니다.')
    if (Get-Command flutter -ErrorAction SilentlyContinue) {
        $ErrorActionPreference = 'Continue'
        & flutter pub add 'record:^7.0.0'
        $recExit = $LASTEXITCODE
        $ErrorActionPreference = 'Stop'
        if ($recExit -eq 0) { Ok 'record 패키지를 7 이상으로 올렸어요' }
        else { Warn "record 올리기에 실패했어요 (코드 ${recExit}). 프로젝트 폴더에서 직접 실행하세요:  flutter pub add record:^7.0.0" }
    } else {
        Info 'flutter 명령을 찾지 못했어요. 새 터미널에서 직접 실행하세요:  flutter pub add record:^7.0.0'
    }
} elseif ($recMatch.Success) {
    Ok ('record 패키지 버전이 충분해요 (' + $recMatch.Groups[1].Value + '.x)')
}

# ---------------------------------------------------------------- 2) 예전 파일 정리 (삭제 X, 백업 폴더로 이동)
# 이유: lib\ 와 test\ 안에 우리 코드가 아닌 .dart 파일(예전 버전, 기본 예제 테스트 등)이 남아 있으면
#       flutter analyze 가 그 파일들 때문에 오류를 수십~수백 개 내요.
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupRoot = Join-Path (Split-Path -Parent $root) ('stream_translator_backup_' + $stamp)
$script:moved = 0

function Move-ToBackup([string]$rel) {
    $src = Join-Path $root $rel
    $dst = Join-Path $backupRoot $rel
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dst) | Out-Null
    Move-Item -LiteralPath $src -Destination $dst -Force
    $script:moved++
    Warn "필요 없는 파일을 백업 폴더로 옮겼어요: ${rel}"
}

# [9차] 프로젝트 폴더 기준 상대 경로 ("lib\core\x.dart"). 문자열 길이로 자르지 않고 Resolve-Path 로 구합니다.
function Get-Rel([string]$full) {
    $r = Resolve-Path -LiteralPath $full -Relative
    if ($r.StartsWith('.\')) { $r = $r.Substring(2) }
    return $r
}

# [9차] 키트 파일이 import 하는 lib 파일은 목록에 없어도 "쓰이는 파일"이라 옮기지 않습니다. (8차의 lang_detect 사고 방지)
$usedLib = @{}
foreach ($f in $required) {
    if (-not (Test-Path -LiteralPath $f)) { continue }
    $dir = Split-Path -Parent (Join-Path $root $f)
    $text = [System.IO.File]::ReadAllText((Join-Path $root $f), [System.Text.Encoding]::UTF8)
    foreach ($m in [regex]::Matches($text, "import\s+'([^':]+\.dart)'")) {
        $target = Join-Path $dir ($m.Groups[1].Value -replace '/', '\')
        if (Test-Path -LiteralPath $target) { $usedLib[(Get-Rel $target).ToLowerInvariant()] = $true }
    }
    foreach ($m in [regex]::Matches($text, "import\s+'package:stream_translator/([^']+\.dart)'")) {
        $target = Join-Path $root ('lib\' + ($m.Groups[1].Value -replace '/', '\'))
        if (Test-Path -LiteralPath $target) { $usedLib[(Get-Rel $target).ToLowerInvariant()] = $true }
    }
}
$allowedLower = @($required | ForEach-Object { $_.ToLowerInvariant() })

foreach ($file in @(Get-ChildItem -Path 'lib' -Recurse -File -Filter '*.dart')) {
    $rel = Get-Rel $file.FullName
    $relKey = $rel.ToLowerInvariant()
    if (($allowedLower -notcontains $relKey) -and (-not $usedLib.ContainsKey($relKey))) { Move-ToBackup $rel }
}
if (Test-Path 'test') {
    foreach ($file in @(Get-ChildItem -Path 'test' -Recurse -File -Filter '*.dart')) {
        $rel = Get-Rel $file.FullName
        if ($allowedLower -notcontains $rel.ToLowerInvariant()) { Move-ToBackup $rel }
    }
}
# 압축을 잘못 풀어 생긴 "프로젝트 안의 kit 폴더" (여기 있는 .dart 파일들도 오류로 잡혀요)
foreach ($dirItem in @(Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue | Where-Object { ($_.Name -like 'stream_translator_kit*') -or ($_.Name -eq 'kit') })) {
    Move-ToBackup $dirItem.Name
}
if ($script:moved -gt 0) {
    Info "옮긴 파일은 여기에 있어요(필요 없으면 폴더째 지워도 돼요): $backupRoot"
} else {
    Ok '정리할 예전 파일이 없어요'
}

# ---------------------------------------------------------------- 3) API 키 → env.json
$envPath = Join-Path $root 'env.json'
$hasKey = $false
if (Test-Path $envPath) {
    $envText = [System.IO.File]::ReadAllText($envPath, [System.Text.Encoding]::UTF8)
    if (($envText -match '"GEMINI_API_KEY"\s*:\s*"[^"\s]{10,}"') -and ($envText -notlike '*여기에*')) { $hasKey = $true }
}
if ($hasKey) {
    Ok 'env.json 에 API 키가 이미 들어 있어요 (그대로 둡니다)'
} else {
    Info 'AI Studio(https://aistudio.google.com/apikey)에서 복사한 키를 붙여 넣으세요. (AQ. 로 시작하는 새 형식도 정상이에요)'
    Info '붙여넣기: 터미널 창에서 마우스 오른쪽 클릭 또는 Ctrl+V'
    $key = Read-Host 'Gemini API 키 입력 후 Enter (나중에 하려면 그냥 Enter)'
    if ($null -eq $key) { $key = '' }
    $key = $key.Trim().Trim('"').Trim("'")
    if ($key -eq '') {
        Warn '키를 입력하지 않았어요. 나중에 setup.bat 을 다시 실행하면 다시 물어봐요.'
    } elseif ($key -notmatch '^[A-Za-z0-9._\-]{10,}$') {
        Warn '키에 이상한 글자(공백, 한글, 따옴표 등)가 들어 있거나 너무 짧아요. 키만 정확히 복사해서 setup.bat 을 다시 실행하세요.'
    } else {
        $nl = "`r`n"
        $json = '{' + $nl + '  "GEMINI_API_KEY": "' + $key + '"' + $nl + '}' + $nl
        [System.IO.File]::WriteAllText($envPath, $json, (New-Object System.Text.UTF8Encoding($false)))
        Ok 'env.json 을 만들고 API 키를 저장했어요'
    }
}

# ---------------------------------------------------------------- 4) .gitignore
$gi = '.gitignore'
$giLines = "`r`n# API key file - do not commit`r`nenv.json`r`n"
if (Test-Path $gi) {
    $giText = Get-Content $gi -Raw -Encoding UTF8
    if ($giText -notmatch '(?m)^env\.json\s*$') {
        Add-Content -Path $gi -Value $giLines -Encoding ASCII
        Ok '.gitignore 에 env.json 을 추가했어요'
    } else {
        Ok '.gitignore 에 env.json 이 이미 들어 있어요'
    }
} else {
    Set-Content -Path $gi -Value $giLines -Encoding ASCII
    Ok '.gitignore 를 새로 만들고 env.json 을 넣었어요'
}

# ---------------------------------------------------------------- 5) AndroidManifest.xml
$mf = 'android\app\src\main\AndroidManifest.xml'
if (-not (Test-Path $mf)) {
    Stop-Setup "${mf} 를 찾지 못했어요. 프로젝트를 flutter create --platforms android 로 만들었는지 확인하세요."
}
$mfPath = (Resolve-Path $mf).Path
$xml = [System.IO.File]::ReadAllText($mfPath, [System.Text.Encoding]::UTF8)
$orig = $xml
$nl = "`r`n"
$ord = [System.StringComparison]::Ordinal

if ($xml -notmatch 'android\.permission\.INTERNET') {
    $start = $xml.IndexOf('<manifest', $ord)
    if ($start -lt 0) { Stop-Setup 'AndroidManifest.xml 에서 <manifest> 태그를 찾지 못했어요. manual\AndroidManifest_edit.xml 을 보고 수동으로 설정해 주세요.' }
    $end = $xml.IndexOf('>', $start, $ord)
    $perm = $nl + '    <uses-permission android:name="android.permission.INTERNET"/>'
    $xml = $xml.Insert($end + 1, $perm)
    Ok 'INTERNET 권한을 추가했어요'
} else {
    Ok 'INTERNET 권한이 이미 있어요'
}

# 마이크 권한: 유튜브 방송을 "폰 마이크로 듣고" 번역하는 실시간 탭에 필요해요.
if ($xml -notmatch 'android\.permission\.RECORD_AUDIO') {
    $start = $xml.IndexOf('<manifest', $ord)
    if ($start -lt 0) { Stop-Setup 'AndroidManifest.xml 에서 <manifest> 태그를 찾지 못했어요. manual\AndroidManifest_edit.xml 을 보고 수동으로 설정해 주세요.' }
    $end = $xml.IndexOf('>', $start, $ord)
    $micPerm = $nl + '    <uses-permission android:name="android.permission.RECORD_AUDIO"/>'
    $xml = $xml.Insert($end + 1, $micPerm)
    Ok '마이크(RECORD_AUDIO) 권한을 추가했어요'
} else {
    Ok '마이크(RECORD_AUDIO) 권한이 이미 있어요'
}

if ($xml -notmatch 'android\.intent\.action\.TTS_SERVICE') {
    $intent = '    <intent>' + $nl +
              '            <action android:name="android.intent.action.TTS_SERVICE"/>' + $nl +
              '        </intent>' + $nl
    if ($xml.IndexOf('</queries>', $ord) -ge 0) {
        $xml = $xml.Replace('</queries>', $intent + '    </queries>')
    } else {
        $block = '    <queries>' + $nl + '    ' + $intent + '    </queries>' + $nl
        $xml = $xml.Replace('</manifest>', $block + '</manifest>')
    }
    Ok 'TTS 설정(<queries>)을 추가했어요'
} else {
    Ok 'TTS 설정이 이미 있어요'
}

if ($xml -ne $orig) {
    try {
        $doc = New-Object System.Xml.XmlDocument
        $doc.LoadXml($xml)
    } catch {
        Stop-Setup 'AndroidManifest.xml 자동 수정 결과가 올바른 XML 이 아니에요. 파일은 그대로 두었습니다. manual\AndroidManifest_edit.xml 을 보고 직접 수정해 주세요.'
    }
    if (-not (Test-Path "${mfPath}.bak")) { Copy-Item $mfPath "${mfPath}.bak" }
    [System.IO.File]::WriteAllText($mfPath, $xml, (New-Object System.Text.UTF8Encoding($false)))
    Ok 'AndroidManifest.xml 을 저장했어요 (원본 백업: AndroidManifest.xml.bak)'
}

# ---------------------------------------------------------------- 6) flutter pub get
$pubExit = -1
$flutterCmd = Get-Command flutter -ErrorAction SilentlyContinue
if ($flutterCmd) {
    Info 'flutter pub get 을 실행합니다 (잠시 걸려요)...'
    $ErrorActionPreference = 'Continue'
    & flutter pub get
    $pubExit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($pubExit -eq 0) {
        Ok 'flutter pub get 완료'
    } else {
        Warn "flutter pub get 이 실패했어요 (코드 ${pubExit}). 인터넷 연결을 확인하고 직접 실행해 보세요."
    }
} else {
    Warn 'flutter 명령을 찾지 못했어요. 터미널을 닫았다가 새로 열어 보세요 (PATH 등록 직후라면 새 터미널이 필요해요).'
}

# ---------------------------------------------------------------- 7) flutter analyze (9차)
# setup 이 끝난 뒤 "코드 오류"가 남아 있는지 바로 확인합니다. 오류가 있으면 어느 파일 몇 번째 줄인지 보여 줘요.
$analyzeOk = $null
if ($flutterCmd -and ($pubExit -eq 0)) {
    Info 'flutter analyze 로 코드 오류를 확인합니다 (30초~1분)...'
    $ErrorActionPreference = 'Continue'
    $analyzeOut = @(& flutter analyze --no-pub 2>&1 | ForEach-Object { "$_" })
    $ErrorActionPreference = 'Stop'
    $errLines = @($analyzeOut | Where-Object { $_ -match '^\s*error\b' })
    $warnLines = @($analyzeOut | Where-Object { $_ -match '^\s*warning\b' })
    if ($errLines.Count -eq 0) {
        $analyzeOk = $true
        if ($warnLines.Count -eq 0) { Ok '코드 오류 0개 (flutter analyze 통과)' }
        else { Ok ('코드 오류 0개 — 경고 ' + $warnLines.Count + '개는 실행에 지장 없어요') }
    } else {
        $analyzeOk = $false
        Warn ('코드 오류가 ' + $errLines.Count + '개 있어요. 처음 몇 개:')
        $errLines | Select-Object -First 12 | ForEach-Object { Write-Host "       $_" -ForegroundColor Yellow }
        if (@($errLines | Where-Object { $_ -match 'uri_does_not_exist|Target of URI' }).Count -gt 0) {
            Warn '"파일을 찾을 수 없음" 오류예요. 압축을 프로젝트 폴더에 "덮어쓰기"로 다시 푼 뒤 setup.bat 을 한 번 더 실행해 주세요.'
        }
        if (@($errLines | Where-Object { $_ -match 'withValues|undefined_method' }).Count -gt 0) {
            Warn 'Flutter 가 오래된 버전일 수 있어요. flutter upgrade 후 다시 실행해 주세요. (3.38 이상 필요)'
        }
    }
}

# ---------------------------------------------------------------- 끝
Write-Host ''
Write-Host '=== 설정 완료! 이제 아래 순서로 진행하세요 ===' -ForegroundColor White
Write-Host '  1) VS Code 로 이 폴더를 여세요:  파일 > 폴더 열기 > ' -NoNewline; Write-Host $root
if ($analyzeOk -eq $true) {
    Write-Host '  2) flutter analyze        (방금 확인함: 오류 0개)'
} else {
    Write-Host '  2) flutter analyze        (오류 0개 확인)'
}
Write-Host '  3) flutter test           (테스트 77개 통과 확인)'
Write-Host '  4) check_key.bat 더블클릭 (내 키/모델이 실제로 동작하는지 확인)'
Write-Host '  5) 폰 연결 후 run.bat 더블클릭  또는  flutter run --dart-define-from-file=env.json'
Write-Host ''
