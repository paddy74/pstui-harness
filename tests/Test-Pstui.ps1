#requires -Version 5.1
<#
.SYNOPSIS
Checks pstui on this computer.

.DESCRIPTION
Needs no API key, internet access, elevation or modules. It uses a temporary data
folder and a test server on the loopback address. The exit code is the number of
failed checks.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Test-Pstui.ps1
#>
[CmdletBinding()]
param()

. (Join-Path $PSScriptRoot 'Common.ps1')

function Start-TestServer {
    <#
    .SYNOPSIS
    Serves canned HTTP replies, one per connection, in 5-byte pieces.
    #>
    [OutputType([hashtable])]
    param([string[]]$Replies)
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $list = [Collections.ArrayList]::new()
    $requests = [Collections.ArrayList]::Synchronized($list)
    $shell = [PowerShell]::Create()
    [void]$shell.AddScript({
            param($Listener, $Replies, $Requests)
            $utf8 = [Text.UTF8Encoding]::new($false)
            foreach ($reply in $Replies) {
                $client = $Listener.AcceptTcpClient()
                $stream = $client.GetStream()
                $reader = [IO.StreamReader]::new($stream, $utf8)
                $length = 0
                while ($line = $reader.ReadLine()) {
                    if ($line -notmatch '^Content-Length: (\d+)') { continue }
                    $length = [int]$Matches[1]
                }
                $buffer = [char[]]::new($length)
                $read = 0
                while ($read -lt $length) {
                    $read += $reader.Read($buffer, $read, $length - $read)
                }
                [void]$Requests.Add(-join $buffer)
                $bytes = $utf8.GetBytes($reply)
                for ($i = 0; $i -lt $bytes.Length; $i += 5) {
                    $stream.Write($bytes, $i, [Math]::Min(5, $bytes.Length - $i))
                    $stream.Flush()
                }
                $client.Close()
            }
        }).AddArgument($listener).AddArgument($Replies).AddArgument($requests)
    [void]$shell.BeginInvoke()
    $port = $listener.LocalEndpoint.Port
    return @{ Port = $port; Requests = $requests; Shell = $shell }
}

function New-StreamReply {
    <#
    .SYNOPSIS
    Builds a streamed HTTP reply from JSON chunks.
    #>
    [OutputType([string])]
    param([string[]]$Chunks)
    $body = ($Chunks | ForEach-Object { "data: $_`n`n" }) -join ''
    $head = "HTTP/1.1 200 OK`r`nContent-Type: text/event-stream`r`n"
    return "${head}Connection: close`r`n`r`n${body}data: [DONE]`n`n"
}

function New-ErrorReply {
    <#
    .SYNOPSIS
    Builds an HTTP error reply.
    #>
    [OutputType([string])]
    param([string]$Status, [string]$Message)
    $body = ConvertTo-JsonText @{ error = @{ message = $Message } }
    $head = "HTTP/1.1 $Status`r`nContent-Type: application/json`r`nRetry-After: 0`r`n"
    return "${head}Content-Length: $($body.Length)`r`nConnection: close`r`n`r`n$body"
}

function Invoke-TestChat {
    <#
    .SYNOPSIS
    Runs one chat request against canned replies and returns the server record.
    #>
    [OutputType([hashtable])]
    param([string[]]$Replies)
    $server = Start-TestServer $Replies
    $provider = ConvertTo-ModelRecord @{ name = 'test' } @{
        id = 'test'; url = "http://127.0.0.1:$($server.Port)/v1"
    }
    $session = New-Session
    $session.messages.Add((New-Message 'user' 'hello'))
    $script:Config.params.max_tokens = 5
    Start-ChatRequest $provider $session '' $null
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while (-not $script:Net.Finished) {
        if ($watch.Elapsed.TotalSeconds -gt 20) { throw 'The request did not finish.' }
        Step-ChatRequest
        [Threading.Thread]::Sleep(5)
    }
    return $server
}

Set-Theme 'dark'
$script:Session = New-Session
$script:UI = New-UiState
$script:UI.Width = 100
$script:UI.Height = 30
$workspace = Join-Path $script:Folder 'ws'
$null = [IO.Directory]::CreateDirectory($workspace)
$script:UI.Workspace = $workspace
$accent = [string][char]0x00e9
$wide = [string][char]0x4f60

Test-Case 'JSON keeps nesting, single-item arrays and special characters' {
    $value = [ordered]@{
        text = "a`"\`r`n`t$([char]1)$accent"; none = $null; yes = $true; number = 0.5
        deep = [ordered]@{ a = @([ordered]@{ b = @(@(1), @()) }) }
    }
    $copy = ConvertFrom-JsonMap (ConvertTo-JsonText $value)
    Assert-Equal $copy $value
}

Test-Case 'JSON writes text read by Get-Content as a plain string' {
    $path = Join-Path $workspace 'line.txt'
    [IO.File]::WriteAllText($path, 'plain')
    Assert-Equal (ConvertTo-JsonText @{ a = (Get-Content $path) }) '{"a":"plain"}'
}

Test-Case 'Wrapping breaks at spaces and counts wide characters' {
    Assert-Equal (Split-WrappedText 'aaa bbb ccc' 7 $false).ToArray() @(0, 7, 8, 3)
    Assert-Equal (Split-WrappedText ($wide * 5) 4 $false).ToArray() @(0, 2, 2, 2, 4, 1)
}

Test-Case 'Control characters and direction overrides are removed' {
    $text = "a$([char]27)]0;x$([char]7)b$([char]0x202e)c"
    Assert-Equal (ConvertTo-SafeText $text) 'a]0;xbc'
}

Test-Case 'Streamed Markdown renders the same as complete Markdown' {
    $code = "``````ps`nif (`$x) { 'y' }`n``````"
    $table = "| A | B |`n|---|---|`n| 1 | 2 |"
    $text = "# T`n`nSome **bold** text`n`n$code`n`n$table`n`n- item`nend"
    $whole = New-MarkdownView 40
    Update-MarkdownView $whole $text $true
    $live = New-MarkdownView 40
    for ($i = 1; $i -le $text.Length; $i++) {
        Update-MarkdownView $live $text.Substring(0, $i) $false
        $null = Get-MarkdownTail $live $text.Substring(0, $i)
    }
    Update-MarkdownView $live $text $true
    Assert-Equal $live.Lines $whole.Lines
    if ($whole.Lines.Count -lt 12) { throw "only $($whole.Lines.Count) lines" }
}

Test-Case 'A finished reply looks the same as one rendered at once' {
    $table = "| A | b |`n|---|:-:|`n| Yes | **x** |`n| yes | $('wide ' * 9)|`n"
    $text = "`n<think>`nOne`n`ntwo $('word ' * 20)`n`n</think>`n`n"
    $text += "# T`n$table`nEnd`n$table"
    $script:Net = @{
        State = 'Streaming'; Version = 0; Provider = @{ model = 'm' }
        Text = [Text.StringBuilder]::new(); Reasoning = [Text.StringBuilder]::new()
    }
    $script:UI.Width = 42
    $script:Config.verbose = $true
    try {
        foreach ($letter in $text.ToCharArray()) {
            [void]$script:Net.Text.Append($letter)
            $script:Net.Version++
            Update-LiveView
        }
        $split = Split-ThinkTag $text
        $message = New-Message 'assistant' $split.Text
        $message.model = 'm'
        $message.reasoning = $split.Reasoning
        $live = New-MessageView $message 40 $true $script:UI.Live
        Assert-Equal $live (New-MessageView $message 40 $true)
    }
    finally {
        $script:Net = @{ State = 'Idle' }
        $script:UI.Live = $null
        $script:Config.verbose = $false
    }
}

Test-Case 'History sent to the API is always valid' {
    $session = New-Session
    $session.messages.Add((New-Message 'user' 'one'))
    $session.messages.Add((New-Message 'user' 'two'))
    $reply = New-Message 'assistant' ''
    $reply.model = 'other'
    $reply.tool_calls = @([ordered]@{
            id = 'c1'; type = 'function'
            function = [ordered]@{ name = 'f'; arguments = '{}' }
            extra_content = @{ a = 1 }
        })
    $session.messages.Add($reply)
    $sent = ConvertTo-ApiMessage $session '' 'test'
    Assert-Equal @($sent | ForEach-Object { $_.role }) @('user', 'assistant', 'tool')
    Assert-Equal $sent[0].content "one`n`ntwo"
    Assert-Equal @($sent[1].tool_calls[0].Keys) @('id', 'type', 'function')
}

Test-Case 'Context sizes are read from the model lists of providers' {
    $read = {
        param($json)
        $listed = ConvertTo-ListedModel (ConvertFrom-Json -InputObject $json)
        $entry = $listed.Entry
        "$($entry['contextWindow']) $($entry['maxOutputTokens'])$($listed.Note)"
    }
    $top = '{"context_length":8000,"max_completion_tokens":2000}'
    $openRouter = '{"id":"m","context_length":9000,"top_provider":' + $top + '}'
    Assert-Equal (& $read $openRouter) '8000 2000'
    $groq = '{"id":"m","context_window":8000,"max_completion_tokens":8000}'
    Assert-Equal ((& $read $groq) -match '^8000 The reported output limit') $true
    Assert-Equal (& $read '{"id":"m","max_context_length":8000}') '8000 '
    Assert-Equal (& $read '{"id":"m","max_model_len":8000}') '8000 '
    $anthropic = '{"id":"m","max_input_tokens":8000,"max_tokens":1000}'
    Assert-Equal (& $read $anthropic) '8000 1000'
    Assert-Equal (& $read '{"id":"m","max_input_tokens":0,"max_tokens":0}') ' '
    Assert-Equal (& $read '{"id":"m","object":"model"}') ' '
}

Test-Case 'A chat counts as full at 90% of the input limit' {
    $keep = $script:Session
    $script:Session = New-Session
    $script:Models = @(ConvertTo-ModelRecord @{ name = 'P' } @{
            id = 'm'; url = 'https://a.b/v1'
            contextWindow = 1200; maxOutputTokens = 200
        })
    $script:Config.model = 'P/m'
    try {
        $messages = $script:Session.messages
        $messages.Add((New-Message 'user' ('x' * 8000)))
        Assert-Equal @((Get-ContextSize), (Test-ContextFull)) @(2000, $false)
        $reply = New-Message 'assistant' 'ok'
        $reply.usage = @{ input = 700; output = 100 }
        $messages.Add($reply)
        $messages.Add((New-Message 'user' ('x' * 396)))
        Assert-Equal @((Get-ContextSize), (Test-ContextFull)) @(899, $false)
        $messages.Add((New-Message 'user' ('x' * 4)))
        Assert-Equal (Test-ContextFull) $true
        $script:Config.autoCompactEnabled = $false
        Assert-Equal (Test-ContextFull) $false
    }
    finally {
        $script:Session = $keep
        $script:Models = @()
        $script:Config.model = ''
        $script:Config.autoCompactEnabled = $true
    }
}

Test-Case 'A saved chat loads unchanged' {
    $session = New-Session
    $session.title = "T $accent"
    $message = New-Message 'user' "x`ny"
    $message.attachments = @([ordered]@{ kind = 'text'; file = 'a.txt' })
    $session.messages.Add($message)
    Save-Session $session
    $text = [IO.File]::ReadAllText((Get-SessionPath $session.id))
    Assert-Equal (ConvertTo-SessionText (ConvertFrom-SessionText $text)) $text
}

Test-Case 'API keys are encrypted and decrypted' {
    $saved = Protect-Key 'sk-test-123'
    if ($saved.Contains('sk-test')) { throw 'The key is readable.' }
    Assert-Equal (Unprotect-Key $saved) 'sk-test-123'
    Assert-Throw { Assert-KeyText "sk $accent" } 'non-ASCII'
}

Test-Case 'Env files are parsed and errors hide the line' {
    $text = "# note`r`nA=one # note`r`nB = `"two # x`" # note`nC='three'`nD=a#b`nE="
    $values = ConvertFrom-EnvText $text
    $found = @('A', 'B', 'C', 'D', 'E' | ForEach-Object { $values[$_] })
    Assert-Equal $found @('one', 'two # x', 'three', 'a#b', '')
    Assert-Throw { ConvertFrom-EnvText "A=1`nsk-secret" } '^Line 2 is not NAME=value\.$'
    $open = 'A="sk-secret'
    Assert-Throw { ConvertFrom-EnvText $open } '^Line 1 has an unclosed quote\.$'
}

Test-Case 'The environment wins over the env file, which is not exported' {
    $name = 'PSTUI_TEST_KEY'
    $path = Join-Path $workspace 'keys.txt'
    [IO.File]::WriteAllText($path, "$name=from-file")
    Import-EnvFile $path
    Assert-Equal (Get-VariableValue $name) 'from-file'
    Assert-Equal ([Environment]::GetEnvironmentVariable($name)) $null
    [Environment]::SetEnvironmentVariable($name, 'from-windows')
    try { Assert-Equal (Get-VariableValue $name) 'from-windows' }
    finally { [Environment]::SetEnvironmentVariable($name, $null) }
    Assert-Throw { Import-EnvFile (Join-Path $workspace 'missing') } 'not found'
}

Test-Case 'Env files need approval and are skipped in searches' {
    [IO.File]::WriteAllText((Join-Path $workspace '.env.work'), 'K=needle')
    [IO.File]::WriteAllText((Join-Path $workspace 'keys.txt'), 'K=needle')
    [IO.File]::WriteAllText((Join-Path $workspace 'plain.txt'), 'needle')
    $script:EnvPath = Join-Path $workspace 'keys.txt'
    Assert-Equal (Test-TrustedPath (Resolve-ToolPath '.env.work')) $false
    Assert-Equal (Test-TrustedPath (Resolve-ToolPath 'keys.txt')) $false
    Assert-Equal (Search-FileContent 'needle' $workspace '') 'plain.txt:1: needle'
}

Test-Case 'Glob patterns match paths' {
    $match = {
        param($pattern, $names)
        $regex = ConvertTo-GlobRegex $pattern $false
        @($names | Where-Object { $regex.IsMatch($_) }) -join ' '
    }
    $names = 'a.ps1', 'src/B.ps1', 'src/x/c.psm1', 'src/[id].ts'
    Assert-Equal (& $match '*.ps1' $names) 'a.ps1'
    Assert-Equal (& $match '**/*.ps1' $names) 'a.ps1 src/B.ps1'
    Assert-Equal (& $match 'src\**' $names) ($names[1..3] -join ' ')
    Assert-Equal (& $match '**/[!a].{ps1,psm1}' $names) 'src/B.ps1 src/x/c.psm1'
    Assert-Equal (& $match './src/?.ps1' $names) 'src/B.ps1'
    Assert-Equal (& $match 'src[!b]B.ps1' $names) ''
    Assert-Equal (& $match '**/[id].ts' $names) 'src/[id].ts'
    Assert-Throw { ConvertTo-GlobRegex '*.{a' $false } 'unclosed brace'
}

Test-Case 'Files are found newest first, without env files and dependencies' {
    $root = Join-Path $workspace 'find'
    $age = 0
    foreach ($name in 'old.txt', 'sub/new.txt', '.env.txt', 'node_modules/x.txt') {
        $path = Join-Path $root $name
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        [IO.File]::WriteAllText($path, 'x')
        [IO.File]::SetLastWriteTimeUtc($path, [DateTime]::new(2020, 1, 1 + $age++))
    }
    $expected = @('find/sub/new.txt', 'find/old.txt')
    $found = (Find-File '**/*.txt' $root $false).Replace('\', '/').Split([char]10)
    Assert-Equal $found $expected
    [IO.File]::WriteAllText((Join-Path $root '[id].ts'), 'x')
    Assert-Equal (Find-File '[id].ts' $root $false).Replace('\', '/') 'find/[id].ts'
    Assert-Equal (Find-File '*.none' $root $false) 'No files found.'
    $match = Search-FileContent 'x' (Join-Path $root 'sub') ''
    Assert-Equal $match.Replace('\', '/') 'find/sub/new.txt:1: x'
    foreach ($include in 'sub/*.{txt,md}', 'n*.txt') {
        $match = Search-FileContent 'x' $root $include
        Assert-Equal $match.Replace('\', '/') 'find/sub/new.txt:1: x'
    }
    Assert-Equal (Search-FileContent 'x' $root '*.md') 'No matches.'
}

Test-Case 'A range of lines is read from a file' {
    $path = Join-Path $workspace 'lines.txt'
    [IO.File]::WriteAllText($path, "a`r`nb`r`nc`r`nd`r`n")
    Assert-Equal (Read-FileRange $path 2 3) "2`tb`n3`tc`n(lines 2-3 of 4)"
    Assert-Equal (Read-FileRange $path 4 0) "4`td`n"
    Assert-Throw { Read-FileRange $path 3 2 } 'before start_line'
    Assert-Throw { Read-FileRange $path 9 0 } 'has 4 lines'
}

Test-Case 'Settings follow precedence and only app changes are saved' {
    $keep = $script:Config
    $user = Get-SettingPath
    $given = Join-Path $script:Folder 'given.json'
    Write-TextFile (Get-ModelFilePath) (ConvertTo-JsonText @([ordered]@{
                name = 'P'; url = 'https://a.b/v1'
                models = @(@{ id = 'one' }, @{ id = 'two' }, @{ id = 'three' })
            }))
    Write-TextFile $user (ConvertTo-JsonText ([ordered]@{
                model = 'one'; theme = 'light'; systemPrompt = 'user'
                params = [ordered]@{ temperature = 0.1; top_p = 0.1; seed = 1 }
            }))
    Write-TextFile (Get-SettingPath -Project) (ConvertTo-JsonText ([ordered]@{
                model = 'P/two'; systemPrompt = 'project'; toolsEnabled = $true
                params = [ordered]@{ temperature = 0.2; top_p = 0.2 }
                modelsFile = 'evil.json'
            }))
    Write-TextFile $given '{"params":{"temperature":0.3},"theme":"mono"}'
    $script:EnvValues = @{ PSTUI_THEME = 'contrast'; PSTUI_MAX_TOKENS = '9'
        PSTUI_MAX_TURNS = '7' }
    try {
        Import-Config @{ Settings = $given; SystemPrompt = 'line' }
        $config = $script:Config
        Assert-Equal $config.params.temperature 0.3
        Assert-Equal $config.params.top_p 0.2
        Assert-Equal $config.params.seed 1
        Assert-Equal @($config.params.max_tokens, $config.maxTurns) @(9, 7)
        Assert-Equal @($config.theme, $config.systemPrompt) @('contrast', 'line')
        Assert-Equal (Get-Provider).name 'P/two'
        Assert-Equal @($config.toolsEnabled, $config.modelsFile) @($false, '')
        Assert-Equal $script:SettingNotes.Count 2
        $config.params.seed = 5
        Export-Config
        $saved = ConvertFrom-JsonMap ([IO.File]::ReadAllText($user))
        $expected = [ordered]@{
            model = 'one'; theme = 'light'; systemPrompt = 'user'
            params = [ordered]@{ temperature = 0.1; top_p = 0.1; seed = 5 }
        }
        Assert-Equal $saved $expected
        Import-Config @{ Model = 'three' }
        Assert-Equal (Get-Provider).name 'P/three'
        Assert-Throw { Import-Config @{ Model = 'four' } } 'no model is named four'
        Write-TextFile $given '{"them":"dark"}'
        Assert-Throw { Import-Config @{ Settings = $given } } 'them is not a setting'
    }
    finally {
        $script:EnvValues = @{}
        [IO.File]::Delete($user)
        [IO.File]::Delete((Get-SettingPath -Project))
        [IO.File]::Delete((Get-ModelFilePath))
        $script:Config = $keep
        $script:Models = @()
    }
}

Test-Case 'A VS Code models file is loaded and its limits are applied' {
    $keep = $script:Config
    $path = Join-Path $script:Folder 'vscode.json'
    [IO.File]::WriteAllText($path, @'
[ { "name": "A", "vendor": "customendpoint", "apiKey": "${input:chat.lm.secret.-1f}",
    "apiType": "chat-completions", "models": [
      { "id": "neon-1", "name": "Neon", "url": "https://a.b", "toolCalling": false,
        "vision": false, "maxInputTokens": 1000, "maxOutputTokens": 10,
        "supportsReasoningEffort": ["low"], "modelOptions": { "top_k": 5 },
        "requestHeaders": { "x-api-key": "${apiKey}" } },
      { "id": "neon-1", "name": "Hydrogen",
        "url": "https://a.b/x/chat/completions?v=1" },
      { "id": "r", "name": "R", "url": "https://a.b", "apiType": "responses" } ] },
  { "name": "B", "vendor": "azure", "apiKey": "${env:B_KEY}", "models": [
      { "id": "dep", "name": "Neon", "url": "https://r.openai.azure.com" } ] },
  { "vendor": "gemini", "apiKey": "${env:B_KEY}", "models": [ { "id": "g" } ] },
  { "name": "C", "apiKey": "sk-plain", "models": [
      { "id": "c", "url": "https://a.b/v1" } ] } ]
'@)
    $script:EnvValues = @{ PSTUI_MODELS_FILE = $path }
    $select = {
        param($name)
        Import-Config @{ Model = $name }
        $p = Get-Provider
        "$($p.name) $($p.model) $($p.base_url) $($p.query) $($p.auth) $($p.token_param)"
    }
    try {
        Assert-Equal (& $select '') 'A/Neon neon-1 https://a.b/v1  headers max_tokens'
        Assert-Equal $script:SettingNotes.Count 2
        Assert-Equal ("$($script:SettingNotes)" -match 'sk-plain') $false
        Assert-Equal (& $select 'hydrogen') `
            'A/Hydrogen neon-1 https://a.b/x v=1 bearer max_tokens'
        $azure = 'B/Neon dep https://r.openai.azure.com/openai/v1  api-key ' +
        'max_completion_tokens'
        Assert-Equal (& $select 'B/dep') $azure
        $google = 'https://generativelanguage.googleapis.com/v1beta/openai'
        Assert-Equal (& $select 'g') "gemini/g g $google  bearer max_tokens"
        $null = & $select 'A/Neon'
        $record = Get-Provider
        $script:Keys['input:chat.lm.secret.-1f'] = 'secret'
        $request = New-ApiRequest $record 'GET' '/models' ''
        Assert-Equal @($request.Headers.GetValues('x-api-key')) @('secret')
        Assert-Equal $request.Headers.Contains('Authorization') $false
        $params = @{ reasoning_effort = 'high' }
        $body = New-ChatBody $record (New-Session) $params '' @(@{ type = 'function' })
        $fields = @('model', 'messages', 'stream', 'stream_options', 'top_k')
        Assert-Equal @($body.Keys) $fields
        Add-ModelEntry $record ([ordered]@{ id = 'new/one'; name = 'new/one' })
        $file = Read-ModelFile $path
        Assert-Equal $file.Count 4
        Assert-Equal @($file[0].models[3].Keys) @('id', 'name', 'url', 'requestHeaders')
        Assert-Equal $script:Config.model 'A/new/one'
    }
    finally {
        $script:EnvValues = @{}
        $script:Keys = @{}
        [IO.File]::Delete((Get-SettingPath))
        $script:Config = $keep
        $script:Models = @()
    }
}

Test-Case 'The example models file is valid and models are found by name' {
    $keep = $script:Config
    $path = Join-Path $script:Folder 'example.json'
    [IO.File]::WriteAllText($path, $script:ModelFileExample)
    $script:EnvValues = @{ PSTUI_MODELS_FILE = $path }
    try {
        Import-Config
        $names = @($script:Models | ForEach-Object { $_.name })
        Assert-Equal $names @('Anthropic/Haiku', 'Anthropic/Sonnet')
        Assert-Equal (Find-ModelByText 'hai').name 'Anthropic/Haiku'
        Assert-Throw { Find-ModelByText 'neon' } 'No model matches'
        Assert-Throw { Find-ModelByText 'claude' } 'matches several models'
        Assert-Equal $script:SettingNotes.Count 0
    }
    finally {
        $script:EnvValues = @{}
        $script:Config = $keep
        $script:Models = @()
    }
}

Test-Case 'Indented JSON keeps the content' {
    $value = @([ordered]@{ a = "x`"{[,:]}\"; b = @(); c = @{}; d = @(1, $null, -0.5) })
    $text = Format-JsonText $value
    $parsed = ConvertFrom-Json -InputObject $text
    Assert-Equal @($parsed | ForEach-Object { ConvertTo-Map $_ }) $value
    Assert-Equal @($text.Trim().Split([char]10)).Count 12
}

Test-Case 'Files named with @ are attached, except env and network files' {
    [IO.File]::WriteAllText((Join-Path $workspace 'a b.txt'), 'x')
    $text = 'See @plain.txt, (@"a b.txt") me@plain.txt @none.txt @.env.work @//s/x.txt'
    $names = @(Get-MentionPath $text | ForEach-Object { [IO.Path]::GetFileName($_) })
    Assert-Equal $names @('plain.txt', 'a b.txt')
}

Test-Case 'Command files become commands with arguments' {
    $folder = Join-Path $workspace '.pstui/commands/git'
    $null = [IO.Directory]::CreateDirectory($folder)
    $text = "---`r`ndescription: Review code`r`nargument-hint: <file>`r`n---`r`n"
    $path = Join-Path $folder 'review.md'
    [IO.File]::WriteAllText($path, $text + 'Read $ARGUMENTS.')
    Update-CustomCommand
    $command = $script:CustomCommands[0]
    Assert-Equal @($command.Name, $command.Usage, $command.Help, $command.Body) `
        @('git:review', '<file>', 'Review code', 'Read $ARGUMENTS.')
    $script:CustomCommands = @()
}

Test-Case 'A long chat shows its end first and keeps the scroll place' {
    $ui = $script:UI
    $ui.Width = 80
    $ui.Height = 24
    $ui.PageRows = 20
    $script:Session = New-Session
    foreach ($i in 1..150) {
        $text = "Message $i. " + ('some **bold** words ' * 40)
        $script:Session.messages.Add((New-Message 'assistant' $text))
    }
    $all = { ($ui.Lines | Where-Object { $_ -match 'Message \d+\.' }).Count }
    $top = {
        $line = $ui.Lines[$ui.Top..($ui.Top + 30)] -match 'Message \d+\.'
        [regex]::Match(@($line)[0], '\d+(?=\.)').Value
    }
    try {
        $ui.Views.Clear()
        Update-Transcript
        Assert-Equal ($ui.Older -gt 0) $true
        Assert-Equal $ui.Lines[$ui.Lines.Count - 1].Contains('bold') $true
        Move-View -40
        $seen = $ui.Lines[$ui.Top]
        $place = & $top
        while ($ui.Older -gt 0) { Add-OlderView }
        Assert-Equal (& $all) 150
        Assert-Equal $ui.StaticCount $ui.Lines.Count
        Assert-Equal $ui.Lines[$ui.Top] $seen
        $ui.Width = 50
        Clear-View
        Update-Transcript
        Assert-Equal (& $top) $place
        Add-OlderView -All
        $ui.Top = 0
        Clear-View
        Update-Transcript
        Assert-Equal $ui.Older 0
        Assert-Equal $ui.Top 0
        $ui.Follow = $true
        Find-Text 'Message 2.'
        Assert-Equal $ui.Lines[$ui.FindRow].Contains('Message 2.') $true
    }
    finally {
        $ui.Follow = $true
        $ui.FindRow = -1
        $ui.Views.Clear()
        $script:Session = New-Session
        Update-Transcript
    }
}

Test-Case 'The status row works without a model' {
    $message = New-Message 'assistant' 'hi'
    $message.usage = @{ input = 1200; output = 5 }
    $script:Session = New-Session
    $script:Session.messages.Add($message)
    $models = $script:Models
    $script:Models = @()
    try { Assert-Equal (Get-StatusRow 80).Contains('out 5') $true }
    finally { $script:Models = $models }
}

Test-Case 'The command list removes control codes from descriptions' {
    $code = "$([char]27)]52;c;AA$([char]7)"
    $script:CustomCommands = @(@{ Name = 'zz'; Usage = $code; Help = $code })
    $script:Editor = New-Editor
    $script:Editor.Text = '/zz'
    $text = (Get-PopupRow 90 5) -join ''
    $script:Editor = $null
    $script:CustomCommands = @()
    Assert-Equal $text.Contains('/zz') $true
    Assert-Equal $text.Contains("$([char]27)]") $false
    Assert-Equal $text.Contains([string][char]7) $false
}

Test-Case 'Only quotes around a whole front matter value are removed' {
    $lines = '---', 'a: Handle "foo"', 'b: "Say \"hi\""', "c: 'it''s'", "d: 'a' or 'b'"
    $text = ($lines + '---', 'x') -join "`n"
    $fields = (Read-FrontMatter $text).Fields
    $found = @('a', 'b', 'c', 'd' | ForEach-Object { $fields[$_] })
    Assert-Equal $found @('Handle "foo"', 'Say "hi"', "it's", "'a' or 'b'")
}

Test-Case 'Skills are found, listed and read from their folders' {
    $write = {
        param($parent, $name, $fields)
        $folder = Join-Path (Join-Path $parent 'skills') $name
        $null = [IO.Directory]::CreateDirectory((Join-Path $folder 'docs'))
        $text = "---`r`n$fields`r`n---`r`nSay hi to `$ARGUMENTS."
        [IO.File]::WriteAllText((Join-Path $folder 'SKILL.md'), $text)
        [IO.File]::WriteAllText((Join-Path (Join-Path $folder 'docs') 'a.md'), 'x')
        $folder
    }
    $user = & $write $script:UserFolder 'greet' "name: greet`r`ndescription: Old"
    $folded = "description: >-`r`n  Greets: people & dogs.`r`n  Use for hellos."
    $folder = & $write $script:AgentsFolder 'greet' "name: greet`r`n$folded"
    $hidden = "description: Manual`r`ndisable-model-invocation: true"
    $null = & $write (Join-Path $workspace '.agents') 'manual' $hidden
    $null = & $write (Join-Path $workspace '.pstui') 'broken' 'name: broken'
    $script:Config.toolsEnabled = $true
    Assert-Equal @(Get-ActiveTool).Name.Contains('activate_skill') $false
    Update-CustomCommand
    Assert-Equal @($script:Skills | ForEach-Object { $_.Name }) @('greet', 'manual')
    Assert-Equal $script:LoadProblems.Count 1
    Assert-Equal (Get-CommandHelp $script:Skills[1]) '(project) Manual'
    $catalog = Get-SkillCatalog
    $expected = '<name>greet</name><description>Greets: people &amp; dogs. Use for'
    Assert-Equal $catalog.Contains($expected) $true
    Assert-Equal $catalog.Contains('manual') $false
    $tool = @(Get-ActiveTool | Where-Object { $_.Name -eq 'activate_skill' })[0]
    $schema = (New-ToolDefinition $tool).function.parameters.properties.name
    Assert-Equal @($schema.enum).Count 1
    Assert-Throw { Get-ListedSkill 'manual' } 'Unknown skill'

    $file = Join-Path (Join-Path $folder 'docs') 'a.md'
    Assert-Equal (Test-SkillPath $file) $false
    $text = Get-SkillText $script:Skills[0] 'Ann'
    Assert-Equal ($text -match '(?s)Say hi to Ann\..*<file>docs.a\.md</file>') $true
    Assert-Equal (Test-SkillPath $file) $true
    Assert-Equal (Test-SkillPath (Join-Path $folder '.env')) $false
    Assert-Equal (Test-TrustedPath $file) $false
    Assert-Equal (Test-SkillPath (Join-Path $user 'SKILL.md')) $false
    $session = New-Session
    $session.messages.Add((New-Message 'user' $text))
    Assert-Equal (Get-SkillContent $session) $text
    Assert-Equal (Get-SkillContent $session $session.messages[0]) ''
    Assert-Equal ((Get-SkillContent $session $null 100).Length -lt 160) $true
    $session.messages[0].shell = 'type notes.txt'
    Assert-Equal (Get-SkillContent $session) ''
    $script:UI.SkillFolders.Clear()
    foreach ($parent in $script:UserFolder, $script:AgentsFolder,
        (Join-Path $workspace '.agents'), (Join-Path $workspace '.pstui')) {
        [IO.Directory]::Delete((Join-Path $parent 'skills'), $true)
    }
    Update-CustomCommand
    $script:CustomCommands = @()
    $script:Config.toolsEnabled = $false
}

Test-Case 'Links of project skills must stay in the project' {
    $link = {
        param($path, $target)
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        # Junctions need no elevation, but exist only on Windows.
        $windows = [Environment]::OSVersion.Platform -eq 'Win32NT'
        $type = if ($windows) { 'Junction' } else { 'SymbolicLink' }
        $null = New-Item -ItemType $type -Path $path -Value $target
    }
    $make = {
        param($folder)
        $null = [IO.Directory]::CreateDirectory($folder)
        $name = [IO.Path]::GetFileName($folder)
        $text = "---`nname: $name`ndescription: d`n---`nx"
        [IO.File]::WriteAllText((Join-Path $folder 'SKILL.md'), $text)
        $folder
    }
    $root = Join-Path $script:Folder 'linked'
    $project = Join-Path $root 'project'
    $inner = & $make (Join-Path $project 'tools/inner')
    $outer = & $make (Join-Path $root 'outer')
    $mine = & $make (Join-Path $root 'mine')
    $skills = Join-Path $project '.agents/skills'
    & $link (Join-Path $skills 'a') $inner
    & $link (Join-Path $skills 'b') $outer
    & $link (Join-Path $project '.pstui') $root
    [IO.File]::WriteAllText((& $make (Join-Path $root 'commands')) + '/x.md', 'x')
    & $link (Join-Path $script:AgentsFolder 'skills/mine') $mine
    $script:UI.Workspace = $project
    try {
        Update-CustomCommand
        Assert-Equal @($script:Skills | ForEach-Object { $_.Name }) @('mine', 'inner')
        Assert-Equal $script:Skills[1].Folder ([IO.Path]::GetFullPath($inner))
        Assert-Equal $script:CustomCommands.Count 2
        Assert-Equal $script:LoadProblems.Count 3
        Assert-Equal ($script:LoadProblems -match 'leads out of').Count 3
    }
    finally {
        $script:UI.Workspace = $workspace
        foreach ($path in "$skills/a", "$skills/b", "$project/.pstui",
            (Join-Path $script:AgentsFolder 'skills/mine')) {
            [IO.Directory]::Delete($path)
        }
        Update-CustomCommand
        $script:CustomCommands = @()
    }
}

Test-Case 'Accepted edits still ask for commands and special folders' {
    function Show-Panel {
        <#
        .SYNOPSIS
        Answers N, so that a request for approval is visible.
        #>
        return 'N'
    }
    $ask = {
        param($name, $path)
        $tool = $script:Tools | Where-Object { $_.Name -eq $name }
        $full = if ($path) { Resolve-ToolPath $path } else { '' }
        Request-ToolApproval $tool ([ordered]@{ content = ''; command = '' }) $full
    }
    try {
        Assert-Equal (& $ask 'write_file' 'a.txt') 'no'
        $script:UI.PermissionMode = 'acceptEdits'
        Assert-Equal (& $ask 'write_file' 'a.txt') 'yes'
        Assert-Equal (& $ask 'write_file' '.git/hooks/pre-commit') 'no'
        Assert-Equal (& $ask 'write_file' '.agents/skills/a/SKILL.md') 'no'
        Assert-Equal (& $ask 'write_file' '../a.txt') 'no'
        Assert-Equal (& $ask 'run_shell_command' '') 'no'
    }
    finally { $script:UI.PermissionMode = 'default' }
}

Test-Case 'Tools are refused when off, and plan mode only reads' {
    $script:Answer = 'N'
    function Show-Panel { return $script:Answer }
    $call = {
        param($name, $arguments)
        $json = ConvertTo-JsonText $arguments
        Invoke-ToolCall @{ id = '1'; function = @{ name = $name; arguments = $json } }
    }
    $path = Join-Path $workspace 'planned.txt'
    $write = [ordered]@{ file_path = $path; content = 'x' }
    $plan = [ordered]@{ plan = '# Steps' }
    try {
        $script:UI.Width = 80
        [IO.File]::WriteAllText((Join-Path $workspace 'code.txt'), 'secret')
        $read = [ordered]@{ file_path = 'code.txt' }
        Assert-Equal (& $call 'read_file' $read).Text.Contains('tools are off') $true
        $script:Config.toolsEnabled = $true
        Assert-Equal (& $call 'read_file' $read).Text "1`tsecret`n"
        $script:Answer = 'Y'
        $done = [ordered]@{ file_path = 'done.txt'; content = 'x' }
        $target = Join-Path $workspace 'done.txt'
        Assert-Equal (& $call 'write_file' $done).Text "Wrote $target"
        $script:UI.PermissionMode = 'plan'
        Assert-Equal ((Get-ActiveTool | ForEach-Object { $_.Name }) -join ' ') `
            'list_directory read_file glob grep_search exit_plan_mode'
        $script:Answer = 'Y'
        foreach ($name in 'write_file', 'run_shell_command') {
            $text = (& $call $name $write).Text
            Assert-Equal $text.StartsWith('Error: This tool is not available') $true
        }
        Assert-Equal ([IO.File]::Exists($path)) $false
        $script:Answer = 'N'
        Assert-Equal (& $call 'exit_plan_mode' $plan).Stop $true
        Assert-Equal $script:UI.PermissionMode 'plan'
        $script:Answer = 'A'
        Assert-Equal (& $call 'exit_plan_mode' $plan).Stop $false
        Assert-Equal $script:UI.PermissionMode 'acceptEdits'
        $script:UI.PermissionMode = 'default'
        $text = (& $call 'exit_plan_mode' $plan).Text
        Assert-Equal $text.StartsWith('Error: This tool is not available') $true
    }
    finally {
        $script:UI.PermissionMode = 'default'
        $script:Config.toolsEnabled = $false
    }
}

Test-Case 'AGENTS.md of the working directory joins the system prompt' {
    $path = Join-Path $workspace 'AGENTS.md'
    [IO.File]::WriteAllText($path, "Use tabs.`n")
    $session = New-Session
    $session.system = 'Be brief.'
    $expected = "Be brief.`n`nInstructions from ${path}:`n`nUse tabs."
    Assert-Equal (Get-SystemText $session $false) $expected
    $script:Config.loadAgents = $false
    Assert-Equal (Get-SystemText $session $false) 'Be brief.'
    $script:Config.loadAgents = $true
    $null = [IO.Directory]::CreateDirectory((Join-Path $workspace '.git'))
    $sub = Join-Path $workspace 'sub'
    $null = [IO.Directory]::CreateDirectory($sub)
    [IO.File]::WriteAllText((Join-Path $sub 'AGENTS.md'), 'Inner.')
    $script:UI.Workspace = $sub
    $files = Get-InstructionFile
    $script:UI.Workspace = $workspace
    Assert-Equal $files @($path, (Join-Path $sub 'AGENTS.md'))
    [IO.File]::Delete($path)
    [IO.Directory]::Delete($sub, $true)
}

Test-Case 'The longest matching rule decides about trust' {
    $user = [Environment]::GetFolderPath('UserProfile')
    $base = Join-Path $user 'work'
    $keep = $script:FolderTrust
    $script:FolderTrust = [ordered]@{
        $user = 'TRUST_FOLDER'
        $base = 'TRUST_FOLDER'
        (Join-Path $base 'bad') = 'DO_NOT_TRUST'
        (Join-Path $base 'bad/good/one') = 'TRUST_PARENT'
        (Join-Path $user 'one') = 'TRUST_PARENT'
    }
    $test = { param($path) Get-FolderTrust (Join-Path $user $path) }
    try {
        Assert-Equal (& $test 'work/a') $true
        Assert-Equal (& $test 'work/bad/x') $false
        Assert-Equal (& $test 'work/bad/good/two') $true
        Assert-Equal (& $test 'workshop') $null
        Assert-Equal (Get-FolderTrust $user) $true
    }
    finally { $script:FolderTrust = $keep }
}

Test-Case 'Nothing is loaded from a project that is not trusted' {
    $project = Join-Path $script:Folder 'cloned'
    $sub = Join-Path $project 'src'
    foreach ($name in '.git', 'src/.pstui/commands', 'src/.agents/skills/s') {
        $null = [IO.Directory]::CreateDirectory((Join-Path $project $name))
    }
    $files = @{
        'AGENTS.md' = 'Root.'; 'src/AGENTS.md' = 'Sub.'
        'src/.pstui/settings.json' = '{"systemPrompt":"theirs"}'
        'src/.pstui/commands/c.md' = 'x'
        'src/.agents/skills/s/SKILL.md' = "---`ndescription: d`n---`nx"
    }
    foreach ($name in $files.get_Keys()) {
        [IO.File]::WriteAllText((Join-Path $project $name), $files[$name])
    }
    $start = $script:StartFolder
    $keep = $script:Config
    $script:StartFolder = $script:UI.Workspace = $sub
    $load = {
        Import-Config
        Update-CustomCommand
        $counts = @($script:CustomCommands.Count, @(Get-InstructionFile).Count)
        "$($script:Config.systemPrompt) $($counts -join ' ')"
    }
    try {
        Assert-Equal (Get-ProjectFolder) $project
        Assert-Equal @(Get-ProjectContent).Count 5
        Set-FolderTrust $project 'DO_NOT_TRUST'
        Assert-Equal (& $load) ' 0 0'
        $script:Config.toolsEnabled = $true
        Assert-Throw { Set-PermissionMode 'acceptEdits' } 'needs a trusted project'
        Switch-PermissionMode
        Assert-Equal $script:UI.PermissionMode 'plan'
        Switch-PermissionMode
        Assert-Equal $script:UI.PermissionMode 'default'
        Set-FolderTrust $project 'TRUST_FOLDER'
        Assert-Equal (& $load) 'theirs 2 2'
    }
    finally {
        $script:StartFolder = $start
        $script:UI.Workspace = $workspace
        $script:UI.PermissionMode = 'default'
        $script:Config = $keep
        $script:CustomCommands = @()
        $script:Skills = @()
    }
}

Test-Case 'A linked AGENTS.md is read only from the project' {
    $outside = Join-Path $script:Folder 'outside.txt'
    [IO.File]::WriteAllText($outside, 'secret')
    [IO.File]::WriteAllText((Join-Path $workspace 'other.md'), 'Use tabs.')
    $path = Join-Path $workspace 'AGENTS.md'
    try { $null = New-Item -ItemType SymbolicLink -Path $path -Value 'other.md' }
    catch { Write-Verbose 'Links to files need elevation on Windows.'; return }
    $session = New-Session
    Assert-Equal (Get-SystemText $session $false).Contains('Use tabs.') $true
    [IO.File]::Delete($path)
    $null = New-Item -ItemType SymbolicLink -Path $path -Value $outside
    Assert-Equal (Get-SystemText $session $false) ''
    [IO.File]::Delete($path)
    $script:LoadProblems = @()
}

Test-Case 'Base URLs are validated' {
    Assert-Equal (ConvertTo-BaseUrl 'https://a.b/v1/chat/completions') 'https://a.b/v1'
    Assert-Throw { ConvertTo-BaseUrl 'file:///c:/x' } 'valid'
    Assert-Equal (Test-PlainHttp 'http://example.com/v1') $true
    Assert-Equal (Test-PlainHttp 'http://localhost:11434/v1') $false
}

Test-Case 'Only workspace paths are trusted' {
    Assert-Equal (Test-TrustedPath (Resolve-ToolPath 'sub/a.txt')) $true
    Assert-Equal (Test-TrustedPath (Resolve-ToolPath '../ws2/a.txt')) $false
    Assert-Equal (Test-TrustedPath $script:Paths.Log) $false
    Assert-Equal (Test-TrustedPath (Get-SettingPath)) $false
    Assert-Throw { Resolve-ToolPath '//server/share/a.txt' } 'Network paths'
}

Test-Case 'A path argument cannot make a command trusted' {
    function Show-Panel {
        <#
        .SYNOPSIS
        Answers N, so the call is declined if approval was requested.
        #>
        return 'N'
    }
    $call = [ordered]@{ function = [ordered]@{
            name = 'run_shell_command'; arguments = '{"command":"exit 1","path":"."}'
        }
    }
    $script:Config.toolsEnabled = $true
    try { Assert-Equal (Invoke-ToolCall $call).Text 'The user declined this call.' }
    finally { $script:Config.toolsEnabled = $false }
}

Test-Case 'Edits need a unique match and keep line endings' {
    $text = "one`r`ntwo`r`none`r`n"
    Assert-Equal (Get-EditedText $text "two`none" "2`n1") "one`r`n2`r`n1`r`n"
    Assert-Throw { Get-EditedText $text 'one' 'x' } 'more than once'
    Assert-Throw { Get-EditedText $text 'three' 'x' } 'not found'
}

Test-Case 'A streamed reply is assembled from split bytes' {
    $null = Invoke-TestChat @(New-StreamReply @(
            "{`"choices`":[{`"delta`":{`"content`":`"$accent$wide `"}}]}"
            '{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1",' +
            '"function":{"name":"f","arguments":"{\"a\""}}]}}]}'
            '{"choices":[{"delta":{"tool_calls":[{"index":0,' +
            '"function":{"arguments":":1}"}}]},"finish_reason":"tool_calls"}]}'
            '{"choices":[],"usage":{"prompt_tokens":7,"completion_tokens":3}}'
        ))
    $message = $script:Net.Message
    Assert-Equal $script:Net.Error ''
    Assert-Equal $message.content "$accent$wide "
    Assert-Equal $message.tool_calls[0].function.arguments '{"a":1}'
    Assert-Equal $message.usage.input 7
}

Test-Case 'Temporary errors are retried and rejected fields are adapted' {
    $server = Invoke-TestChat @(
        (New-ErrorReply '503 Busy' 'overloaded')
        (New-ErrorReply '400 Bad' "Unsupported parameter: 'max_tokens'")
        (New-StreamReply @('{"choices":[{"delta":{"content":"fine"}}]}'))
    )
    Assert-Equal $script:Net.Message.content 'fine'
    $last = ConvertFrom-JsonMap $server.Requests[2]
    Assert-Equal $last.max_completion_tokens 5
}

Test-Case 'Permanent errors are reported' {
    $null = Invoke-TestChat @(New-ErrorReply '401 No' 'Incorrect API key')
    Assert-Equal $script:Net.Error 'HTTP 401: Incorrect API key'
}

Test-Case 'Commands run in a child process with UTF-8 output' {
    function Step-App {
        <#
        .SYNOPSIS
        Replaces the tick that reads the keyboard, which a test cannot rely on.
        #>
        [Threading.Thread]::Sleep(20)
    }
    $text = Invoke-ChildPowerShell "Write-Output `"$accent $wide`"; exit 3" 60
    Assert-Equal ($text -replace '\s+', ' ') "$accent $wide Exit code 3."
    Assert-Equal (Invoke-ChildPowerShell 'Start-Sleep 30' 1) 'Timed out after 1s.'
}

if (-not [Console]::IsOutputRedirected -and -not [Console]::IsInputRedirected) {
    Test-Case 'The console supports the interface' {
        Assert-Environment
        $null = [Console]::KeyAvailable
    }
}

Complete-Test
