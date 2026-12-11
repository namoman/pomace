# 기여 안내

POMACE에 관심을 가져 주셔서 고맙습니다. 이 문서는 무엇을 어떻게 기여하면 되는지,
그리고 어떤 변경이 받아들여지기 어려운지를 설명합니다.

---

## 1. 가장 환영하는 기여

| 순위 | 유형 | 난이도 | 설명 |
|---|---|---|---|
| 1 | **아티팩트 경로 추가/수정** | 낮음 | `src/catalog/artifacts.json` 만 수정. Windows 빌드별 경로 변화 반영 |
| 2 | **실환경 검증 결과** | 중간 | 관리자 권한이 필요한 RAW NTFS·VSS 경로의 실측 결과 |
| 3 | **한국어 로캘 파싱 개선** | 중간 | `schtasks`, `netsh`, `sc query` 출력은 로캘 의존 |
| 4 | **테스트 픽스처** | 중간 | 구조만 남기고 내용을 익명화한 수집물 샘플 |
| 5 | **문서 번역/개선** | 낮음 | 오탈자, 잘못된 명령 예시 |

---

## 2. 개발 환경

```powershell
git clone <repo> pomace
cd pomace

# 실행 정책 (개발 세션에서만)
Set-ExecutionPolicy -Scope Process Bypass

# 카탈로그 검증
.\src\pomace.ps1 -Action validate

# 테스트 (Pester 설치 불필요)
.\tests\Run-Tests.ps1
```

### 요구 사항

- Windows 10 1809+ 또는 Windows 11
- Windows PowerShell 5.1 (필수), PowerShell 7 (권장 — CI에서 둘 다 검증)
- Git

---

## 3. 코딩 규칙

### 3.1 PowerShell

- **Windows PowerShell 5.1 에서 동작해야 합니다.** `??`, `?:`, `-Parallel`, `ForEach-Object -Parallel` 금지.
- **Pester·외부 모듈 의존 금지.** 테스트는 `tests/Run-Tests.ps1` 자체 하네스를 씁니다.
- 함수 이름은 `동사-Pomace명사` 형식 (`Invoke-PomaceFileArtifact`). 모듈 내부 함수도 접두사를 붙입니다.
- `[CmdletBinding()]` + `param()` 블록 + 타입 지정을 사용합니다.
- 파일 상단에 `#Requires -Version 5.1`.
- 주석은 **왜**를 씁니다. 무엇을 하는지는 코드가 말합니다.

```powershell
# 좋음: 이유가 있다
# \\?\ 는 OS 경로 정규화를 끄므로 '..' 를 먼저 접어야 한다.
$normalized = [System.IO.Path]::GetFullPath($Path)

# 나쁨: 코드를 다시 읽는 주석
# 경로를 정규화한다
```

- 경로는 항상 `ConvertTo-PomaceExtendedPath` 를 거칩니다. 260자에서 조용히 실패하는 것을 막기 위함입니다.
- 파일 I/O 는 `FileShare.ReadWrite -bor FileShare.Delete` 로 엽니다.
- 예외를 삼키지 마세요. `catch { }` 대신 로그를 남기거나 `$null` 을 명시적으로 반환합니다.

### 3.2 JSON

- 카탈로그와 프로파일은 **데이터**입니다. 로직을 넣지 마세요.
- 들여쓰기 2칸, 후행 쉼표 없음, UTF-8.
- 카탈로그를 수정하면 반드시 `-Action validate` 를 돌리세요.

### 3.3 문서

- 사용자 대상 문서는 **한국어 우선**, `README.en.md` 는 영문 요약.
- 코드 주석과 카탈로그 `description` 은 영문 (국제 기여자 고려).
- 명령 예시는 실제로 동작하는 것이어야 합니다.

---

## 4. 아티팩트 추가하기

코드 수정 없이 `src/catalog/artifacts.json` 에 객체를 추가합니다.

```json
{
  "id": "myartifact",
  "name": "My artifact",
  "category": "MYCATEGORY",
  "collection": "file",
  "volatile": false,
  "default": true,
  "tags": ["triage"],
  "description": "What it is and why it matters.",
  "cider": { "inCider": false, "artifact": null, "parity": "pomace-only" },
  "oss": ["Tool that parses it"],
  "file": {
    "volume": "system",
    "paths": ["Users\\*\\AppData\\Local\\Something\\*"],
    "recurse": true,
    "maxBytes": 134217728
  }
}
```

체크리스트:

- [ ] `id` 가 기존 항목과 겹치지 않는가
- [ ] `category` 가 단일 경로 세그먼트인가 (`\` `/` 없음)
- [ ] `paths` 가 볼륨 루트 기준 상대경로인가 (`C:\` 로 시작하지 않음)
- [ ] `maxBytes` 로 폭주 가능성을 막았는가
- [ ] `cider.inCider` 와 `parity` 를 정직하게 적었는가
- [ ] `-Action validate` 통과
- [ ] 실제 단말에서 `-Include <id>` 로 수집 확인

---

## 5. 테스트

새 기능에는 테스트를 붙입니다. 위치:

- 단위 테스트: `tests/Unit/<영역>.Tests.ps1`
- 통합 테스트: `tests/Integration/`

```powershell
# 특정 테스트만 (이름 패턴)
.\tests\Run-Tests.ps1 -Filter '*runlist*'

# 특정 테스트 파일만
.\tests\Run-Tests.ps1 -File Ntfs

# 전체
.\tests\Run-Tests.ps1
```

### 테스트 작성 규칙

- 외부 상태에 의존하지 마세요. 임시 폴더에서 시작하고 `finally` 에서 정리합니다.
- 관리자 권한이 필요한 동작은 **단위 테스트로 분리**합니다. 예: NTFS 파서는 합성 `byte[]` 로 테스트.
- 네트워크 접근 금지.
- 시간 의존 테스트는 고정 `[datetime]` 을 주입합니다.

---

## 6. 커밋 / PR

### 커밋 메시지

```
<영역>: <변경 요약>

<본문 — 왜 바꿨는지>
```

영역 예: `catalog`, `collectors`, `core`, `cli`, `docs`, `tests`, `ci`

```
catalog: add Firefox profile artifact

CIDER only collects Chromium-based browsers. Firefox stores the same evidence under
%APPDATA%\Mozilla\Firefox\Profiles, and Korean government sites still see Firefox use.
```

### PR 체크리스트

- [ ] `.\tests\Run-Tests.ps1` 통과 (5.1)
- [ ] `.\src\pomace.ps1 -Action validate` 통과
- [ ] 관리자 권한 경로를 건드렸다면 수동 검증 결과를 PR 본문에 기재
- [ ] 문서 갱신 (해당 시)
- [ ] `CHANGELOG.md` 갱신
- [ ] 개인정보·실제 수집물이 포함되지 않았는지 확인 (**필수**)

---

## 7. 받아들이기 어려운 변경

| 유형 | 이유 |
|---|---|
| 서드파티 바이너리 커밋 | 라이선스·공급망. `bin/` 은 동봉 7-Zip 외 gitignore 대상 |
| Pester·Python·NuGet 의존 추가 | 수집 단말은 통제된 환경. 설치 없이 돌아야 함 |
| 수집기에 파싱/분석 기능 내장 | 의존성이 수집 단말로 전파됨. 분석은 전문 도구 영역 |
| 수집을 기본값으로 광범위하게 확장 | 대상 시스템 부하. 카탈로그 옵션으로 제공 |
| 실제 개인정보가 담긴 픽스처 | 즉시 반려. 익명화 필수 |
| 기본값을 공격적으로 바꾸는 변경 | 포렌식 도구의 기본값은 보수적이어야 함 |

---

## 8. 라이선스

기여하신 코드는 **Apache-2.0** 으로 배포되는 것에 동의하는 것으로 간주합니다.
별도 CLA는 없습니다.

서드파티 코드를 참고했다면 `NOTICE` 에 출처와 라이선스를 적고 PR 본문에 밝혀 주세요.
