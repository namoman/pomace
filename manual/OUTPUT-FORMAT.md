# 출력 형식

> 대상 독자: POMACE 수집물을 파싱하는 분석 도구 개발자, 기존 분석 절차를 옮기는 사람

---

## 1. 세션 트리

```
<Output>\<HOST>_<YYMMDD>_<HHMMSS>\
├─ NonVolatile\
│  └─ <DRIVE>\<CATEGORY>\<원본 상대경로>
├─ Volatile\
│  └─ <CATEGORY>\<artifact>.<ext>
├─ manifest\
│  ├─ collection.json
│  ├─ files.csv
│  └─ README.txt
├─ logs\
│  └─ collection.log
└─ cider_log.json
```

- `<HOST>` 는 `%COMPUTERNAME%` 에서 `[A-Za-z0-9_-]` 외 문자를 `_` 로 치환한 값.
- `cider_log.json` 은 `logs\collection.log` 의 **바이트 단위 사본**이다.
  상용 도구 수집물을 읽는 기존 스크립트가 루트에서 로그를 찾기 때문에 남긴다.

---

## 2. `.command` — 명령 출력 봉투

CIDER와 **동일한 키**를 사용한다. POMACE는 진단 필드 3개를 추가로 넣는다.

```json
[
  {
    "Name": "WindowsSystemInfo",
    "@timestamp": "2026-12-04T18:42:57",
    "Command": "systeminfo.exe",
    "Data": {
      "cmd_tmp_key": "호스트 이름:   USER\r\nOS 이름: ...",
      "cmd_exit_code": 0,
      "cmd_duration_ms": 4612,
      "cmd_stderr": ""
    },
    "output": "Volatile/COMMAND"
  }
]
```

| 키 | 타입 | 설명 |
|---|---|---|
| `Name` | string | 아티팩트 이름. 파일명(확장자 제외)과 같다 |
| `@timestamp` | string | `YYYY-MM-DDTHH:mm:ss` (로컬, 초 정밀도) |
| `Command` | string | 실행한 명령줄 |
| `Data.cmd_tmp_key` | string | 원본 출력(디코딩 후). 빈 출력이면 `""` |
| `Data.cmd_exit_code` | number \| null | 종료 코드. POMACE 확장 |
| `Data.cmd_duration_ms` | number | 실행 시간(ms). POMACE 확장 |
| `Data.cmd_stderr` | string | 표준 오류(비어 있으면 생략). POMACE 확장 |
| `output` | string | 이 아티팩트의 출력 폴더 (POSIX 구분자) |

배열에 원소가 하나뿐인 이유: CIDER가 그렇게 만들었고, 기존 파서가 `[0]` 을 읽기 때문이다.

### 2.1 `Data` 가 구조화된 경우

`schtasks` 아티팩트는 `cmd_tmp_key` 대신 **원본 키-값 쌍**을 그대로 갖는다.
키는 로컬라이즈된 원문이다(한국어 Windows면 `"작업 이름"`).

```json
[
  {
    "Name": "task_Microsoft_Windows_Defrag_ScheduledDefrag",
    "@timestamp": "2026-12-08T14:46:43",
    "Command": "schtasks.exe /query /fo LIST /v",
    "Data": {
      "폴더": "\\Microsoft\\Windows\\Defrag",
      "작업 이름": "\\Microsoft\\Windows\\Defrag\\ScheduledDefrag",
      "상태": "준비",
      "실행할 작업": "%windir%\\system32\\defrag.exe -c -h -o -$"
    },
    "output": "Volatile/TASKS"
  }
]
```

> **로캘 주의.** 키가 로컬라이즈되어 있으므로 `"TaskName"` 으로만 찾으면 한국어 단말에서 실패한다.
> 값이 `\` 로 시작하는 항목 중 **가장 긴 것**이 작업 경로다(폴더 항목은 항상 그 접두사).
> 파싱이 어긋날 경우를 대비해 `Volatile/TASKS/_schtasks_raw.command` 에 원본 전체가 남는다.

---

## 3. `*-registry.json`

```json
[
  {
    "Name": "Windows Registry Runkeys",
    "Keys": [
      {
        "Path": "HKEY_LOCAL_MACHINE\\software\\microsoft\\windows\\currentversion\\run",
        "Value": [
          {
            "key": "SecurityHealth",
            "@timestamp": "2026-12-08T14:48:28",
            "value": "%windir%\\system32\\SecurityHealthSystray.exe",
            "type": 2
          }
        ]
      }
    ]
  }
]
```

| `type` | 레지스트리 타입 |
|---|---|
| 0 | REG_NONE |
| 1 | REG_SZ |
| 2 | REG_EXPAND_SZ |
| 3 | REG_BINARY — 값은 **Base64 문자열** |
| 4 | REG_DWORD |
| 7 | REG_MULTI_SZ — 값은 문자열 배열 |
| 11 | REG_QWORD |
| -1 | 알 수 없음 |

`REG_EXPAND_SZ` 는 **확장하지 않은 원문**을 저장한다 (`DoNotExpandEnvironmentNames`).
분석 단계에서 확장 여부를 결정할 수 있도록 하기 위함이다.

`Keys[]` 의 길이는 카탈로그 정의에 달려 있다. `enumerateSubKeys: true` 로 선언된 키는
**하위 키 하나가 각각 별도 `Keys[]` 항목**이 된다 (`software.inventory` 의 Uninstall 키가
그 예로, 항목마다 `Path` 가 `...\Uninstall\<프로그램 키>` 형태가 된다).

---

## 4. `*-WMI.json`

```json
[
  {
    "Name": "WMIComputerSystem",
    "@timestamp": "2026-12-08T14:47:44",
    "WQL": "SELECT * FROM Win32_ComputerSystem",
    "Data": { "wmi_tmp_key": [ { "Caption": "USER", "Domain": "WORKGROUP" } ] }
  }
]
```

- `wmi_tmp_key` 는 **속성 백**(property bag) 배열. CIM 속성을 그대로 평탄화한다.
- 중첩 객체·컬렉션은 문자열 또는 문자열 배열로 변환된다.
- 쿼리가 실패해도 파일은 생성된다(빈 배열). 실패 이유는 `manifest/collection.json` 의
  아티팩트 `error` 와 로그에 남는다.

> **Win32_Product 는 의도적으로 사용하지 않는다.** 이 클래스를 쿼리하면 Windows Installer가
> 설치된 모든 패키지를 재평가해 수 분이 걸리고 부작용이 있다.
> 설치 소프트웨어는 `registry` 방식의 Uninstall 키에서 읽는다.

---

## 5. `manifest/files.csv`

UTF-8(BOM 없음), CRLF, 첫 줄 헤더. **수집 중 즉시 flush** 된다.

| 열 | 설명 |
|---|---|
| `artifact` | 아티팩트 id |
| `status` | `collected` \| `skipped` \| `failed` |
| `bytes` | 저장된 사본의 크기 |
| `hash_algorithm` | `SHA256`(기본) \| `SHA1` \| `MD5` |
| `hash` | 위 알고리즘의 16진 소문자 다이제스트 |
| `local_path` | **세션 루트 기준** 저장 경로. `/` 구분자 |
| `source_path` | 원본 경로. RAW 수집이면 `\\.\C:` 같은 장치 경로 |
| `relative_path` | 볼륨 루트 기준 원본 상대경로 (file 아티팩트), 또는 동일 경로 |
| `created_utc` / `modified_utc` / `accessed_utc` | 원본 타임스탬프 (ISO-8601, UTC) |
| `attributes` | `System.IO.FileAttributes` 문자열 |
| `note` | `via-shadow-copy`, `generated`, `raw-capture`, 실패 이유 등 |

`local_path` 가 없으면(구버전 수집물) `relative_path` 를 세션 루트에 붙여 해석한다.

**해시의 의미:** 저장된 사본에 대한 다이제스트다. 복사 중 계산하므로 원본과 사본을
동시에 읽지 않는다. 원본이 수집 중 변경되면 사본 해시가 원본의 어느 시점과도 다를 수 있으며,
이는 `modified_utc` 와 로그 시각으로 판단한다.

---

## 6. `manifest/collection.json`

```json
{
  "schemaVersion": "1.0",
  "tool": { "name": "POMACE", "version": "0.1.0" },
  "session": {
    "name": "WORKSTATION01_260101_120000",
    "startedAt": "2026-01-01T12:00:00.1234567+09:00",
    "finishedAt": "2026-01-01T12:10:04.9876543+09:00",
    "durationSec": 604.9,
    "hostName": "WORKSTATION01"
  },
  "options": { "profile": "full", "hashAlgorithm": "SHA256", "dryRun": false, "useVss": true },
  "environment": {
    "powershell": "5.1.26100.10068",
    "elevated": true,
    "osCaption": "Microsoft Windows 11 Pro",
    "osBuild": "26100",
    "oemCodePage": 949,
    "timeZone": "Korea Standard Time",
    "utcOffset": "09:00:00"
  },
  "summary": {
    "artifactsRun": 54, "artifactsOk": 52, "artifactsFailed": 2,
    "filesCollected": 3242, "filesSkipped": 18, "filesFailed": 3,
    "bytesCollected": 3133018112,
    "bytesCollectedHuman": "2.92 GB",
    "hashAlgorithm": "SHA256"
  },
  "integrity": {
    "perFileManifest": "manifest/files.csv",
    "hashAlgorithm": "SHA256",
    "notes": "Each file row carries its own digest. Hash the archive itself after acquisition."
  },
  "artifacts": [
    {
      "ArtifactId": "ntfs.mft",
      "Category": "NTFS",
      "Status": "ok",
      "Collected": 1, "Skipped": 0, "Failed": 0,
      "Bytes": 982777856,
      "DurationMs": 41230,
      "Error": null
    }
  ],
  "warnings": [
    "Not running elevated: raw NTFS artifacts, VSS and several hives will fail or be skipped."
  ]
}
```

`artifacts[]` 의 `Status` 는 8장(아키텍처 문서) 표를 따른다.
`environment` 는 **비교 가능성**을 위해 남긴다. 빌드·코드페이지·표준시간대가 다르면
같은 항목이라도 결과가 달라진다.

---

## 7. `logs/collection.log` (JSONL)

한 줄에 JSON 객체 하나. CIDER와 같은 키 구조에 선택 필드가 붙는다.

```json
{"@timestamp":"2026-12-04 18:38:58.913197","type":"[INFO]","msg":"POMACE 0.1.0 starting (profile=full, artifacts=54)"}
{"@timestamp":"2026-12-04 18:39:01.104233","type":"[INFO]","msg":"Execute Command: systeminfo.exe","artifact":"cmd.systeminfo","event":"command"}
{"@timestamp":"2026-12-04 18:39:02.551900","type":"[WARNING]","msg":"  failed Windows/System32/wbem/Repository/OBJECTS.DATA (access denied)","artifact":"wmirepository","path":"Windows/System32/wbem/Repository/OBJECTS.DATA"}
```

| 필드 | 설명 |
|---|---|
| `@timestamp` | `YYYY-MM-DD HH:mm:ss.ffffff` (로컬) |
| `type` | `[DEBUG]` \| `[INFO]` \| `[WARNING]` \| `[ERROR]` |
| `msg` | 사람이 읽는 메시지 |
| `event` | (선택) `session`, `artifact-start`, `command`, `tool`, `archive`, `dry-run`, `no-match` |
| `artifact` | (선택) 아티팩트 id |
| `path` | (선택) 문제가 된 경로 |
| `error` | (선택) 오류 문자열 |

CIDER 원본은 `type` 이 `"[INFO] "` 처럼 **뒤에 공백이 붙은 경우와 아닌 경우가 섞여** 있었다.
POMACE는 항상 공백 없이 쓴다. 기존 소비자가 `-like '*INFO*'` 로 비교한다면 문제없지만,
`-eq '[INFO] '` 로 비교한다면 정규화가 필요하다.

---

## 8. CIDER 출력과의 차이 (의도적)

| 항목 | CIDER | POMACE | 이유 |
|---|---|---|---|
| JSON 문자열 인코딩 | `\uXXXX` ASCII 이스케이프 | **raw UTF-8** | 두 방식 모두 유효한 JSON. 사람이 읽기 쉬움 |
| `.command` `Data` | `cmd_tmp_key` 만 | + `cmd_exit_code`, `cmd_duration_ms`, `cmd_stderr` | "빈 출력"과 "실패"를 구분 |
| 해시 | MD5 | **SHA-256 기본** (`-HashAlgorithm MD5` 로 변경 가능) | 충돌 저항성 |
| 로그 루트 사본 | `cider_log.json` | 동일하게 생성 | 호환 |
| `Volatile/TASKS` | 작업별 파일만 | + `_schtasks_raw.command` | 로캘 파싱 실패 대비 |
| 설치 SW | `Win32_Product` | Uninstall 레지스트리 | 부작용 제거 |
| `NonVolatile` 범위 | 모든 드라이브 RAW 스캔 | 카탈로그가 지정한 경로만 | 예측 가능성·속도 |
| 프로세스 핸들 | `PROC_HANDLE_LIST` | 미구현 | 관리 API 부재 (P/Invoke 로 구현 가능) |

`NonVolatile` 의 마지막 항목은 **가장 큰 차이**다. CIDER는 TSK로 볼륨을 직접 스캔해
카테고리에 맞는 **모든** 파일을 잘라내는 반면, POMACE는 카탈로그의 경로 템플릿만 본다.
즉 카탈로그에 없는 위치는 수집되지 않는다. 커버리지를 늘리려면 `artifacts.json` 에
경로를 추가하는 것이 정공법이다 (코드 수정 불필요).

---

## 9. 검증

```powershell
.\src\pomace.ps1 -Action verify -Input .\WORKSTATION01_260101_120000
.\src\pomace.ps1 -Action verify -Input .\WORKSTATION01_260101_120000 -SkipHash   # 크기만
```

검사 항목: 파일 존재, 크기 일치, 해시 일치, 매니페스트에 없는 파일(orphan), 로그 파싱.
종료 코드: `0` 정상, `1` 불일치 발견, `2` 매니페스트 없음(상용 도구 수집물 등).
