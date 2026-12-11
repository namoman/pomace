# 운영 절차

> 대상 독자: 실제 단말에서 POMACE를 실행하는 대응 담당자

---

## 1. 사전 준비

### 1.1 요구 사항

| 항목 | 최소 | 권장 |
|---|---|---|
| OS | Windows 10 (1809+) | Windows 10 22H2 / Windows 11 |
| PowerShell | 5.1 (기본 탑재) | 5.1 |
| .NET | 4.7.2+ | 4.8 |
| 권한 | 일반 사용자 (휘발성 일부) | **관리자** |
| 여유 공간 | 수집물 크기의 2.5배 | 3배 |
| 파일 시스템 | NTFS (출력 위치) | NTFS, BitLocker |

> FAT32/exFAT 출력 위치는 **권장하지 않습니다.** 4 GB 단일 파일 제한과 타임스탬프 정밀도 문제가 있습니다.

### 1.2 용량 산정 (실측 기준)

일반적인 Windows 11 단말(`full` 프로파일, 약 3 GB) 기준 주요 소비처:

| 아티팩트 | 크기 | 비고 |
|---|---|---|
| `ntfs.mft` + `ntfs.logfile` (C:, D:) | 약 1.5 GB | 가장 큼 |
| `winevt.logs` | 약 320 MB | 채널 403종 |
| `browser.chromium` | 약 307 MB | 프로필 수에 비례 |
| `registry.*` | 약 307 MB | SOFTWARE 하이브가 큼 |
| `etl` | 약 83 MB | `maxBytes` 256 MB 제한 |
| `antivirus` | 약 53 MB | Defender 추적 로그 |
| `srum` | 약 47 MB | |
| `thumbnail-cache` | 약 46 MB | |
| `amcache` | 약 29 MB | |
| 나머지 | 약 200 MB | |

**총 3 GB 내외.** 브라우저 프로필이 여러 개면 5 GB까지 늘어납니다.

### 1.3 외부 도구 준비 (선택)

```
bin\
├─ hollows_hunter64.exe     https://github.com/hasherezade/hollows_hunter/releases
└─ autorunsc64.exe          https://learn.microsoft.com/sysinternals/downloads/autoruns
```

`bin\` 은 `.gitignore` 대상입니다. 해시를 직접 확인하고 보관하십시오.

```powershell
Get-FileHash .\bin\hollows_hunter64.exe -Algorithm SHA256
```

---

## 2. 표준 실행 절차

### 2.1 준비 확인

```powershell
# 카탈로그 무결성
.\src\pomace.ps1 -Action validate

# 사용 가능한 프로파일
.\src\pomace.ps1 -Action list-profiles

# 관리자 권한 여부
([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
```

### 2.2 1단계 — 라이브 상태 (수 분)

휘발성 데이터는 가장 먼저 확보합니다.

```powershell
.\src\pomace.ps1 -Action collect -Profile volatile -Output E:\ir -ToolsPath .\bin
```

- 예상 소요: 3~10분 (HollowsHunter 포함)
- 산출물: `Volatile\*` 약 50~200 MB
- 실패해도 디스크 수집은 계속 가능

### 2.3 2단계 — 전체 수집

```powershell
.\src\pomace.ps1 -Action collect -Profile full -Output E:\ir -ToolsPath .\bin -UseVss -Compress
```

- 예상 소요: 15~60분 (디스크 속도·프로세스 수에 따라)
- `-UseVss`: 일관된 스냅샷. 실패하면 자동으로 라이브 읽기로 폴백
- `-Compress`: 종료 후 `<세션이름>.zip` + `.sha256` 생성

**세션 폴더는 자동으로 `%COMPUTERNAME%_<YYMMDD>_<HHMMSS>` 로 명명됩니다.**
같은 이름이 이미 있으면 **거부**합니다(증거 덮어쓰기 방지). `-SessionName` 으로 지정 가능.

### 2.4 3단계 — 검증

```powershell
.\src\pomace.ps1 -Action verify -Input .\WORKSTATION01_260101_120000
```

| 종료 코드 | 의미 | 조치 |
|---|---|---|
| `0` | 정상 (불일치 0) | 반출 |
| `1` | 불일치 발견 | `problems` 목록 확인 후 재수집 검토 |
| `2` | 매니페스트 없음 | POMACE 수집물이 아님 (상용 도구 산출물 등) |

### 2.5 4단계 — 요약 및 인수인계

```powershell
.\src\pomace.ps1 -Action inspect -Input .\WORKSTATION01_260101_120000
```

---

## 3. 자주 쓰는 변형

```powershell
# 관리자 권한이 없을 때 (휘발성 일부 + 사용자 데이터만)
.\src\pomace.ps1 -Action collect -Profile full -Exclude NTFS,REGISTRY,WMI,ANTIVIRUS

# 특정 영역만 재수집
.\src\pomace.ps1 -Action collect -Include AUTORUNS,TASKS,PREFETCH -Output E:\ir2

# 대용량 이벤트로그 제외 (대역폭 제한)
.\src\pomace.ps1 -Action collect -Exclude WINEVT,BROWSER,NTFS

# 총 수집량 상한 5 GB
.\src\pomace.ps1 -Action collect -Profile full -MaxTotalBytes 5GB

# MD5로 수집 (기존 파이프라인 호환)
.\src\pomace.ps1 -Action collect -HashAlgorithm MD5

# 암호화 반출 (동봉 7-Zip 사용, 없으면 설치본/PATH)
# 비밀번호는 명령줄에 넣지 않는다 (프로세스 목록·PSReadLine 이력에 남는다)
$env:POMACE_ARCHIVE_PASSWORD = '긴-임시-비밀번호'
.\src\pomace.ps1 -Action collect -Profile full -Encrypt
```

---

## 4. 문제 해결

| 증상 | 원인 | 해결 |
|---|---|---|
| `이 시스템에서 스크립트를 실행할 수 없습니다` | 실행 정책 | `powershell -ExecutionPolicy Bypass -File .\src\pomace.ps1 ...` |
| `artifacts.json not found` | `src\` 와 `src\Pomace\` 분리 배치 | 저장소 구조 그대로 유지 |
| `Session directory already exists` | 같은 초에 재실행 | `-SessionName` 지정 또는 출력 위치 변경 |
| `raw NTFS access requires an elevated context` | 관리자 아님 | 관리자로 재실행. 또는 `-Exclude NTFS` |
| `hollows_hunter64.exe not found` | `bin\` 미배치 | 도구 배치 또는 `-Exclude tool.hollows-hunter` |
| `WMI repository` 수집 실패 | WMI 서비스가 파일을 독점 | `-UseVss` 사용 |
| 수집이 매우 느림 | 브라우저 프로필이 큼 | `-Exclude BROWSER` 또는 `maxBytes` 조정 |
| 메모리 사용량 급증 | 수십만 파일 열거 | 정상 범위(수백 MB). 문제 지속 시 `-Profile triage` |
| `Access is denied` 다수 | 일반 사용자 권한 | 관리자 재실행 |
| 검증에서 `orphans` 다수 | 수집 후 파일 추가/이동 | 아카이브 압축 해제 흔적 여부 확인 |

### 로그 보는 법

```powershell
# 오류만
Get-Content .\WORKSTATION01_260101_120000\logs\collection.log |
    ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object { $_.type -like '*ERROR*' }

# 아티팩트별 소요 시간
Get-Content .\WORKSTATION01_260101_120000\manifest\collection.json -Raw | ConvertFrom-Json |
    Select-Object -ExpandProperty artifacts |
    Sort-Object DurationMs -Descending |
    Select-Object ArtifactId, Status, DurationMs, Collected
```

PowerShell 5.1 에서 `ConvertFrom-Json` 은 대용량 배열에서 느립니다. `collection.json` 이
수 MB를 넘으면 `-Action verify` 의 Summary 만 보는 편이 빠릅니다.

---

## 5. 검증 절차 (수동)

관리자 권한이 필요한 경로(`ntfs.mft`, VSS)는 자동 테스트에서 제외되어 있습니다.
배포 전 **관리자 세션에서** 다음을 수동 확인하십시오.

```powershell
# 1) RAW $MFT 크기 합리성 (볼륨 크기의 0.1~1% 수준)
.\src\pomace.ps1 -Action collect -Profile ntfs -Output .\verify-out
Get-ChildItem .\verify-out\*\NonVolatile\*\NTFS\ | Select-Object Name, Length
#    $MFT 는 0이 아니어야 하고, 활성 볼륨에서 수백 MB~수 GB

# 2) Windows 도구와 크기 교차 확인
fsutil volume allocation "C:" | Select-String 'MFT'
Get-ChildItem .\verify-out\*\NonVolatile\C\NTFS\$MFT | Select-Object Length

# 3) 아티팩트 파서로 열리는지 (도구가 있으면)
MFTECmd.exe -f .\verify-out\*\NonVolatile\C\NTFS\$MFT --csv .\csv
wevtutil qe .\verify-out\*\NonVolatile\C\WINEVT\...\System.evtx /c:1 /f:text
```

`$MFT` 가 0바이트이거나 파서가 거부하면 RAW 파서에 회귀가 발생한 것입니다.
[CORE/Ntfs.ps1](../src/Pomace/Core/Ntfs.ps1) 의 단위 테스트가 통과하는지 먼저 확인하십시오.

---

## 6. 인수인계 체크리스트

수집 담당자가 분석 담당자에게 넘길 때:

- [ ] 세션 폴더 이름, 수집 시작·종료 시각
- [ ] `manifest\collection.json` 의 `summary.artifactsFailed` 값 확인
- [ ] `warnings[]` 검토 — 권한 부족, VSS 실패 등
- [ ] `-Action verify` 결과 (`VERDICT: OK`)
- [ ] 아카이브 `.sha256` 값 (반출 매체와 함께 기록)
- [ ] 수집에 사용한 POMACE 버전 (`tool.version`) 과 `catalogVersion`
- [ ] 외부 도구 버전 (HollowsHunter, autorunsc) — 실행했다면
- [ ] 수집 대상 단말의 시각·표준시간대 (환경 항목에 기록됨)
- [ ] 민감정보 취급 등급 및 보관 기간 합의

---

## 7. 수집 후 정리

수집물은 **반출 매체에만** 남기고 대상 단말에서는 정리합니다.

```powershell
# 대상 단말에서 실행 산출물 제거 (수집물이 로컬에 남은 경우)
Remove-Item -LiteralPath '.\WORKSTATION01_260101_120000' -Recurse -Force
```

주의: POMACE 실행 자체의 흔적(Prefetch, Amcache, PowerShell 이벤트로그)은 **남습니다.**
이것이 문제가 되는 상황(비밀 수집)이라면 별도 절차가 필요하며, 이 도구는 그 용도로 설계되지 않았습니다.
