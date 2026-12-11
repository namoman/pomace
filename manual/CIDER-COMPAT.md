# CIDER 대응표

> 기준 수집물: CIDER Collector V2 (ALL) 24H2 출력 구조
> 카탈로그: `src/catalog/artifacts.json` v1.0.0 (57 아티팩트)

수준 표기는 원 문서와 동일하다.

| 표기 | 의미 |
|---|---|
| ● | 완전 대체 — 동등하거나 더 나은 결과 |
| ◐ | 부분 대체 — 수집은 되지만 커버리지·형식에 차이 |
| ○ | 대체 어려움 — 전용 포맷/상용 파서 필요 |

---

## 1. 휘발성 영역

| CIDER 항목 | POMACE 아티팩트 | 수집 방식 | 수준 | 비고 |
|---|---|---|---|---|
| COMMAND (systeminfo, netstat, tasklist, sc query, arp, route, ipconfig, doskey) | `cmd.systeminfo` `cmd.netstat-ano` `cmd.netstat-route` `cmd.tasklist` `cmd.sc-query` `cmd.arp-cache` `cmd.ipconfig` `cmd.doskey` | `command` | ● | 인코딩 자동 판별로 `netsh` 실패 재현 안 됨 |
| NETWORK (ipconfig /all, /displaydns, getmac) | `cmd.ipconfig` `cmd.ipconfig-dns` `cmd.getmac` | `command` | ● | DNS 캐시는 수백 KB~수 MB |
| PROCESS (tasklist -V) | `cmd.tasklist` | `command` | ● | |
| PROCESS (tasklist -m / -svc) | `cmd.tasklist-modules` `cmd.tasklist-services` | `command` | ◐ | CIDER 출력 파일명 미확인 → `renamed` 표기 |
| AUTORUNS (CSV) | `autoruns.runkeys` `autoruns.services` `tool.autoruns` | `registry` `command` `tool` | ● | `tool.autoruns` 는 Sysinternals `autorunsc` 필요(무료·비OSS, 기본 비활성) |
| TASKS (휘발성) | `tasks.schtasks` | `tasks` | ● | + `_schtasks_raw.command` 원본 보존 |
| HollowsHunter | `tool.hollows-hunter` | `tool` | ● | BSD-2-Clause, 바이너리 미동봉 |
| WMI 인벤토리 | `wmi.inventory` | `wmi` | ● | 14종 WQL. `Win32_Product` 제외(4장) |
| FIREWALL | `firewall.policy` `firewall.monitor` | `command` | ● | |
| VSS 목록 | `vss.shadows` | `command` | ● | 권한 필요 |
| AD 개체 | `ad.objects` | `command` | ◐ | `csvde` 사용. 도메인 조인 환경에서만 의미, 기본 비활성 |
| nbtstat / net session | `cmd.nbtstat` `cmd.net-session` | `command` | ● | |
| *(POMACE 추가)* 설치 소프트웨어 | `software.inventory` | `registry` | — | CIDER에 없음. `Win32_Product` 대신 Uninstall 키 사용 |

---

## 2. 비휘발성 — 파일 시스템·실행 흔적

| CIDER 항목 | POMACE 아티팩트 | 수집 방식 | 수준 | 비고 |
|---|---|---|---|---|
| NTFS (`$MFT`, `$LogFile`) | `ntfs.mft` `ntfs.logfile` | `ntfs` | ● | 자체 RAW 파서. **관리자 권한 필수** |
| PREFETCH | `prefetch` | `file` | ● | MAM 압축 해제는 PECmd |
| SRUM | `srum` | `file` | ● | 파싱은 SrumECmd |
| AMCACHE | `amcache` | `file` | ◐ | 원 문서와 동일 수준 (파싱은 AmcacheParser) |
| SETUPAPI | `setupapi` | `file` | ● | |
| BITS | `bits` | `file` | ◐ | `qmgr.db` 파서 부재 — 원 문서와 동일 |
| ETL | `etl` | `file` | ○ | 해석 도구 제한 — 원 문서와 동일 |
| THUMBNAIL | `thumbnail-cache` | `file` | ◐ | 분석은 ThumbCacheViewer |
| WER | `wer` | `file` | ● | |
| STARTUP | `startup-info` | `file` | ● | |
| RECYCLEBIN (D:) | `recyclebin` | `file` | ● | 파싱은 RBCmd |
| *(POMACE 추가)* | `panther-setup` `logfiles` | `file` | — | 설치·서비스 로그. CIDER에 없음 |

---

## 3. 비휘발성 — 사용자 행위

| CIDER 항목 | POMACE 아티팩트 | 수집 방식 | 수준 | 비고 |
|---|---|---|---|---|
| BROWSER (Chrome/Edge) | `browser.chromium` | `file` | ● | `include` 로 History/Login Data/Cookies/WebCache 등만 |
| *(POMACE 확장)* Firefox | `browser.firefox` | `file` | ● | 원 문서에 없던 항목 |
| JUMPLIST | `jumplist` | `file` | ● | JLECmd |
| LNK | `lnk` | `file` | ● | LECmd |
| MRU | `mru` | `file` | ● | RECmd / RegRipper |
| POWERSHELL (PSReadLine) | `powershell.history` | `file` | ● | |
| NOTIFICATIONS | `notifications` | `file` | ○ | `wpndatabase.db` 파서 드묾 — 원 문서와 동일 |
| TIMELINE | `timeline` | `file` | ○ | 원 문서와 동일 |
| RDP | `rdp-artifacts` | `file` | ◐ | 비트맵 캐시 재구성은 RDPCacheStitcher |

---

## 4. 비휘발성 — 시스템·보안

| CIDER 항목 | POMACE 아티팩트 | 수집 방식 | 수준 | 비고 |
|---|---|---|---|---|
| REGISTRY (SYSTEM/SOFTWARE/SAM/SECURITY/NTUSER/UsrClass) | `registry.system-hives` `registry.user-hives` | `file` | ● | `.LOG1/.LOG2` 동반. 공유 읽기로 라이브 캡처 |
| WINEVT (403종) | `winevt.logs` | `file` | ● | `winevt\Logs` 전체 재귀 |
| TASKS (XML) | `scheduled-task-files` | `file` | ● | `System32\Tasks` 원본 XML |
| ANTIVIRUS (V3 DB, Defender 로그) | `antivirus` | `file` | ◐ | V3 포맷은 여전히 불투명 — 원 문서와 동일 |
| WMI Repository | `wmirepository` | `file` | ◐ | 라이브 사본은 비일관 가능. VSS 권장 |
| ETC (hosts, services) | `etc-hosts` | `file` | ● | |
| *(POMACE 추가)* USB 흔적 | `usb-forensics` | `file` | — | SetupAPI + WMI RtBackup |

---

## 5. 원 문서 6장 — "CIDER에 없지만 오픈소스로 보완할 것"

원 문서가 제안한 도구 중 **POMACE가 직접 실행하는 것**과 **분석 단계에 남기는 것**을 구분한다.

| 영역 | 원 문서 도구 | POMACE에서 |
|---|---|---|
| 프로세스 인젝션 스캔 | HollowsHunter | **직접 실행** (`tool.hollows-hunter`) |
| 수집(1회성) | DFIR ORC, CyLR, IRTriage | **POMACE가 그 역할을 대체** |
| 수집(상시) | Velociraptor, GRR | 범위 밖 (서버 기반 상시 수집) |
| 메모리 | Volatility 3, WinPmem | 범위 밖 — 별도 실행 권장 |
| 타임라인 | plaso, Timesketch | 범위 밖 — `files.csv` + 수집물을 입력으로 |
| 이벤트 헌팅 | Hayabusa, Chainsaw, Sigma | 범위 밖 — `winevt.logs` 를 입력으로 |
| 종합 디스크 | Autopsy + TSK | 범위 밖 — `ntfs.mft` 를 입력으로 |
| 레지스트리 | RegRipper | 범위 밖 — 하이브를 입력으로 |
| 삭제 복원 | bulk_extractor, PhotoRec | 범위 밖 |
| 파싱 | PECmd, SrumECmd, JLECmd, LECmd, MFTECmd, AmcacheParser, RECmd, RBCmd | 범위 밖 — 원본을 그대로 제공 |

설계 판단: **수집과 분석을 섞지 않는다.** 분석 도구를 수집기 안에 넣으면 의존성·라이선스·버전이
수집 단말로 전파된다. POMACE는 원본을 표준 위치에 놓고, 분석은 검증된 전문 도구에 맡긴다.

---

## 6. 원 문서 8-1 "권장 조합"의 자동화

원 문서가 제안한 1회성 수집 조합:

```
DFIR ORC  (또는 CyLR)
 + autorunsc.exe (Sysinternals)
 + hollows_hunter.exe
 + wevtutil epl (이벤트 로그)
 + reg save (하이브)
```

POMACE 등가물:

```powershell
# 0) 외부 도구 준비 (선택)
#    bin\hollows_hunter64.exe, bin\autorunsc64.exe
.\src\pomace.ps1 -Action collect -Profile full -ToolsPath .\bin -Compress

# 이벤트 로그: winevt\Logs 를 공유 읽기로 직접 복사 (wevtutil epl 불필요)
# 하이브    : 공유 읽기로 직접 복사 (reg save 불필요, .LOG1/.LOG2 동반 보존)
# DFIR ORC  : 파일 아티팩트 29종이 그 역할
```

`autorunsc` 를 쓰려면 프로파일에서 활성화한다 (기본 `false` — 재배포 제약 때문에 배포본에 넣지 않음):

```powershell
.\src\pomace.ps1 -Action collect -Profile full -Include tool.autoruns,TASKS,AUTORUNS
```

---

## 7. 대체가 어려운 항목 (원 문서 9장)

| 항목 | 원 문서 판단 | POMACE 처리 |
|---|---|---|
| V3(AhnLab) 로그 DB | 암호화된 전용 포맷 | `antivirus` 로 **수집만** 한다. 파싱은 EPP 콘솔 조회 |
| BITS `qmgr.db` 상세 | ESE 구조, 공개 파서 부족 | `bits` 로 수집. 대안 `bitsadmin /list /allusers` |
| ETL (SleepStudy) | 해석 도구 제한 | `etl` 로 수집. WPA 로 열람 |
| NOTIFICATIONS / TIMELINE DB | 스키마 비공개 | `notifications` `timeline` 으로 수집 |
| WMI 리포지토리 | 파싱 난이도 높음 | `wmirepository` 로 수집. 문자열 검색 수준 |
| **정규화된 단일 JSON 출력** | 도구별 출력 형식 상이 → 후처리 필요 | **해결됨.** `files.csv`(전 파일) + `.command`/`-registry.json`/`-WMI.json`(표준 봉투) |

마지막 항목이 원 문서가 지적한 핵심 페인 포인트다. POMACE의 존재 이유이기도 하다.

---

## 8. 의도적으로 다르게 한 것

| 항목 | CIDER | POMACE | 이유 |
|---|---|---|---|
| 볼륨 스캔 범위 | TSK로 볼륨 전체를 훑어 카테고리별 파일 추출 | 카탈로그 경로 템플릿만 | 예측 가능성, 소요 시간, 대상 부하 |
| 설치 SW | `Win32_Product` 조회 | Uninstall 레지스트리 읽기 | `Win32_Product` 는 MSI 전체 재평가를 유발 |
| 출력 인코딩 | 엄격 `euc_kr` 디코딩 | 바이트 캡처 후 다단계 판별 | 실제로 2개 명령이 이 때문에 유실됨 |
| 해시 | MD5 | SHA-256 기본 | 충돌 저항성 (`-HashAlgorithm MD5` 로 호환) |
| 예약작업 | 작업별 파일만 | + 원본 raw | 로캘 파싱 실패 대비 |
| 프로세스 핸들 | `PROC_HANDLE_LIST` | 미구현 | 관리 API 는 없으나 P/Invoke 로 구현 가능 — 미착수 |

**볼륨 스캔 범위 차이는 커버리지 차이로 직결된다.** 상용 도구가 "카테고리에 해당하는 모든 파일"을
찾는 반면 POMACE는 "카탈로그에 적힌 위치"만 본다. 실무에서 문제가 되면 해당 경로를
`artifacts.json` 에 추가하는 것이 정답이며, 코드 변경은 필요 없다.

---

## 9. 미구현 / 남은 과제

| 항목 | 상태 | 대안 |
|---|---|---|
| 프로세스 핸들 열거 | 미구현 — P/Invoke 로 구현 가능 | `handle.exe`(Sysinternals), System Informer |
| `$UsnJrnl:$J` | 미구현 | `fsutil usn readjournal`, Velociraptor |
| 메모리 덤프 | 범위 밖 | WinPmem, `avml` (Linux) |
| `$Secure`, `$Extend` 하위 | 미구현 | TSK `fls`/`icat` |
| NTFS 압축·암호화 파일 | 원본 바이트 그대로 복사 (해제 안 함) | 분석 단계에서 처리 |
| RAW E2E 자동 테스트 | 관리자 권한 필요로 미포함 | 수동 검증 절차는 [OPERATIONS.md](OPERATIONS.md#5-검증-절차) |

---

## 10. 참고 — 아티팩트 ID 전체 목록

```powershell
.\src\pomace.ps1 -Action list-artifacts
```

| 영역 | ID |
|---|---|
| NTFS | `ntfs.mft` `ntfs.logfile` |
| 레지스트리 | `registry.system-hives` `registry.user-hives` `autoruns.runkeys` |
| 이벤트 | `winevt.logs` |
| 실행 흔적 | `prefetch` `srum` `amcache` `lnk` `mru` `jumplist` `powershell.history` `startup-info` `usb-forensics` |
| 사용자 행위 | `browser.chromium` `browser.firefox` `notifications` `timeline` `recyclebin` `rdp-artifacts` |
| 시스템 | `setupapi` `bits` `etl` `thumbnail-cache` `wer` `scheduled-task-files` `wmirepository` `etc-hosts` `antivirus` `panther-setup` `logfiles` |
| 휘발성 | `cmd.*`(14) `tasks.schtasks` `autoruns.services` `firewall.policy` `firewall.monitor` `vss.shadows` `ad.objects` `wmi.inventory` `software.inventory` `process.module-inventory` |
| 외부 도구 | `tool.hollows-hunter` `tool.autoruns` |
