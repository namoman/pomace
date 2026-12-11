# bin — 동봉 도구 + 외부 도구 자리

두 종류가 섞여 있습니다.

- **동봉(커밋됨)** — `7z.exe`, `7z.dll`: 아카이브 AES-256 암호화(`-Encrypt`)에 사용.
  GNU LGPL, 원문은 `licenses/7-Zip-License.txt`. 동봉 버전 26.01 (x64).
- **운영자 준비(`.gitignore` 대상)** — 아래 선택적 도구들. 저장소에 커밋하지 않습니다.

```
bin\
├─ 7z.exe, 7z.dll           동봉. 아카이브 암호화 (-Encrypt)
├─ hollows_hunter64.exe     운영자 준비. 메모리 인젝션 스캔 (tool.hollows-hunter)
└─ autorunsc64.exe          운영자 준비. 자동 시작 항목 CSV (tool.autoruns)
```

## 준비

```powershell
# 무엇이 없는지 확인
.\tools\Get-PomaceDependencies.ps1

# HollowsHunter 자동 내려받기 (BSD-2-Clause, 재배포 가능)
.\tools\Get-PomaceDependencies.ps1 -Download
```

`autorunsc64.exe` 는 자동으로 받지 않습니다. Microsoft Sysinternals는 **무료지만
오픈소스가 아니고 재배포에 제약**이 있어, 운영자가 직접 취득하고 라이선스를 확인해야 합니다.

## 해시 기록

도구를 배치한 뒤 해시를 케이스 노트에 남기십시오. 분석 결과의 재현성에 필요합니다.

```powershell
Get-ChildItem .\bin\*.exe | ForEach-Object {
    $h = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
    '{0}  {1}' -f $h, $_.Name
}
```

## 라이선스 요약

| 파일 | 라이선스 | 재배포 |
|---|---|---|
| `hollows_hunter64.exe` | BSD-2-Clause / MIT (PE-sieve) | 가능 (저작권 고지 유지) |
| `autorunsc64.exe` | Microsoft 무료 소프트웨어 | **불가** |
| `7z.exe`, `7z.dll` (동봉됨) | GNU LGPL (`bin/licenses/7-Zip-License.txt`) | 동봉 배포 |

7-Zip을 제외한 위 도구들이 없어도 POMACE는 정상 동작합니다. 해당 아티팩트가 `skipped` 로
기록되고 이유와 다운로드 주소가 매니페스트 경고에 남습니다. 반대로 동봉 7-Zip을 지우면
`-Encrypt` 만 사용할 수 없고 나머지 수집 기능은 그대로 동작합니다.
