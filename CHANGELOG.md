# 변경 이력

이 프로젝트의 주요 변경 사항을 기록합니다.
형식은 [Keep a Changelog](https://keepachangelog.com/ko/1.1.0/) 를,
버전은 [유의적 버전](https://semver.org/lang/ko/) 을 따릅니다.

---

## [Unreleased]

### 예정
- `$UsnJrnl:$J` 수집
- 병렬 파일 복사 (`-ThrottleLimit`, 기본값은 직렬 유지)
- 아카이브를 압축 해제하지 않고 검증 (`verify --archive`)
- 한국형 보안 소프트웨어 전용 아티팩트

---

## [0.1.0] — 2026-12-12

첫 동작 버전. 카탈로그·수집 엔진·매니페스트·검증 도구가 서로 맞물려 동작합니다.

### 추가

**카탈로그**
- 데이터 기반 아티팩트 카탈로그 57종 (`src/catalog/artifacts.json`)
- 수집 방식 8종: `file` `command` `tasks` `registry` `wmi` `tool` `ntfs` `process`
- 프로파일 5종: `full` `triage` `volatile` `ntfs` `minimal`
- 카탈로그 정적 검증 (`-Action validate`) — 중복 ID, 필수 필드, 카테고리 및 **모든 경로 필드**의 경로 탈출 검사
- 아카이브 암호를 `POMACE_ARCHIVE_PASSWORD` 환경변수 또는 대화형 입력으로 받도록 변경 (명령줄 노출 제거)
- `verify` 가 세션 루트를 벗어나는 매니페스트 행을 거부

**수집기**
- 파일 미러링: 볼륨 상대 경로 템플릿, 세그먼트 단위 와일드카드 확장, `include` 접미사 필터
- `FILE_SHARE_READ|WRITE|DELETE` 공유 읽기로 라이브 하이브·EVTX·ESE DB 수집
- 긴 경로(`\\?\`) 대응, 정션/심볼릭 링크 회피
- 명령 실행: 프로세스당 스트리밍 stdout/stderr 바이트 캡처, 타임아웃 시 강제 종료
- 출력 인코딩 다단계 판별 (BOM → OEM 코드페이지 → UTF-8 → 손실 허용)
- `schtasks /query /fo LIST /v` 파싱 → 작업별 `.command` + 원본 raw 보존
- 라이브 레지스트리 값 읽기 (`*-registry.json`), 하위 키 열거 지원 (`enumerateSubKeys`)
- 설치 소프트웨어 인벤토리 (`software.inventory`) — `Win32_Product` 조회를 Uninstall 키 읽기로 대체
- WQL 인벤토리 14종 (`*-WMI.json`), `Win32_Product` 제외
- RAW NTFS: 부트섹터·MFT 런리스트 파싱으로 `$MFT`·`$LogFile` 추출
- 외부 도구 실행 (HollowsHunter, autorunsc) — 바이너리 미동봉, 미설치 시 명확한 skip
- 프로세스별 로드 모듈 인벤토리 (`WinProcWithModules_*`)

**무결성·출력**
- 복사 스트리밍 중 SHA-256 동시 계산 (파일당 1회 읽기)
- `manifest/files.csv` — 파일마다 크기·해시·타임스탬프·출처·비고, 행 단위 즉시 flush
- `manifest/collection.json` — 호스트 사실, 아티팩트별 결과, 경고
- JSONL 실행 로그 + `cider_log.json` 호환 사본
- 인수자용 `manifest/README.txt` 자동 생성
- ZIP(Zip64) 패키징 + `.sha256` 사이드카
- 7z AES-256 암호화 (비밀번호는 stdin 전달, 명령줄 노출 없음)

**운영 도구**
- `-Action verify` — 존재·크기·해시·매니페스트 누락(orphan) 검사, 종료 코드로 판정
- `-Action inspect` — 카테고리별 파일 수·용량 요약
- `-Action list-artifacts`, `-Action list-profiles`, `-Action version`
- `-DryRun` — 파일을 쓰지 않고 계획만 평가
- VSS 스냅샷 (관리자 + VSS 서비스 확인 후에만, 이번 실행이 만든 것만 삭제)

**테스트·문서**
- 의존성 없는 자체 테스트 하네스 (`tests/Run-Tests.ps1`, Pester 불필요)
- 단위 테스트 6종 + 통합 테스트 1종 (카탈로그, 경로 해석, 명령·인코딩, NTFS 파서, schtasks 파싱, 저장소, 실 수집 E2E)
- 문서: 아키텍처, 출력 형식, CIDER 대응표, 위협 모델, 운영 절차, 로드맵
- Apache-2.0 라이선스 및 NOTICE

### 설계 결정 (기록)

- **정규화된 단일 JSON 출력** — 상용 도구 대응표가 지적한 "도구별 출력 형식 상이" 문제를
  표준 봉투 3종(`.command`, `-registry.json`, `-WMI.json`) + 단일 `files.csv` 로 해결
- **수집과 분석의 분리** — 파서를 내장하지 않아 의존성이 수집 단말로 전파되지 않음
- **`Win32_Product` 배제** — MSI 전체 재평가 부작용 회피, Uninstall 레지스트리로 대체
- **SHA-256 기본** — MD5는 `-HashAlgorithm MD5` 로 선택 가능 (기존 파이프라인 호환)
- **볼륨 전체 스캔 대신 카탈로그 경로** — 예측 가능성과 대상 부하를 우선. 커버리지 확장은
  카탈로그 수정으로 해결

### 알려진 한계

- 프로세스 핸들 열거 미구현 (관리 API 는 없으나 `NtQuerySystemInformation` P/Invoke 로 구현 가능 — 미착수)
- RAW NTFS·VSS 경로는 관리자 권한이 필요해 자동 E2E 테스트 대상에서 제외
- `include` 필터는 디렉터리 전체를 열거한 뒤 적용 → 큰 브라우저 프로필에서 느림
- 파일 복사는 단일 스레드

---

[Unreleased]: https://github.com/namoman/pomace/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/namoman/pomace/releases/tag/v0.1.0
