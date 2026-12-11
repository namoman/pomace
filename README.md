[![ci](https://github.com/namoman/pomace/actions/workflows/ci.yml/badge.svg)](https://github.com/namoman/pomace/actions/workflows/ci.yml)
[![license](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE.svg)](https://learn.microsoft.com/powershell/)
[![platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-0078D6.svg)](#요구-사항)
[![version](https://img.shields.io/badge/version-0.1.0-informational.svg)](CHANGELOG.md)

# POMACE

**PowerShell Open Multi-artifact Acquisition & Collection Engine**

> 사과를 눌러 즐기고 나면 남는 것은 *포메이스(pomace)* 입니다.
> 상용 수집 도구를 걷어낸 자리에 남는, 증거로서 가치 있는 것들을 모으는 도구입니다.

상용 포렌식 수집기(CIDER Collector 등)가 만드는 `WORKSTATION01_260101_120000` 같은 수집 폴더를
**오픈소스 스크립트만으로 같은 구조 그대로** 다시 만듭니다.
Windows에 기본 탑재된 PowerShell 5.1 만으로 동작하며, 수집 대상 단말에 설치할 것이 없습니다.

```text
Volatile\      실행 시점의 살아있는 상태 ─ 명령 출력 · 프로세스 · WMI · 예약작업 · 메모리 스캔
NonVolatile\   디스크에 남은 흔적 ─────── RAW NTFS · 레지스트리 · 이벤트로그 · 브라우저 · 프리패치
manifest\      파일별 SHA-256 · 아티팩트별 결과 · 호스트 정보
```

[English](README.en.md) · [아키텍처](manual/ARCHITECTURE.md) · [출력 형식](manual/OUTPUT-FORMAT.md) · [CIDER 대응표](manual/CIDER-COMPAT.md) · [운영 절차](manual/OPERATIONS.md) · [위협 모델](manual/THREAT-MODEL.md)

<details>
<summary><b>목차</b></summary>

1. [빠른 시작](#1-빠른-시작)
2. [수집 결과 구조](#2-수집-결과-구조)
3. [프로파일과 아티팩트](#3-프로파일과-아티팩트)
4. [설계 원칙](#4-설계-원칙)
5. [CIDER 대응](#5-cider-대응)
6. [현재 상태](#6-현재-상태)
7. [개발](#7-개발)
8. [라이선스와 법적 주의](#8-라이선스와-법적-주의)
9. [이름에 대해](#9-이름에-대해)

</details>

---

## 1. 빠른 시작

### 요구 사항

Windows 10 (1809+) 이상, Windows PowerShell 5.1 (기본 탑재), 관리자 권한 권장.
설치는 없습니다 — 저장소를 복제하거나 릴리스 ZIP을 풀고 바로 실행합니다.

```powershell
git clone https://github.com/namoman/pomace.git
cd pomace
```

### 실행

```powershell
# 1) 카탈로그 자체 점검 (최초 1회)
.\src\pomace.ps1 -Action validate

# 2) 무엇을 수집하는지 확인
.\src\pomace.ps1 -Action list-profiles
.\src\pomace.ps1 -Action list-artifacts

# 3) 시뮬레이션 — 파일을 쓰지 않고 계획만 확인
.\src\pomace.ps1 -Action collect -Profile full -DryRun

# 4) 수집 (관리자 권한 권장)
.\src\pomace.ps1 -Action collect -Profile full -Output D:\ir -Compress

# 5) 무결성 검증
.\src\pomace.ps1 -Action verify -Input D:\ir\WORKSTATION01_260101_120000

# 6) 카테고리별 요약
.\src\pomace.ps1 -Action inspect -Input D:\ir\WORKSTATION01_260101_120000
```

출력 예시 (값은 환경에 따라 다릅니다):

```text
  POMACE 0.1.0 - open forensic collection
  CIDER-compatible artifact layout / Apache-2.0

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

> **실행 정책으로 막히면**
> `powershell -ExecutionPolicy Bypass -File .\src\pomace.ps1 -Action collect -Profile full`

> **인코딩이 깨져 보이면** (한국어 Windows의 `Get-Content` 기본 동작)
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
   ├─ logs\collection.log     JSONL 실행 로그
   └─ cider_log.json          상용 도구 호환용 로그 사본
```

`NonVolatile` 은 원본 경로를 그대로 보존하므로, 기존 파서·절차·교육 자료를 수정 없이 쓸 수 있습니다.
규칙 전체는 [manual/OUTPUT-FORMAT.md](manual/OUTPUT-FORMAT.md).

---

## 3. 프로파일과 아티팩트

### 프로파일

| 프로파일 | 아티팩트 | 용도 |
|---:|---:|---|
| `full` | 55 | 상용 도구와 동등한 전체 수집 |
| `triage` | 29 | 실행 흔적·지속성·네트워크·사용자 행위 중심 1차 트리아지 |
| `volatile` | 26 | 라이브 대응 전용 — 대용량 복사 없이 수 분 내 종료 |
| `minimal` | 11 | 스모크 테스트 · 저대역 수집 |
| `ntfs` | 2 | RAW `$MFT` / `$LogFile` 만 |

```powershell
# 지속성 관련만 골라서
.\src\pomace.ps1 -Action collect -Include AUTORUNS,TASKS,PREFETCH

# 대용량 영역 제외
.\src\pomace.ps1 -Action collect -Exclude NTFS,WINEVT,BROWSER

# 수집량 상한 5 GB
.\src\pomace.ps1 -Action collect -Profile full -MaxTotalBytes 5GB
```

### 아티팩트 카탈로그

`src/catalog/artifacts.json` — **57개 아티팩트, 8가지 수집 방식.** 카탈로그는 코드가 아니라 데이터입니다.

| 수집 방식 | 개수 | 하는 일 |
|---|---:|---|
| `file` | 29 | 볼륨 상대 경로 템플릿(`Users\*\AppData\...`)을 확장해 그대로 미러링 |
| `command` | 19 | 명령을 실행해 stdout을 `.command` JSON으로 저장 |
| `registry` | 2 | 라이브 레지스트리 직접 읽기 (자동시작 · 설치 SW) |
| `ntfs` | 2 | RAW 볼륨에서 `$MFT`, `$LogFile` 추출 |
| `tool` | 2 | 외부 도구 실행 (HollowsHunter, autorunsc) |
| `tasks` | 1 | `schtasks` 출력을 작업별 파일로 분할 |
| `wmi` | 1 | WQL 14종 인벤토리 |
| `process` | 1 | 프로세스별 로드 모듈 |

항목을 추가하려면 `artifacts.json` 에 객체 하나를 넣고 `-Action validate` 를 돌리면 끝입니다.
스키마는 [manual/ARCHITECTURE.md](manual/ARCHITECTURE.md#3-아티팩트-스키마).

---

## 4. 설계 원칙

| 원칙 | 실제 구현 |
|---|---|
| **설치 불필요** | PowerShell 5.1 + .NET Framework 만 사용. Pester·Python·에이전트 없음 |
| **잠긴 파일 수집** | `FILE_SHARE_READ\|WRITE\|DELETE` 로 열어 살아있는 하이브·EVTX·ESE DB를 VSS 없이도 확보 |
| **긴 경로 안전** | `\\?\` 확장 경로를 직접 처리 — 260자 초과 프로필 경로에서도 실패하지 않음 |
| **출력 인코딩 판별** | 콘솔 출력을 **바이트로 받아** BOM → OEM 코드페이지 → UTF-8 순으로 엄격 디코딩. `euc_kr` 오류로 명령 결과를 통째로 잃지 않음 |
| **RAW NTFS** | 부트섹터 → `$MFT` 런리스트 파싱으로 `$MFT`·`$LogFile` 직접 읽기 (관리자 필요) |
| **부분 실패 격리** | 아티팩트 하나가 실패해도 수집은 계속. 실패 이유가 매니페스트에 남음 |
| **중단 복원력** | 파일 매니페스트를 건별로 즉시 flush — 도중에 꺼져도 무엇을 모았는지 남음 |
| **무결성 기본값** | 복사 스트리밍 중 SHA-256 동시 계산, `-Action verify` 로 사후 검증 |
| **경로 탈출 차단** | 카탈로그의 모든 경로 필드를 검증해 `..`·드라이브 문자를 거부 |
| **비밀값 비노출** | 아카이브 암호는 `POMACE_ARCHIVE_PASSWORD` 또는 대화형 입력 — 명령줄에 남기지 않음 |

---

## 5. CIDER 대응

| 영역 | CIDER | POMACE | 수준 |
|---|---|---|---|
| RAW NTFS `$MFT` / `$LogFile` | TSK 내장 | 자체 NTFS 파서 | ● |
| 레지스트리 하이브 + LOG | 수집 | 수집 (+ 라이브 값 파싱) | ● |
| 이벤트로그 전체 채널 | 수집 | 수집 | ● |
| 프리패치 / SRUM / Amcache | 수집 | 수집 | ● |
| 브라우저 / 점프리스트 / LNK / MRU | 수집 | 수집 | ● |
| 명령 출력 | 수집 | 수집 (인코딩 유실 개선) | ● |
| 예약작업 | 수집 | 수집 (+ 원본 raw 보존) | ● |
| WMI 인벤토리 | 15종 | 14종 (`Win32_Product` 제외) | ● |
| 프로세스 모듈 | `PROC_DLL_LIST` | 수집 | ◐ |
| 프로세스 핸들 | `PROC_HANDLE_LIST` | **미구현** | ○ |
| HollowsHunter | 실행 | 실행 (바이너리 미동봉) | ● |
| V3 로그 DB | 수집 | 수집 (포맷은 여전히 불투명) | ◐ |

● 완전 대체 · ◐ 부분 대체 · ○ 대체 어려움 — 전체 항목과 근거는 [manual/CIDER-COMPAT.md](manual/CIDER-COMPAT.md).

---

## 6. 현재 상태

**v0.1.0 — 동작하는 초안.** 카탈로그·수집 엔진·매니페스트·검증 도구가 서로 맞물려 동작하고,
권한이 필요 없는 구간은 자동 테스트로 검증됩니다.

| 구분 | 상태 |
|---|---|
| 카탈로그 · 프로파일 · 검증 CLI | ✅ 구현 · 테스트됨 |
| 파일 · 명령 · 작업 · 레지스트리 · WMI 수집기 | ✅ 구현 · 테스트됨 |
| 매니페스트 · 해시 · ZIP 패키징 | ✅ 구현 · 테스트됨 |
| RAW NTFS 파서 | ✅ 파서 단위 테스트 · ⚠️ 실 볼륨 E2E 수동 검증 필요 |
| VSS 스냅샷 | ✅ 구현 · ⚠️ 관리자 환경에서 수동 검증 필요 |
| 핸들 열거 | ⛔ 미구현 |
| 메모리 덤프 | ⛔ 범위 밖 (WinPmem 등 별도 사용) |
| 아티팩트 파싱 / 분석 | ⛔ 범위 밖 (Hayabusa, PECmd, MFTECmd 등 사용) |

검증 공백을 숨기지 않습니다. 관리자 권한이 필요한 경로는 테스트 대신 **문서와 매니페스트 경고**로
명시하고, 실패하면 조용히 넘어가지 않고 `failed` 로 기록합니다.

---

## 7. 개발

```powershell
# 전체 테스트 — Pester 불필요, 자체 하네스 (94개)
powershell -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1

# 단위 테스트만 (실 수집 없음)
.\tests\Run-Tests.ps1 -SkipIntegration

# 특정 파일만
.\tests\Run-Tests.ps1 -File Ntfs
```

| 경로 | 내용 |
|---|---|
| `src/pomace.ps1` | CLI 진입점 |
| `src/Pomace/Core/` | 엔진 — 경로 · 해시 · 로그 · 매니페스트 · NTFS · VSS · 압축 · 검증 |
| `src/Pomace/Collectors/` | 수집 방식별 구현 |
| `src/catalog/artifacts.json` | 아티팩트 정의 (데이터) |
| `src/profiles/` | 프로파일 정의 (데이터) |
| `tests/` | 자체 테스트 하네스 + 단위/통합 테스트 |
| `tools/` | 현장 실행 · 의존성 점검 · 문법 검사 · 릴리스 패키징 |
| `manual/` | 설계 문서 |
| `bin/` | 동봉 7-Zip(LGPL) + 운영자가 두는 외부 도구 자리 |

기여 절차와 코딩 규칙은 [CONTRIBUTING.md](CONTRIBUTING.md).

---

## 8. 라이선스와 법적 주의

**Apache-2.0** — [LICENSE](LICENSE) · [NOTICE](NOTICE)

POMACE는 **7-Zip(LGPL)만 동봉**하며, 그 외 서드파티 바이너리는 동봉·재배포하지 않습니다.
HollowsHunter(BSD-2-Clause)와 Sysinternals autorunsc(무료·비OSS)는 **운영자가 직접 준비**하고
각자의 라이선스를 확인해야 합니다. 동봉 7-Zip의 라이선스 원문은 `bin/licenses/7-Zip-License.txt`.

> **법적 주의** — 이 도구는 타인의 단말에서 개인정보·업무자료를 수집합니다.
> 사용 전 소유자 동의, 기관 보안성 검토, 개인정보보호법·통신비밀보호법 등 관련 법령 검토가 필요합니다.
> [manual/THREAT-MODEL.md](manual/THREAT-MODEL.md) 를 먼저 읽으세요.

---

## 9. 이름에 대해

`POMACE` 는 사과를 눌러 즐기고 남은 부산물을 뜻합니다. 상용 수집기를 거치고 남는 증거의
잔여물이라는 의미를 담았고, 동시에
**P**owerShell **O**pen **M**ulti-artifact **A**cquisition & **C**ollection **E**ngine 의 약자입니다.

> 상표 사용 주의: 상용 제품명(CIDER 등)은 각 권리자의 상표입니다. POMACE는 해당 제품과
> 제휴·후원·보증 관계가 없으며, 오직 공개된 산출물의 구조를 참고했을 뿐입니다.
