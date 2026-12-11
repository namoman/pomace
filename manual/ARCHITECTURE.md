# 아키텍처

> 대상 독자: POMACE에 아티팩트를 추가하거나 수집기를 수정하려는 개발자

---

## 1. 설계 원칙

| 원칙 | 이유 | 코드에서의 모습 |
|---|---|---|
| **데이터와 코드의 분리** | 수집 항목은 자주 바뀌고, 엔진은 드물게 바뀐다 | `src/catalog/artifacts.json`, `src/profiles/*.json` 은 데이터. 엔진은 선언을 해석만 함 |
| **추가 설치 없음** | 수집 대상은 대개 통제된 단말이고, USB에서 바로 실행해야 한다 | PowerShell 5.1 + .NET Framework. Pester·Python·모듈 설치 불필요 |
| **부분 실패 허용** | 3,000개 파일 중 1개 실패로 전체 수집을 잃으면 안 된다 | 아티팩트별 `try/catch`, 파일별 `failed` 행, 경고 누적 |
| **실패는 조용히 넘어가지 않는다** | "없음"과 "못 가져옴"은 분석에서 완전히 다르다 | `status: failed` + `error` + 로그. 스킵은 `skipped` + 이유 |
| **한 번 읽고 한 번 쓴다** | 1 GB 하이브를 두 번 읽으면 시간이 두 배 | 복사 스트림에서 해시 동시 계산 (`Copy-PomaceFileHashed`) |
| **레이아웃은 계약** | 기존 분석 절차·파서·교육자료가 그대로 돌아야 한다 | `NonVolatile\<DRIVE>\<CATEGORY>\<원본 상대경로>` 고정 |

---

## 2. 구성 요소와 데이터 흐름

```
                        ┌──────────────────────────┐
                        │  src/pomace.ps1  (CLI)    │
                        └────────────┬─────────────┘
                                     │ Import-Module
                        ┌────────────▼─────────────┐
                        │     Pomace.psm1          │  파일 로드 순서를 고정
                        └────────────┬─────────────┘
              ┌──────────────────────┼──────────────────────┐
              │                      │                      │
      ┌───────▼────────┐   ┌─────────▼─────────┐   ┌────────▼────────┐
      │  Core/         │   │  Collectors/      │   │  catalog +      │
      │  엔진 기반     │   │  수집 방식 8종     │   │  profiles (데이터)│
      └────────────────┘   └───────────────────┘   └─────────────────┘
```

### 실행 순서 (`Invoke-PomaceCollection`)

```
1. 카탈로그 로드 → Test-PomaceCatalog (정적 검증, 실패 시 즉시 중단)
2. 프로파일 로드 → Select-PomaceArtifact (include/exclude 적용)
3. 세션 폴더 생성  <Output>\<HOST>_<YYMMDD>_<HHMMSS>\
   (이미 존재하면 예외 — 기존 수집물을 덮어쓰지 않는다)
4. Run 상태 초기화 + JSONL 로그 + files.csv 스트림 열기
5. 환경 정보 수집 (OS 빌드, 권한, 코드페이지, 표준시간대)
6. (선택) VSS 스냅샷 생성
7. 아티팩트 루프 → 방식별 수집기로 디스패치 (try/catch)
8. files.csv flush/close → collection.json 작성 → README.txt 작성
9. logs\collection.log 를 cider_log.json 으로 복사 (호환)
10. (선택) ZIP 패키징 + .sha256 사이드카
11. (선택) 7z AES-256 암호화
12. (조건) VSS 스냅샷 삭제 (-KeepVss 아니면)
13. 요약 출력, 종료 코드 반환
```

### 왜 로그를 먼저 여는가

수집 도중 전원이 꺼지거나 응답자가 단말을 끄면, 메모리에 있던 매니페스트는 사라집니다.
`files.csv` 는 **파일 1건마다 즉시 flush** 하므로, `-Action verify` 로 "여기까지는 받았다"를
증명할 수 있습니다. 로그 역시 레코드 단위 append 입니다.

---

## 3. 아티팩트 스키마

`src/catalog/artifacts.json` 의 객체 하나가 아티팩트 하나입니다.

### 3.1 공통 필드

| 필드 | 필수 | 설명 |
|---|---|---|
| `id` | ✔ | 고유 식별자. `영역.이름` 관례 (`registry.user-hives`) |
| `name` | ✔ | 사람이 읽는 이름. 일부 수집기에서 출력 파일명 기본값으로 사용 |
| `category` | ✔ | 출력 폴더명. **경로 구분자를 포함할 수 없다** (검증에서 거부) |
| `collection` | ✔ | `file` \| `command` \| `tasks` \| `registry` \| `wmi` \| `tool` \| `ntfs` \| `process` |
| `volatile` | ✔ | 라이브 상태인지. `volatile` 프로파일 선택 기준 |
| `default` | ✔ | `full` 프로파일 포함 여부 |
| `tags` | | `cider`, `essentials`, `triage`, `persistence`, `pomace` 등. 프로파일 선택자 |
| `description` | | 무엇을 왜 모으는지 |
| `cider` | | `{ inCider, artifact, parity }`. `parity` 는 `exact` \| `renamed` \| `extension` \| `pomace-only` |
| `oss` | | 같은 데이터를 분석하는 오픈소스 도구 (참고용, 실행하지 않음) |

### 3.2 `collection: "file"`

```json
"file": {
  "volume": "system",                 // "system" | "all" | "C" | "D"
  "paths": ["Users\\*\\NTUSER.DAT"],   // 볼륨 루트 기준 템플릿, `*`/`?` 지원
  "recurse": false,                    // 디렉터리 매치를 하위까지 훑을지
  "include": ["History", "Network\\Cookies"],  // 파일명 또는 경로 접미사 필터
  "maxBytes": 268435456                // 이 크기 초과 파일은 skipped 로 기록
}
```

출력: `NonVolatile\<DRIVE>\<CATEGORY>\<템플릿이 매치한 상대경로>`

**경로 템플릿 규칙**

- 구분자는 `\` (JSON 안에서는 `\\`). `/` 도 허용되며 정규화된다.
- 한 세그먼트 안의 `*`, `?` 만 와일드카드다. `**` 는 지원하지 않고 `recurse` 를 쓴다.
- 세그먼트 단위로 확장하므로, 어느 세그먼트에서 매치가 끊겼는지 로그로 알 수 있다.
- `include` 패턴에 `\` 가 없으면 **파일명**과 매치, 있으면 **경로 또는 경로 접미사**와 매치한다.
  (`Network\Cookies` → `Default\Network\Cookies` 매치)

### 3.3 `collection: "command"`

```json
"command": {
  "exe": "sc.exe",
  "args": ["query"],
  "timeoutSec": 120,
  "artifactName": "WindowsServiceProcessList",
  "output": "Volatile/COMMAND"
}
```

- `args` 안의 `{{OUTPUT_FILE}}` 은 출력 폴더 기준 파일 경로로 치환된다 (csvde 용).
- 출력: `<output>\<artifactName>.command` — 4.1 형식.
- `exe` 는 `Get-Command`, `%SystemRoot%\System32`, `System32\wbem`, `SysWOW64` 순으로 탐색.

### 3.4 `collection: "tasks"`

`{ exe, args[], timeoutSec, output }`. `schtasks /query /fo LIST /v` 를 **한 번만** 실행하고,
빈 줄로 구분된 블록을 작업별 `.command` 로 쪼갠다. 원본 출력은 `_schtasks_raw.command` 로
항상 함께 보존한다 (로캘 파싱 실패 대비).

### 3.5 `collection: "registry"`

```json
"registry": {
  "output": "Volatile/AUTORUNS",
  "fileName": "Windows Registry Runkeys-registry.json",
  "keys": [ { "hive": "HKLM", "path": "software\\microsoft\\windows\\currentversion\\run" } ],
  "allUsers": { "output": "Volatile/AUTORUNS", "fileName": "Windows Registry Runkeys (Users)-registry.json" }
}
```

`allUsers` 가 있으면 `HKU\<SID>` 를 순회하며 `keys` 중 `HKCU` 항목을 각 사용자에 대해 반복한다.`keys[].enumerateSubKeys: true` 이면 그 키의 하위 키를 **각각 별도 항목으로** 읽는다 — `...\Uninstall` 처럼 컨테이너 키 하나에 항목이 몰려 있는 경우에 필요하다 (`software.inventory`).

### 3.6 `collection: "wmi"`

`{ output, queries: [ { name, wql } ] }`. 쿼리 하나당 `<name>-WMI.json` 한 파일.

### 3.7 `collection: "tool"`

```json
"tool": {
  "executable": "hollows_hunter64.exe",
  "args": ["/json", "/shellcode", "/quiet"],
  "outputDir": "Volatile/HollowsHunter",
  "timeoutSec": 1800,
  "download": "https://...",
  "license": "BSD-2-Clause"
}
```

- 실행 파일 탐색 순서: `-ToolsPath` → 저장소 `bin\` → `PATH`.
- 못 찾으면 `skipped` + 다운로드 URL 을 경고에 남긴다. **동봉하지 않는다.**
- 출력 폴더를 **첫 번째 인자**로 넘긴다 (HollowsHunter 규약).
- 실행 후 새로 생긴 파일을 열거해 해시와 함께 매니페스트에 넣는다.

### 3.8 `collection: "ntfs"`

`{ record, fileName, volume, maxBytes }`. `record` 는 MFT 레코드 번호
(`$MFT`=0, `$LogFile`=2). 관리자 권한이 없으면 `failed` 로 기록하고 종료.

### 3.9 `collection: "process"`

`{ output, fileNamePrefix }`. 프로세스마다 `WinProcWithModules_<name>_<pid>.command`.

---

## 4. 수집 파이프라인 상세

### 4.1 잠긴 파일 읽기

```powershell
[System.IO.File]::Open($path, 'Open', 'Read', 'ReadWrite,Delete')
```

`FILE_SHARE_READ | WRITE | DELETE` 로 열기 때문에 NTFS 드라이버가 독점하지 않은 파일은
**VSS 없이도** 읽힌다. 여기서 읽히는 것:

- `SYSTEM`, `SOFTWARE`, `SAM`, `SECURITY`, `NTUSER.DAT`, `UsrClass.dat` (+ `.LOG1/.LOG2`)
- `*.evtx` (열려 있는 채널 포함)
- `SRUDB.dat`, `qmgr.db`, `WebCacheV01.dat`, `wpndatabase.db` (WAL 동반)

여기서도 안 되는 것: `$MFT`, `$LogFile`, `$UsnJrnl`, 그리고 배타적으로 잠긴 일부 AV DB.
둘 중 `$MFT`/`$LogFile` 은 RAW 경로(4.3)로, 나머지는 VSS(5장)로 처리한다.

### 4.2 긴 경로

`\\?\` 접두사는 OS 경로 정규화를 끄므로, 상대경로와 `..` 를 먼저 절대경로로 바꾼 뒤 붙인다
(`ConvertTo-PomaceExtendedPath`). 이 처리가 없으면 260자를 넘는 사용자 프로필에서 조용히 실패한다.

### 4.3 RAW NTFS

```
\\.\C: 열기 (관리자)
  └ 부트섹터(512B) 파싱
      ├ BytesPerSector(0x0B), SectorsPerCluster(0x0D)
      ├ MftLcn(0x30)
      └ ClustersPerFileRecord(0x40): 음수 → 2^n 바이트, 양수 → n 클러스터
  └ MftLcn × BytesPerCluster 위치에서 레코드 0 읽기
      └ 'FILE' 시그니처 확인
      └ 속성 순회 → 타입 0x80(DATA), 이름 없음, 비상주
          ├ RealSize(속성+0x30)
          └ MappingPairsOffset(속성+0x20) → 런리스트 디코딩
  └ 레코드 0 이면 그 런리스트가 곧 $MFT 전체
  └ 레코드 N 이면 N×RecordSize 를 런리스트로 역매핑해 레코드를 읽고, 그 $DATA 를 스트리밍
```

파서는 `byte[]` 를 받는 순수 함수로 분리되어 있어(`Read-PomaceNtfsBootInfo`,
`Get-PomaceNtfsRunlist`, `Get-PomaceNtfsDataRuns`, `Get-PomaceNtfsVolumeOffset`)
합성 버퍼로 단위 테스트가 가능하다. 실제 볼륨 E2E는 관리자 권한이 필요해 수동 검증 대상이다.

**스파스 런**은 0으로 채워 오프셋을 보존한다. `$MFT` 의 `RealSize` 를 넘는 부분은 쓰지 않는다.

### 4.4 명령 출력 인코딩

```
자식 프로세스 stdout/stderr → BaseStream 을 MemoryStream 으로 그대로 복사 (바이트)
                                    ↓
        BOM 검사 → OEM 코드페이지(엄격) → UTF-8(엄격) → 최초 후보(손실 허용)
```

상용 도구가 `'euc_kr' codec can't decode byte 0x99` 로 명령 2건을 통째로 잃은 지점입니다.
POMACE는 **엄격 디코더를 순서대로 시도**하고, 모두 실패하면 손실 디코딩으로 떨어져
아티팩트를 버리지 않습니다.

동시에 `cmd_exit_code`, `cmd_duration_ms`, `cmd_stderr` 를 함께 저장해
"빈 출력"과 "명령 실패"를 구분할 수 있게 했습니다.

---

## 5. Volume Shadow Copy

`Win32_ShadowCopy.Create(Volume, 'ClientAccessible')` 로 볼륨마다 스냅샷을 만들고,
`\\?\GLOBALROOT\Device\HarddiskVolumeShadowCopyN\` 로 원본 경로를 재작성한다.

- `Test-PomaceVssAvailable` 이 **관리자 + VSS 서비스 실행 중 + WMI 접근 가능**을 모두 확인한 뒤에만 시도한다.
- 생성한 스냅샷만 삭제한다 (`-KeepVss` 로 보존 가능). 기존 스냅샷은 건드리지 않는다.
- 실패 시 경고 후 라이브 읽기로 폴백한다 — 수집을 중단하지 않는다.

---

## 6. 패키징

`New-PomaceArchive` 는 `ZipArchive` 에 엔트리를 하나씩 추가한다.
`Compress-Archive` 를 쓰지 않는 이유:

- 2 GB 한계와 메모리 사용량
- `Compress-Archive` 는 실패 시 부분 zip 을 남긴다

Zip64 / UTF-8 엔트리 이름(한글 경로)은 `ZipArchive` 가 처리한다.
아카이브 생성 후 `<세션이름>.zip.sha256` 사이드카를 남긴다.

**암호화**는 7-Zip 에 위임한다 (AES-256, `-mhe=on` 으로 헤더까지 암호화).
비밀번호는 명령줄에 넣지 않고 **자식 프로세스 stdin** 으로 전달한다 (`-p` 는 프롬프트 모드).
`bin\7z.exe` 동봉본을 먼저 찾고, 없으면 설치본(`Program Files`)·`PATH` 순으로 찾는다.
모두 없으면 조용히 건너뛰지 않고 경고를 남긴다.

---

## 7. 확장하기

### 7.1 아티팩트 추가 (코드 수정 없음)

`src/catalog/artifacts.json` 의 `artifacts` 배열에 객체를 넣고 검증한다.

```powershell
.\src\pomace.ps1 -Action validate
.\src\pomace.ps1 -Action list-artifacts | Select-String 'my-new'
```

### 7.2 수집 방식 추가

1. `src/Pomace/Collectors/MyKind.ps1` 에 `Invoke-PomaceMyKindArtifact -Artifact $a -Context $ctx` 작성.
   반환값은 반드시 `Add-PomaceArtifactResult`.
2. `Core/Catalog.ps1` 의 `$script:PomaceCollectionKinds` 에 `'mykind'` 추가.
3. `Test-PomaceCatalog` 의 `switch` 에 필수 필드 검증 추가.
4. `Core/Engine.ps1` 의 `Invoke-PomaceArtifactDispatch` 에 분기 추가.
5. `Pomace.psm1` 의 `$script:PomaceSourceFiles` 에 파일 등록.
6. `tests/Unit/` 에 테스트 추가.

### 7.3 프로파일 추가

`src/profiles/<name>.json`:

```json
{
  "description": "설명",
  "select": {
    "tagsAny": ["essentials"],
    "collections": ["file"],
    "volatile": false,
    "ids": ["prefetch*"]
  }
}
```

선택자 필드: `ids`, `categories`, `collections`, `volatile`, `default`, `tagsAny`, `tagsAll`.
모두 AND 로 결합되며, 배열 내부는 OR 이다.

---

## 8. 실패 처리 규약

| 상황 | `status` | 매니페스트 | 로그 |
|---|---|---|---|
| 정상 | `ok` | `collected` 행 | INFO |
| 일부 파일 실패 | `partial` | `failed` 행 + 이유 | WARNING |
| 전부 실패 | `failed` | `failed` 행 | WARNING |
| 도구 없음 | `skipped` | 행 없음 | WARNING + URL |
| 크기 초과 | `ok`/`partial` | `skipped` 행 + `maxBytes` 이유 | WARNING |
| 드라이런 | `dry-run` | 행 없음 | INFO |
| 아티팩트 예외 | `failed` | 없음 | ERROR (`warnings[]` 에도 누적) |

`manifest/collection.json` 의 `warnings` 배열에 사람이 읽을 경고가 모두 모입니다.
`-Action verify` 는 `failed`/`skipped` 행을 실패로 계산하지 않지만 개수를 보고합니다.

---

## 9. 알려진 한계

- **스레드 없음.** 파일 복사는 단일 스레드다. 3 GB / 3,000 파일 수집에 수 분이 걸린다.
  병렬화는 `-ThrottleLimit` 로 추가할 예정이나, 포렌식 수집에서 동시 I/O 는
  타임스탬프 오염과 대상 시스템 부하를 유발하므로 기본값은 직렬이어야 한다.
- **드라이런은 파일 시스템을 검사하지 않는다.** 템플릿 확장 없이 아티팩트 목록만 평가한다
  (수 GB 디렉터리를 두 번 훑지 않기 위해). 매치 개수 예측이 필요하면 `-Profile minimal` 로
  소규모 실제 수집을 권장.
- **`include` 필터는 열거 후 적용된다.** `Chrome\User Data` 하위 전체를 열거한 뒤 거르므로
  프로필이 큰 경우 느리다.
- **핸들 열거 미구현.** 관리(.NET) API 는 없지만 `NtQuerySystemInformation(SystemExtendedHandleInformation)`
  P/Invoke 로 구현 가능하다. 즉 **불가능이 아니라 미착수**다. 그때까지는 `handle.exe`(Sysinternals)
  또는 System Informer 로 대체한다.
