#Requires -Version 5.1
# schtasks parsing. The LIST output is localised, so both a Korean and an English sample
# are covered, plus the failure shapes.

Test-Case 'Korean verbose output is split into one task per block' {
    $text = @'
폴더: \Microsoft\Windows\Defrag
호스트 이름:                             USER
작업 이름:                               \Microsoft\Windows\Defrag\ScheduledDefrag
다음 실행 시간:                          N/A
상태:                                    준비
로그온 모드:                             대화형/백그라운드
마지막 실행 시간:                        2026-11-28 오후 12:19:32
마지막 결과:                             0
만든 이:                                 Microsoft Corporation
실행할 작업:                             %windir%\system32\defrag.exe -c -h -o -$

폴더: \GoogleSystem\GoogleUpdater
호스트 이름:                             USER
작업 이름:                               \GoogleSystem\GoogleUpdater\GoogleUpdaterTaskSystem
다음 실행 시간:                          N/A
상태:                                    사용 안 함
실행할 작업:                             "C:\Program Files\Google\GoogleUpdater.exe" --task

'@
    $tasks = @(ConvertFrom-PomaceSchtasksOutput -Text $text)
    Assert-Equal 2 $tasks.Count
    Assert-Equal 'task_Microsoft_Windows_Defrag_ScheduledDefrag' $tasks[0].Name
    Assert-Equal '\Microsoft\Windows\Defrag\ScheduledDefrag' $tasks[0].TaskPath
    Assert-Equal 'task_GoogleSystem_GoogleUpdater_GoogleUpdaterTaskSystem' $tasks[1].Name
}

Test-Case 'the parsed fields keep their original values' {
    $text = @'
폴더: \Test
작업 이름:                               \Test\One
상태:                                    준비
실행할 작업:                             C:\x.exe -a -b

'@
    $tasks = @(ConvertFrom-PomaceSchtasksOutput -Text $text)
    Assert-Equal 1 $tasks.Count
    Assert-Equal 'C:\x.exe -a -b' $tasks[0].Fields['실행할 작업']
    Assert-Equal '\Test\One' $tasks[0].Fields['작업 이름']
}

Test-Case 'English verbose output is parsed the same way' {
    $text = @'
Folder: \Microsoft\Windows\UpdateOrchestrator
HostName:                             USER
TaskName:                             \Microsoft\Windows\UpdateOrchestrator\Schedule Scan
Next Run Time:                        N/A
Status:                               Ready
Task To Run:                          %systemroot%\system32\usoclient.exe StartScan

'@
    $tasks = @(ConvertFrom-PomaceSchtasksOutput -Text $text)
    Assert-Equal 1 $tasks.Count
    Assert-Equal 'task_Microsoft_Windows_UpdateOrchestrator_Schedule_Scan' $tasks[0].Name
    Assert-Equal '%systemroot%\system32\usoclient.exe StartScan' $tasks[0].Fields['Task To Run']
}

Test-Case 'the folder line alone is not treated as a task' {
    $text = @'
Folder: \Microsoft\Windows
HostName:                             USER

'@
    $tasks = @(ConvertFrom-PomaceSchtasksOutput -Text $text)
    Assert-Equal 0 $tasks.Count
}

Test-Case 'empty and whitespace-only input produce no tasks' {
    Assert-Equal 0 @(ConvertFrom-PomaceSchtasksOutput -Text '').Count
    Assert-Equal 0 @(ConvertFrom-PomaceSchtasksOutput -Text "`r`n   `r`n").Count
}

Test-Case 'task names are made filesystem safe' {
    $text = @'
Folder: \Microsoft\Windows\FileHistory
TaskName:                             \Microsoft\Windows\FileHistory\File History (maintenance mode)
Status:                               Ready

'@
    $tasks = @(ConvertFrom-PomaceSchtasksOutput -Text $text)
    Assert-Equal 1 $tasks.Count
    $name = $tasks[0].Name
    foreach ($invalid in [System.IO.Path]::GetInvalidFileNameChars()) {
        Assert-False ($name.Contains([string]$invalid)) ('illegal character in generated name: ' + $name)
    }
}

Test-Case 'values containing colons are not truncated' {
    $text = @'
Folder: \Test
TaskName:                             \Test\Timed
Start Time:                           12:34:56
Status:                               Ready

'@
    $tasks = @(ConvertFrom-PomaceSchtasksOutput -Text $text)
    Assert-Equal 1 $tasks.Count
    Assert-Equal '12:34:56' $tasks[0].Fields['Start Time']
}
