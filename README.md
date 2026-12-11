[![ci](https://github.com/namoman/pomace/actions/workflows/ci.yml/badge.svg)](https://github.com/namoman/pomace/actions/workflows/ci.yml)
[![license](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE.svg)](https://learn.microsoft.com/powershell/)
[![platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-0078D6.svg)](#요구-사항)
[![version](https://img.shields.io/badge/version-0.1.0-informational.svg)](CHANGELOG.md)

# POMACE

**PowerShell Open Multi-artifact Acquisition & Collection Engine**

> 사과를 짜고 나면 남는 부산물을 *포메이스(pomace)* 라고 부릅니다.
> 불필요한 의존성을 덜어내고, 증거로서 가치 있는 아티팩트만 깔끔하게 모으는 도구입니다.

Windows 단말에서 휘발성·비휘발성 포렌식 아티팩트를 일관된 폴더 구조(`WORKSTATION01_260101_120000`)로 수집하는
**오픈소스 PowerShell 수집기**입니다.
Windows에 기본 탑재된 PowerShell 5.1만 사용하므로 대상 단말에 별도 프로그램을 설치할 필요가 없습니다.

```text
Volatile\      실행 시점의 휘발성 데이터 ─ 명령 출력 · 프로세스 · WMI · 예약작업 · 메모리 스캔
NonVolatile\   디스크에 남은 흔적 ─────── RAW NTFS · 레지스트리 · 이벤트로그 · 브라우저 · 프리패치
manifest\      파일별 SHA-256 · 아티팩트별 결과 · 호스트 정보
```

[English](README.en.md) · [아키텍처](manual/ARCHITECTURE.md) · [출력 형식](manual/OUTPUT-FORMAT.md) · [수집 항목 대응표](manual/CIDER-COMPAT.md) · [운영 절차](manual/OPERATIONS.md) · [위협 모델](manual/THREAT-MODEL.md)

<details>
<summary><b>목차</b></summary>

1. [빠른 시작](#1-빠른-시작)
2. [수집 결과 구조](#2-수집-결과-구조)
3. [프로파일과 아티팩트](#3-프로파일과-아티팩트)
4. [설계 원칙](#4-설계-원칙)
5. [수집 지원 범위](#5-수집-지원-범위)
6. [현재 상태](#6-현재-상태)
7. [개발](#7-개발)
8. [라이선스와 법적 주의](#8-라이선스와-법적-주의)
9. [이름에 대해](#9-이름에-대해)

</details>

---

## 1. 빠른 시작

### 요구 사항

- Windows 10 (1809+) 이상
- Windows PowerShell 5.1 (기본 탑재)
- 관리자 권한 권장 (RAW NTFS·VSS·일부 레지스트리 수집 시 필요)

별도 설치 과정은 없습니다. 저장소를 클론하거나 릴리스 ZIP을 압축 해제한 뒤 바로 실행하면 됩니다.

```powershell
git clone https://github.com/namoman/pomace.git
cd pomace
```

### 실행

```powershell
# 1) 카탈로그 자체 점검 (최초 1회)
.\src\pomace.ps1 -Action validate

# 2) 프로파일 및 수집 항목 확인
.\src\pomace.ps1 -Action list-profiles
.\src\pomace.ps1 -Action list-artifacts

# 3) 시뮬레이션 (실제 파일을 쓰지 않고 수집 계획만 확인)
.\src\pomace.ps1 -Action collect -Profile full -DryRun

# 4) 수집 실행 (관리자 권한 권장)
.\src\pomace.ps1 -Action collect -Profile full -Output D:\ir -Compress

# 5) 무결성 검증
.\src\pomace.ps1 -Action verify -Input D:\ir\WORKSTATION01_260101_120000

# 6) 카테고리별 요약 보기
.\src\pomace.ps1 -Action inspect -Input D:\ir\WORKSTATION01_260101_120000
```

출력 예시 (실제 값은 환경에 따라 달라집니다):

```text
  POMACE 0.1.0 - open forensic collection
  Apache-2.0

[1/29] prefetch
       ok  collected=812 skipped=0 failed=0 bytes=23.4 MB
[2/29] winevt.logs
       ok  collected=407 skipped=0 failed=0 bytes=311.8 MB
[3/29] registry.system-hives
       partial  collected=21 skipped=0 failed=2 bytes=284.1 MB

  Collected : 1687 file(s), 1.24 GB
  Skipped   : 0    Failed: 2
  Artifacts : 29 run, 0 failed
  Duration  : 412.7s
  Output    : D:\ir\WORKSTATION01_260101_120000
  Warnings  : 1 (see manifest/collection.json)
```

> **실행 정책 때문에 막힐 때**
> `powershell -ExecutionPolicy Bypass -File .\src\pomace.ps1 -Action collect -Profile full`

> **한글이 깨져 보일 때** (한국어 Windows의 `Get-Content` 기본 인코딩 차이)
> `Get-Content .\README.md -Encoding UTF8`

---

## 2. 수집 결과 구조

```text
D:\ir\
└─ WORKSTATION01_260101_120000\              ← <호스트명>_<YYMMDD>_<HHMMSS>
   ├─ NonVolatile\
   │  ├─ C\
   │  │  ├─ NTFS\$MFT, $LogFile
   │  │  ├─ REGISTRY\Windows\System32\config\SYSTEM
   │  │  ├─ WINEVT\Windows\System32\winevt\Logs\Security.evtx
   │  │  └─ ...
   │  └─ D\
   │     └─ RECYCLEBIN\$RECYCLE.BIN\...
   ├─ Volatile\
   │  ├─ COMMAND\WindowsSystemInfo.command        ← 명령 출력 (JSON 봉투)
   │  ├─ PROCESS\WindowsProcessList.command
   │  ├─ TASKS\task_Microsoft_Windows_Defrag_ScheduledDefrag.command
   │  ├─ AUTORUNS\Windows Registry Runkeys-registry.json
   │  ├─ WMI\WMIComputerSystem-WMI.json
   │  └─ HollowsHunter\summary.json
   ├─ manifest\
   │  ├─ collection.json      호스트 정보 · 아티팩트별 결과 · 경고
   │  ├─ files.csv            파일별 경로 · 크기 · 해시 · 타임스탬프
   │  └─ README.txt           수집물 인수자용 안내
   └─ logs\collection.log     JSONL 실행 로그
```

`NonVolatile` 아래에는 원본 경로 구조가 그대로 유지되므로, 기존에 쓰던 분석 파서나 절차서, 교육 자료를 수정 없이 활용할 수 있습니다.
자세한 출력 규칙은 [manual/OUTPUT-FORMAT.md](manual/OUTPUT-FORMAT.md)에서 확인할 수 있습니다.

---

## 3. 프로파일과 아티팩트

### 프로파일

| 프로파일 | 아티팩트 | 용도 |
|---:|---:|---|
| `full` | 55 | 전체 아티팩트 수집 |
| `triage` | 29 | 실행 흔적·지속성·네트워크·사용자 행위 중심의 1차 트리아지 |
| `volatile` | 26 | 라이브 대응 전용 (대용량 복사 없이 수 분 내 완료) |
| `minimal` | 11 | 스모크 테스트 및 저대역 환경 수집 |
| `ntfs` | 2 | RAW `$MFT` / `$LogFile`만 추출 |

```powershell
# 지속성 관련 항목만 선택 수집
.\src\pomace.ps1 -Action collect -Include AUTORUNS,TASKS,PREFETCH

# 대용량 영역 제외
.\src\pomace.ps1 -Action collect -Exclude NTFS,WINEVT,BROWSER

# 전체 수집량 상한을 5 GB로 제한
.\src\pomace.ps1 -Action collect -Profile full -MaxTotalBytes 5GB
```

### 아티팩트 카탈로그

`src/catalog/artifacts.json`에 **57개 아티팩트와 8가지 수집 방식**이 정의되어 있습니다.
수집 대상은 코드가 아니라 JSON 데이터로 관리합니다.

| 수집 방식 | 개수 | 설명 |
|---|---:|---|
| `file` | 29 | 볼륨 상대 경로 템플릿(`Users\*\AppData\...`)을 확장해 그대로 미러링 |
| `command` | 19 | 명령을 실행하고 stdout을 `.command` JSON으로 저장 |
| `registry` | 2 | 라이브 레지스트리 직접 조회 (자동시작 · 설치 프로그램) |
| `ntfs` | 2 | RAW 볼륨에서 `$MFT`, `$LogFile` 직접 추출 |
| `tool` | 2 | 외부 도구 실행 (HollowsHunter, autorunsc) |
| `tasks` | 1 | `schtasks` 출력을 작업별 파일로 분할 저장 |
| `wmi` | 1 | WQL 14종 시스템 인벤토리 수집 |
| `process` | 1 | 프로세스별 로드된 모듈 목록 수집 |

새 아티팩트를 추가할 때는 `artifacts.json`에 항목 하나를 넣고 `-Action validate`로 검증하기만 하면 됩니다.
스키마 정의는 [manual/ARCHITECTURE.md](manual/ARCHITECTURE.md#3-아티팩트-스키마)를 참고하세요.

---

## 4. 설계 원칙

| 원칙 | 구현 방식 |
|---|---|
| **설치 불필요** | PowerShell 5.1과 .NET Framework만 사용합니다. Pester·Python·별도 에이전트가 필요 없습니다. |
| **잠긴 파일 수집** | `FILE_SHARE_READ\|WRITE\|DELETE` 공유 모드로 열어 사용 중인 하이브·EVTX·ESE DB를 VSS 없이도 복사합니다. |
| **긴 경로 지원** | `\\?\` 확장 경로를 직접 처리해 260자가 넘는 경로에서도 실패하지 않습니다. |
| **인코딩 자동 판별** | 콘솔 출력을 바이트로 받아 BOM → OEM 코드페이지 → UTF-8 순으로 디코딩하므로, `euc_kr` 오류로 명령 결과가 통째로 누락되지 않습니다. |
| **RAW NTFS 추출** | 부트섹터와 `$MFT` 런리스트를 직접 파싱해 `$MFT`·`$LogFile`을 읽어옵니다 (관리자 권한 필요). |
| **부분 실패 격리** | 일부 아티팩트 수집이 실패해도 전체 작업은 중단되지 않으며, 실패 원인이 매니페스트에 기록됩니다. |
| **중단 복원력** | 파일 매니페스트를 건별로 즉시 flush하므로 수집 도중 중단되어도 확보된 목록이 남습니다. |
| **무결성 기본 보장** | 파일을 복사하면서 SHA-256 해시를 동시에 계산하고, `-Action verify`로 사후 검증합니다. |
| **경로 탈출 차단** | 카탈로그의 모든 경로 필드를 검증해 `..`이나 드라이브 문자를 차단합니다. |
| **비밀값 보호** | 아카이브 암호는 `POMACE_ARCHIVE_PASSWORD` 환경변수나 대화형 입력으로 받아 명령줄에 노출되지 않습니다. |

---

## 5. 수집 지원 범위

| 영역 | 지원 내용 | 수준 |
|---|---|---|
| RAW NTFS `$MFT` / `$LogFile` | 자체 NTFS 파서로 직접 추출 | ● |
| 레지스트리 하이브 + LOG | 파일 복사 및 라이브 값 파싱 | ● |
| 이벤트로그 전체 채널 | 전체 `.evtx` 수집 | ● |
| 프리패치 / SRUM / Amcache | 실행·사용 흔적 수집 | ● |
| 브라우저 / 점프리스트 / LNK / MRU | 사용자 행위 흔적 수집 | ● |
| 명령 출력 | 시스템·네트워크 상태 수집 (인코딩 유실 개선) | ● |
| 예약작업 | 작업별 분할 저장 및 원본 raw 보존 | ● |
| WMI 인벤토리 | 14종 수집 (`Win32_Product` 제외) | ● |
| 프로세스 모듈 | 프로세스별 로드된 DLL 수집 | ◐ |
| 프로세스 핸들 | **미구현** | ○ |
| HollowsHunter | 외부 도구 연동 실행 (바이너리 미동봉) | ● |
| 백신 로그 DB (V3 등) | 원본 파일 수집 (전용 포맷 파싱 제외) | ◐ |

● 완전 지원 · ◐ 부분 지원 · ○ 미지원 — 상용 수집기와의 세부 항목 비교는 [manual/CIDER-COMPAT.md](manual/CIDER-COMPAT.md)에서 확인할 수 있습니다.

---

## 6. 현재 상태

**v0.1.0 — 동작하는 초기 버전입니다.** 카탈로그, 수집 엔진, 매니페스트, 검증 도구가 유기적으로 동작하며,
권한이 필요 없는 영역은 자동 테스트로 검증하고 있습니다.

| 구분 | 상태 |
|---|---|
| 카탈로그 · 프로파일 · 검증 CLI | ✅ 구현 · 테스트됨 |
| 파일 · 명령 · 작업 · 레지스트리 · WMI 수집기 | ✅ 구현 · 테스트됨 |
| 매니페스트 · 해시 · ZIP 패키징 | ✅ 구현 · 테스트됨 |
| RAW NTFS 파서 | ✅ 파서 단위 테스트 · ⚠️ 실 볼륨 E2E 수동 검증 필요 |
| VSS 스냅샷 | ✅ 구현 · ⚠️ 관리자 환경에서 수동 검증 필요 |
| 핸들 열거 | ⛔ 미구현 (P/Invoke 로 구현 가능) |
| 메모리 덤프 | ⛔ 범위 밖 (WinPmem 등 별도 도구 사용) |
| 아티팩트 파싱 / 분석 | ⛔ 범위 밖 (Hayabusa, PECmd, MFTECmd 등 사용) |

자동 테스트로 검증하기 어려운 영역도 숨기지 않고 공개합니다. 관리자 권한이 필요한 기능은 문서와 매니페스트 경고로
명시하며, 실행 중 실패하면 조용히 넘기지 않고 `failed`로 기록합니다.

---

## 7. 개발

```powershell
# 전체 테스트 (Pester 없이 자체 테스트 하네스로 94개 실행)
powershell -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1

# 단위 테스트만 실행 (실제 수집 제외)
.\tests\Run-Tests.ps1 -SkipIntegration

# 특정 테스트 파일만 실행
.\tests\Run-Tests.ps1 -File Ntfs
```

| 경로 | 설명 |
|---|---|
| `src/pomace.ps1` | CLI 진입점 |
| `src/Pomace/Core/` | 핵심 엔진 (경로 · 해시 · 로그 · 매니페스트 · NTFS · VSS · 압축 · 검증) |
| `src/Pomace/Collectors/` | 수집 방식별 구현체 |
| `src/catalog/artifacts.json` | 아티팩트 정의 (데이터) |
| `src/profiles/` | 프로파일 정의 (데이터) |
| `tests/` | 자체 테스트 하네스 및 단위/통합 테스트 |
| `tools/` | 현장 실행 · 의존성 점검 · 문법 검사 · 릴리스 패키징 |
| `manual/` | 설계 및 운영 문서 |
| `bin/` | 동봉 7-Zip(LGPL) 및 운영자가 배치하는 외부 도구 폴더 |

기여 방법과 코딩 규칙은 [CONTRIBUTING.md](CONTRIBUTING.md)를 참고해 주세요.

---

## 8. 라이선스와 법적 주의

**Apache-2.0** — [LICENSE](LICENSE) · [NOTICE](NOTICE)

POMACE는 **7-Zip(LGPL)만 동봉**하며, 그 외 서드파티 바이너리는 포함하거나 재배포하지 않습니다.
HollowsHunter(BSD-2-Clause)와 Sysinternals autorunsc(무료·비OSS)는 **운영자가 직접 준비**하고
각 도구의 라이선스를 확인해야 합니다. 동봉된 7-Zip의 라이선스 원문은 `bin/licenses/7-Zip-License.txt`에 있습니다.

> **법적 주의** — 이 도구는 대상 단말에서 개인정보와 업무자료를 수집합니다.
> 실제 사용 전에는 소유자 동의, 기관 보안성 검토, 개인정보보호법·통신비밀보호법 등 관련 법령 확인이 필요합니다.
> 먼저 [manual/THREAT-MODEL.md](manual/THREAT-MODEL.md)를 읽어 주세요.

---

## 9. 이름에 대해

`POMACE`는 사과에서 즙을 짜고 남은 부산물을 뜻합니다. 불필요한 요소를 덜어내고 남는 핵심 증거를
모은다는 의미를 담았고, 동시에
**P**owerShell **O**pen **M**ulti-artifact **A**cquisition & **C**ollection **E**ngine의 약자이기도 합니다.

> 상표 사용 주의: 문서에 언급된 상용 제품명은 각 권리자의 상표입니다. POMACE는 해당 제품과
> 제휴·후원·보증 관계가 없는 독립적인 오픈소스 프로젝트입니다.
