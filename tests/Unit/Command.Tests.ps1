#Requires -Version 5.1
# Native command plumbing: argument quoting and output decoding. Decoding is a genuine
# regression guard: CIDER aborted two netsh commands on the reference host because it
# decoded the console stream as strict euc_kr.

Test-Case 'no arguments produces an empty string' {
    Assert-Equal '' (ConvertTo-PomaceArgumentString -Arguments @())
}

Test-Case 'simple arguments are passed through unquoted' {
    Assert-Equal '-a /all query' (ConvertTo-PomaceArgumentString -Arguments @('-a', '/all', 'query'))
}

Test-Case 'arguments with spaces are quoted' {
    Assert-Equal '"a b"' (ConvertTo-PomaceArgumentString -Arguments @('a b'))
}

Test-Case 'empty argument becomes an empty quoted pair' {
    Assert-Equal '""' (ConvertTo-PomaceArgumentString -Arguments @(''))
}

Test-Case 'embedded quotes are escaped with a backslash' {
    Assert-Equal '"say \"hi\""' (ConvertTo-PomaceArgumentString -Arguments @('say "hi"'))
}

Test-Case 'trailing backslash before the closing quote is doubled' {
    # CreateProcess would otherwise treat \" as an escaped quote.
    $result = ConvertTo-PomaceArgumentString -Arguments @('C:\a b\')
    Assert-Equal '"C:\a b\\"' $result
}

Test-Case 'a path with spaces but no trailing slash keeps one backslash' {
    Assert-Equal '"C:\Program Files\x.exe"' (ConvertTo-PomaceArgumentString -Arguments @('C:\Program Files\x.exe'))
}

Test-Case 'UTF-8 output round-trips' {
    $text = 'Chrome 실행 중'
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
    Assert-Equal $text (ConvertFrom-PomaceBytes -Bytes $bytes -CandidateCodePages @(65001))
}

Test-Case 'UTF-8 BOM is stripped' {
    $bytes = [byte[]](0xEF, 0xBB, 0xBF) + [System.Text.Encoding]::UTF8.GetBytes('hello')
    Assert-Equal 'hello' (ConvertFrom-PomaceBytes -Bytes $bytes -CandidateCodePages @(65001))
}

Test-Case 'UTF-16 LE BOM is honoured' {
    $bytes = [byte[]](0xFF, 0xFE) + [System.Text.Encoding]::Unicode.GetBytes('hello')
    Assert-Equal 'hello' (ConvertFrom-PomaceBytes -Bytes $bytes -CandidateCodePages @(65001))
}

Test-Case 'legacy code page output decodes when UTF-8 is tried first' {
    # 0xB0 0xA1 is U+AC00 in code page 949 and invalid UTF-8, so strict UTF-8 must fail
    # over to 949 instead of producing replacement characters.
    $bytes = [byte[]](0xB0, 0xA1)
    $decoded = ConvertFrom-PomaceBytes -Bytes $bytes -CandidateCodePages @(65001, 949)
    Assert-Equal 1 $decoded.Length
    Assert-Equal ([char]0xAC00) ([char]$decoded[0])
}

Test-Case 'undecodable bytes fall back to a lossy decode instead of throwing' {
    # 0x81 0x00 is not valid in 949; the function must still return something.
    $bytes = [byte[]](0x81, 0x00, 0x41)
    $decoded = ConvertFrom-PomaceBytes -Bytes $bytes -CandidateCodePages @(949)
    Assert-NotNull $decoded
}

Test-Case 'empty input decodes to an empty string' {
    Assert-Equal '' (ConvertFrom-PomaceBytes -Bytes (New-Object byte[] 0))
}

Test-Case 'a real command produces stdout, an exit code and a duration' {
    $result = Invoke-PomaceNative -Executable 'cmd.exe' -Arguments @('/c', 'echo pomace-probe') -TimeoutSec 30
    Assert-Equal 'ok' $result.Status
    Assert-Equal 0 $result.ExitCode
    Assert-True ($result.StdOut -match 'pomace-probe') ('unexpected stdout: ' + $result.StdOut)
    Assert-True ($result.DurationMs -ge 0) 'duration must be non-negative'
}

Test-Case 'a nonzero exit is reported as such, not as a failure' {
    $result = Invoke-PomaceNative -Executable 'cmd.exe' -Arguments @('/c', 'exit 42') -TimeoutSec 30
    Assert-Equal 'nonzero-exit' $result.Status
    Assert-Equal 42 $result.ExitCode
}

Test-Case 'a missing executable is reported as missing' {
    $result = Invoke-PomaceNative -Executable 'definitely-not-a-real-binary-xyz.exe' -Arguments @() -TimeoutSec 10
    Assert-Equal 'missing' $result.Status
    Assert-NotNull $result.Error
}

Test-Case 'a command that never finishes is killed at the timeout' {
    $result = Invoke-PomaceNative -Executable 'cmd.exe' -Arguments @('/c', 'ping -n 60 127.0.0.1') -TimeoutSec 2
    Assert-Equal 'timeout' $result.Status
    Assert-True $result.TimedOut 'TimedOut flag must be set'
    Assert-True ($result.DurationMs -lt 30000) 'the timeout must actually stop the child'
}

Test-Case 'stderr is captured separately' {
    $result = Invoke-PomaceNative -Executable 'cmd.exe' -Arguments @('/c', 'echo oops 1>&2') -TimeoutSec 30
    Assert-True ($result.StdErr -match 'oops') ('stderr was not captured: ' + $result.StdErr)
    Assert-False ($result.StdOut -match 'oops') 'stdout must not contain stderr text'
}

Test-Case 'a .command envelope matches the CIDER shape' {
    $record = New-PomaceCommandArtifact -Name 'WindowsSystemInfo' -Command 'systeminfo' -StdOut 'hello' -Output 'Volatile/COMMAND'
    Assert-Equal 1 @($record).Count
    $item = @($record)[0]
    Assert-Equal 'WindowsSystemInfo' $item.Name
    Assert-Equal 'systeminfo' $item.Command
    Assert-Equal 'Volatile/COMMAND' $item.output
    Assert-Equal 'hello' $item.Data.cmd_tmp_key
    Assert-True ($item.'@timestamp' -match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$') 'timestamp must be second-precision ISO-8601'
}
