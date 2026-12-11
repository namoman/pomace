# POMACE

**PowerShell Open Multi-artifact Acquisition & Collection Engine**

> Press an apple for cider and what is left behind is the *pomace*. This is a collector
> for the evidence left behind once the commercial tool is taken out of the loop.

POMACE rebuilds the collection folder that commercial forensic collectors produce
(`WORKSTATION01_260101_120000` and friends) using **nothing but an open-source PowerShell script**.
It runs on a stock Windows 10/11 host — no Python, no Pester, no agent install.

```
Volatile\      live state at acquisition time (commands, processes, WMI, tasks, memory scan)
NonVolatile\   on-disk traces (RAW NTFS, registry, event logs, browsers, prefetch ...)
manifest\      per-file digests, per-artifact results, host facts
```

[한국어 README](README.md) · [Architecture](manual/ARCHITECTURE.md) · [Output format](manual/OUTPUT-FORMAT.md) · [Operations](manual/OPERATIONS.md)

---

## Why

Most artifacts a commercial collector grabs are replaceable by open-source tooling —
Velociraptor, DFIR ORC, CyLR, KAPE, the Zimmerman toolset. What has been missing is
**one runner that produces one folder in one shape**. Every existing option emits a
different layout, so the analysis team rewrites post-processing for each deployment.

POMACE does three things:

1. **Artifacts are data, not code.** 57 artifacts declared in `src/catalog/artifacts.json`;
   the engine only executes the declarations. Adding an artifact is adding a JSON object.
2. **The output layout matches the commercial tool**, so existing parsers, procedures and
   training material keep working.
3. **Integrity is the default** — streaming SHA-256 per file, a JSONL run log, and a
   built-in verifier (`-Action verify`).

---

## Quick start

```powershell
.\src\pomace.ps1 -Action validate                      # catalog self-check
.\src\pomace.ps1 -Action list-profiles                 # available profiles
.\src\pomace.ps1 -Action list-artifacts                # what gets collected
.\src\pomace.ps1 -Action collect -Profile full -DryRun # plan only, writes nothing
.\src\pomace.ps1 -Action collect -Profile full -Output D:\ir -Compress
.\src\pomace.ps1 -Action verify -Input .\WORKSTATION01_260101_120000
.\src\pomace.ps1 -Action inspect -Input .\WORKSTATION01_260101_120000
```

If the execution policy blocks you:

```powershell
powershell -ExecutionPolicy Bypass -File .\src\pomace.ps1 -Action collect -Profile full
```

### Profiles

| Profile | Artifacts | Use |
|---|---|---|
| `full` | 55 | Parity with the commercial collector |
| `triage` | 29 | Execution traces, persistence, network, user activity |
| `volatile` | 26 | Live response only; minutes, no bulk copying |
| `ntfs` | 2 | RAW `$MFT` / `$LogFile` only |
| `minimal` | 11 | Smoke test / low bandwidth |

---

## Features

| Feature | Detail |
|---|---|
| **Nothing to install** | Windows PowerShell 5.1 + .NET Framework, both in-box |
| **Locked files** | Opened with `FILE_SHARE_READ\|WRITE\|DELETE`, so live hives, EVTX and ESE databases are captured without VSS |
| **Long paths** | `\\?\` handling implemented directly; >260 character profile paths work |
| **Encoding detection** | Console output captured as **bytes**, then strict BOM → OEM code page → UTF-8. The `euc_kr` decode crash that cost the reference tool two `netsh` artifacts cannot happen |
| **RAW NTFS** | Boot sector → `$MFT` runlist parsing to read `$MFT` and `$LogFile` (needs elevation) |
| **Failure isolation** | One artifact failing never aborts the run; the reason lands in the manifest |
| **Crash resilience** | The per-file manifest is flushed per row, so an interrupted run still proves what was captured |
| **HollowsHunter** | Runs the BSD-2-Clause memory scanner as a first-class artifact (binary never bundled) |
| **Verifier built in** | `-Action verify` checks presence, size, digest and manifest orphans |

---

## Status

**v0.1.0 — working draft.** Catalog, engine, manifest and verifier are implemented and the
unprivileged paths are covered by an automated suite. Gaps are stated, not hidden:

| Area | Status |
|---|---|
| Catalog / profiles / CLI | Implemented, tested |
| File, command, task, registry, WMI collectors | Implemented, tested |
| Manifest, hashing, ZIP packaging | Implemented, tested |
| RAW NTFS parser | Implemented, parser unit-tested; **real-volume E2E needs manual verification** |
| VSS snapshots | Implemented; **needs manual verification in an elevated session** |
| Process handle enumeration | Not implemented |
| Memory dumping | Out of scope (use WinPmem) |
| Artifact parsing / analysis | Out of scope (use Hayabusa, PECmd, MFTECmd ...) |

---

## Development

```powershell
powershell -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1   # full suite, no Pester needed
.\tests\Run-Tests.ps1 -SkipIntegration                            # unit tests only
.\tests\Run-Tests.ps1 -Filter '*runlist*'                         # by test name
.\tests\Run-Tests.ps1 -File Ntfs                                  # by test file
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for conventions and the PR checklist.

---

## License

**Apache-2.0** — [LICENSE](LICENSE), [NOTICE](NOTICE).

Only **7-Zip (LGPL)** is bundled (`bin/7z.exe`, `bin/7z.dll`, license text in
`bin/licenses/7-Zip-License.txt`). No other third-party binary is bundled or
redistributed. HollowsHunter (BSD-2-Clause) and Sysinternals `autorunsc` (free, not open
source) must be obtained by the operator, under their own terms.

> **Legal notice.** This tool copies personal and business data from machines you may not
> own. Obtain documented consent, complete your organisation's security review, and check
> applicable privacy and wiretap law before use. Read
> [manual/THREAT-MODEL.md](manual/THREAT-MODEL.md) first.

> **Trademarks.** Product names referenced here (CIDER and others) are trademarks of their
> respective owners. POMACE is not affiliated with, endorsed by, or sponsored by them; it
> only follows the publicly observable shape of their output.
