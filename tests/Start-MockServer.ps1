#requires -Version 5.1
<#
.SYNOPSIS
Runs a fake OpenAI-compatible API on this computer, to try pstui without a real key.

.DESCRIPTION
Listens on the loopback address only. The API key is "test-key". A prompt that
contains "ping" makes the fake model ask to run Command, if tools are on.
Press Ctrl+C to stop.

.PARAMETER Port
Port to listen on. 0 selects a free port.

.PARAMETER Command
Command that the fake model asks to run.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Start-MockServer.ps1
#>
[CmdletBinding()]
param([int]$Port = 8123, [string]$Command = 'ping -t localhost')

$script:Command = $Command

$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
# Built from code points, because 5.1 misreads non-ASCII text in a script.
$rocket = [char]::ConvertFromUtf32(0x1f680)
$wide = [string][char]0x4f60 + [char]0x597d
$long = 'This paragraph is long so that there is time to resize the window. ' * 12
$reply = @"
# Test reply

Some **bold** text, ``inline code`` and an emoji $rocket with wide text $wide.

``````powershell
# Lists large files
Get-ChildItem -Recurse | Where-Object { `$_.Length -gt 10MB }
``````

| Step | Checks | Result |
|---|---|---|
| Table | Columns line up | $rocket ok |
| Wrapping | A longer cell that wraps in its own column if space is short | $wide |

- First item
- Second item

$long
"@

function Read-Request {
    <#
    .SYNOPSIS
    Reads one HTTP request. Returns its header text and its body text.
    #>
    [OutputType([hashtable])]
    param([IO.Stream]$Stream)
    $bytes = [Collections.Generic.List[byte]]::new()
    $header = ''
    while (-not $header.EndsWith("`r`n`r`n")) {
        $next = $Stream.ReadByte()
        if ($next -lt 0) { return $null }
        $bytes.Add([byte]$next)
        if ($next -eq 10) { $header = $utf8.GetString($bytes.ToArray()) }
    }
    $length = 0
    if ($header -match '(?im)^Content-Length:\s*(\d+)') { $length = [int]$Matches[1] }
    $body = [byte[]]::new($length)
    $read = 0
    while ($read -lt $length) {
        $count = $Stream.Read($body, $read, $length - $read)
        if ($count -eq 0) { return $null }
        $read += $count
    }
    return @{ Header = $header; Body = $utf8.GetString($body) }
}

function Write-Text {
    [OutputType([void])]
    param([IO.Stream]$Stream, [string]$Text)
    $bytes = $utf8.GetBytes($Text)
    $Stream.Write($bytes, 0, $bytes.Length)
    $Stream.Flush()
}

function Write-JsonReply {
    [OutputType([void])]
    param([IO.Stream]$Stream, [string]$Status, [string]$Json)
    $size = $utf8.GetByteCount($Json)
    Write-Text $Stream ("HTTP/1.1 $Status`r`nContent-Type: application/json`r`n" +
        "Content-Length: $size`r`nConnection: close`r`n`r`n$Json")
}

function Write-Chunk {
    [OutputType([void])]
    param([IO.Stream]$Stream, [hashtable]$Delta, [string]$Finish)
    $choice = @{ index = 0; delta = $Delta }
    if ($Finish) { $choice.finish_reason = $Finish }
    $json = ConvertTo-Json -InputObject @{ choices = @($choice) } -Depth 8 -Compress
    Write-Text $Stream "data: $json`n`n"
}

function Write-ChatReply {
    [OutputType([void])]
    param([IO.Stream]$Stream, [string]$Body)
    $request = ConvertFrom-Json -InputObject $Body
    $last = @($request.messages)[-1]
    $prompt = ConvertTo-Json -InputObject $last.content -Depth 5 -Compress
    # Images are sent as base64, which could contain any word.
    $prompt = $prompt -replace 'data:image[^"]*', ''
    Write-Text $Stream ("HTTP/1.1 200 OK`r`nContent-Type: text/event-stream`r`n" +
        "Connection: close`r`n`r`n")
    $wantsPing = ($last.role -eq 'user' -and $prompt -match 'ping')
    $wantsFile = ($last.role -eq 'user' -and $prompt -match 'Create AGENTS.md')
    $wantsSkill = ($last.role -eq 'user' -and $prompt -match 'use a skill')
    $wantsPlan = ($last.role -eq 'user' -and $prompt -match 'make a plan')
    $wantsTool = $wantsPing -or $wantsFile -or $wantsSkill -or $wantsPlan
    if ($wantsTool -and $request.tools) {
        $name = 'run_shell_command'
        $values = @{ command = $script:Command }
        if ($wantsFile) {
            $name = 'write_file'
            $values = @{ file_path = 'AGENTS.md'; content = 'Run the tests.' }
        }
        if ($wantsSkill) { $name = 'activate_skill'; $values = @{ name = 'greet' } }
        if ($wantsPlan) {
            $name = 'exit_plan_mode'
            $values = @{ plan = "# Steps`n`n1. Add a **test**" }
        }
        $arguments = ConvertTo-Json -InputObject $values -Compress
        $function = @{ name = $name; arguments = $arguments }
        $call = @{ index = 0; id = 'call_1'; type = 'function'; function = $function }
        Write-Chunk $Stream @{ tool_calls = @($call) } 'tool_calls'
    }
    else {
        $text = $reply
        if ($last.role -eq 'tool') { $text = 'The command result arrived.' }
        elseif ($prompt -match 'Summarize this') { $text = 'They said hello.' }
        elseif ($prompt -match 'which model') { $text = "I am $($request.model)." }
        elseif ($wantsPing) { $text = 'Tools are off. Use /tools and try again.' }
        # Splitting between words keeps surrogate pairs together.
        foreach ($part in [regex]::Matches($text, '\S+\s*')) {
            Write-Chunk $Stream @{ content = $part.Value } ''
            [Threading.Thread]::Sleep(30)
        }
        Write-Chunk $Stream @{} 'stop'
    }
    Write-Text $Stream ('data: {"choices":[],"usage":{"prompt_tokens":100,' +
        "`"completion_tokens`":50}}`n`ndata: [DONE]`n`n")
}

function Invoke-Request {
    [OutputType([string])]
    param([IO.Stream]$Stream)
    $request = Read-Request $Stream
    if (-not $request) { return 'connection closed' }
    $line = $request.Header.Split("`r")[0]
    if ($request.Header -notmatch '(?im)^Authorization:\s*Bearer test-key\s*$') {
        $message = 'Wrong key. The key of the test server is test-key.'
        Write-JsonReply $Stream '401 Unauthorized' (
            "{`"error`":{`"message`":`"$message`"}}")
        return "$line -> 401"
    }
    if ($line -match '^GET \S*/models') {
        Write-JsonReply $Stream '200 OK' ('{"data":[{"id":"mock-model"},' +
            '{"id":"mock-sized","context_length":8000}]}')
    }
    elseif ($line -match '^POST \S*/chat/completions') {
        Write-ChatReply $Stream $request.Body
    }
    else {
        Write-JsonReply $Stream '404 Not Found' '{"error":{"message":"Not found"}}'
        return "$line -> 404"
    }
    return "$line -> 200"
}

$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $Port)
$listener.Start()
Write-Output "Base URL: http://127.0.0.1:$($listener.LocalEndpoint.Port)/v1"
Write-Output 'API key:  test-key'
Write-Output 'Press Ctrl+C to stop.'
try {
    while ($true) {
        # Polling keeps Ctrl+C working. A blocking accept would ignore it.
        if (-not $listener.Pending()) { [Threading.Thread]::Sleep(50); continue }
        $client = $listener.AcceptTcpClient()
        try { Write-Output (Invoke-Request $client.GetStream()) }
        catch { Write-Output "Client disconnected: $($_.Exception.Message)" }
        finally { $client.Close() }
    }
}
finally { $listener.Stop() }
