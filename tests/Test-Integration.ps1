#requires -Version 5.1
<#
.SYNOPSIS
Runs pstui from start to quit with scripted key presses against the mock server.

.DESCRIPTION
Needs no API key, internet access, elevation or modules. The tests run the real app
loop and read the screen that it draws. On Windows they use the clipboard: text in it
is restored at the end, other content is lost. The exit code is the number of failed
checks.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Test-Integration.ps1
#>
[CmdletBinding()]
param()

. (Join-Path $PSScriptRoot 'Common.ps1')

$script:OnWindows = [Environment]::OSVersion.Platform -eq 'Win32NT'
$script:Steps = [Collections.Generic.Queue[object]]::new()
$script:Size = @(100, 40)
$script:Problem = ''
$script:Rest = $false
$script:Deadline = $null

#region App replacements

if (-not [Console]::IsOutputRedirected -and -not [Console]::IsInputRedirected) {
    Test-Case 'The terminal is restored on exit' {
        $before = @([Console]::OutputEncoding.CodePage, [Console]::TreatControlCAsInput)
        $script:UI = New-UiState
        Enter-Terminal
        Exit-Terminal
        $after = @([Console]::OutputEncoding.CodePage, [Console]::TreatControlCAsInput)
        Assert-Equal $after $before
    }
}

function Assert-Environment { }

function Enter-Terminal {
    $script:UI.Writer = [IO.StreamWriter]::new([IO.Stream]::Null)
}

function Exit-Terminal { $script:UI.Writer = $null }

function Get-ConsoleSize { return $script:Size }

function Read-ConsoleKey {
    $step = $script:Steps.Peek()
    $keys = $step.Presses
    if ($keys.Count -eq 1) { [void]$script:Steps.Dequeue() }
    # A person leaves the app idle between keys. A paste does not.
    $script:Rest = (-not $step.Paste -or $keys.Count -eq 1)
    return $keys.Dequeue()
}

function Test-KeyWaiting {
    <#
    .SYNOPSIS
    Advances the script of the current test. Returns whether its next step is a key.
    #>
    # Only an idle tick of the app loop ends the pause, as with real keys.
    if ($script:Rest -and -not $script:UI.Slept) { return $false }
    $script:Rest = $false
    while ($script:Steps.Count -gt 0) {
        $step = $script:Steps.Peek()
        if ($step.Presses) { return $true }
        if (-not $script:Deadline) {
            $script:Deadline = [DateTime]::UtcNow.AddSeconds(30)
        }
        try { $done = & $step.Until }
        catch { Stop-Scenario "$($step.Name): $_" }
        if (-not $done) {
            if ([DateTime]::UtcNow -gt $script:Deadline) {
                Stop-Scenario "timeout: $($step.Name)`n$(Get-ScreenText)"
            }
            return $false
        }
        $script:Deadline = $null
        [void]$script:Steps.Dequeue()
    }
    return $false
}

#endregion

#region Scenario steps

function Stop-Scenario {
    <#
    .SYNOPSIS
    Ends the app run. The error also closes a dialog that is waiting for a key.
    #>
    [OutputType([void])]
    param([string]$Message)
    if (-not $script:Problem) { $script:Problem = $Message }
    $script:Steps.Clear()
    $script:UI.Running = $false
    throw $Message
}

function Get-ScreenText {
    [OutputType([string])]
    param()
    $rows = @($script:UI.Previous | ForEach-Object {
            $script:AnsiPattern.Replace($_, '').TrimEnd()
        })
    return $rows -join "`n"
}

function New-Key {
    [OutputType([ConsoleKeyInfo])]
    param([string]$Name, [char]$Character = [char]0)
    $parts = $Name.Split([char]43)
    return [ConsoleKeyInfo]::new($Character, [ConsoleKey]$parts[-1],
        ($parts -contains 'Shift'), ($parts -contains 'Alt'), ($parts -contains 'Ctrl'))
}

function Send-Key {
    <#
    .SYNOPSIS
    Presses keys by name, for example "Alt+P" or "Ctrl+S".
    #>
    [OutputType([void])]
    param([string[]]$Names)
    foreach ($name in $Names) {
        $keys = [Collections.Generic.Queue[object]]::new()
        $keys.Enqueue((New-Key $name))
        $script:Steps.Enqueue(@{ Presses = $keys })
    }
}

function Send-Text {
    [OutputType([void])]
    param([string]$Text, [switch]$Paste)
    $keys = [Collections.Generic.Queue[object]]::new()
    foreach ($character in $Text.ToCharArray()) {
        $name = if ([int]$character -eq 13) { 'Enter' } else { 'Oem1' }
        $keys.Enqueue((New-Key $name $character))
    }
    $script:Steps.Enqueue(@{ Presses = $keys; Paste = [bool]$Paste })
}

function Wait-Until {
    [OutputType([void])]
    param([string]$Name, [scriptblock]$Body)
    $script:Steps.Enqueue(@{ Name = $Name; Until = $Body })
}

function Wait-Screen {
    [OutputType([void])]
    param([string]$Pattern)
    $script:Steps.Enqueue(@{
            Name = "screen shows '$Pattern'"; Pattern = $Pattern
            Until = {
                -not $script:UI.Dirty -and (Get-ScreenText) -match $step.Pattern
            }
        })
}

function Wait-Time {
    [OutputType([void])]
    param([int]$Milliseconds)
    $script:Steps.Enqueue(@{
            Name = "$Milliseconds ms"; Limit = $Milliseconds
            Watch = [Diagnostics.Stopwatch]::new()
            Until = {
                $step.Watch.Start()
                $step.Watch.ElapsedMilliseconds -ge $step.Limit
            }
        })
}

function Invoke-Check {
    [OutputType([void])]
    param([string]$Name, [scriptblock]$Body)
    $run = { $null = & $step.Body; $true }
    $script:Steps.Enqueue(@{ Name = $Name; Body = $Body; Until = $run })
}

function Test-Scenario {
    <#
    .SYNOPSIS
    Queues the steps of a script block, runs the app until it quits, and reports.
    #>
    [OutputType([void])]
    param([string]$Name, [scriptblock]$Scenario)
    # Test-Case has a Body parameter that would hide one with the same name here.
    $script:Scenario = $Scenario
    Test-Case $Name {
        $script:Steps.Clear()
        $script:Problem = ''
        $script:Deadline = $null
        $script:Size = @(100, 40)
        $script:Keys = @{}
        $script:Net = @{ State = 'Idle' }
        $script:Quits = $false
        $script:Options = @{ DataPath = $script:Data; EnvFile = $script:EmptyEnv }
        & $script:Scenario
        if (-not $script:Quits) {
            Invoke-Check 'the app ends' { $script:UI.Running = $false }
        }
        $null = Invoke-Pstui $script:Options
        if ($script:Problem) { throw $script:Problem }
        if ($script:Steps.Count -gt 0) { throw "$($script:Steps.Count) steps not run" }
    }
}

#endregion

$script:Data = Join-Path $script:Folder 'data'
$script:EmptyEnv = Join-Path $script:Folder 'empty.env'
[IO.File]::WriteAllText($script:EmptyEnv, '')
$command = if ($script:OnWindows) { 'ping -t localhost' } else { 'Start-Sleep 60' }
$info = [Diagnostics.ProcessStartInfo]::new()
$engine = 'pwsh'
if ($PSVersionTable.PSVersion.Major -eq 5) { $engine = 'powershell.exe' }
$info.FileName = Join-Path $PSHOME $engine
$server = Join-Path $PSScriptRoot 'Start-MockServer.ps1'
$info.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$server`" -Port 0 " +
"-Command `"$command`""
$info.UseShellExecute = $false
$info.CreateNoWindow = $true
$info.RedirectStandardOutput = $true
$mock = [Diagnostics.Process]::Start($info)

try {
    $line = $mock.StandardOutput.ReadLine()
    if ($line -notmatch '(http\S+)$') { throw "The mock server did not start: $line" }
    $script:Url = $Matches[1]

    Test-Scenario 'First start adds a provider with an encrypted key' {
        Wait-Screen 'Welcome to pstui'
        Send-Text '/connect'
        Send-Key 'Enter'
        Wait-Screen 'Custom endpoint'
        Send-Text 'custom'
        Send-Key 'Enter'
        Wait-Screen 'Base URL'
        Send-Key 'DownArrow', 'Ctrl+U'
        Send-Text $script:Url
        Send-Key 'DownArrow'
        Send-Text 'test-key'
        Wait-Screen 'API key +\*{8}'
        Send-Key 'Ctrl+S'
        Wait-Screen 'mock-model'
        Send-Key 'Enter'
        Wait-Screen 'Custom / mock-model'
        Wait-Screen 'reports no context size'
        Invoke-Check 'the key is not stored as text' {
            foreach ($file in Get-ChildItem $script:UserFolder -File) {
                $text = [IO.File]::ReadAllText($file.FullName)
                Assert-Equal $text.Contains('test-key') $false
            }
            Assert-Equal @($script:SavedKeys.Keys) @('custom')
        }
    }

    Test-Scenario 'After a restart the saved key works and the reply renders' {
        Send-Text 'hello'
        Send-Key 'Enter'
        Wait-Screen 'Done, \d+ tokens/s'
        Send-Key 'Ctrl+Home'
        Wait-Screen '\[1\] powershell'
        Invoke-Check 'table columns line up' {
            $bar = $script:Glyph.Vertical
            $rows = @((Get-ScreenText).Split([char]10) |
                    Where-Object { $_.Split($bar).Count -eq 3 })
            Assert-Equal $rows.Count 3
            $places = @($rows | ForEach-Object {
                    $last = $_.LastIndexOf($bar)
                    "$(Get-TextWidth $_.Substring(0, $_.IndexOf($bar))) " +
                    (Get-TextWidth $_.Substring(0, $last))
                } | Select-Object -Unique)
            Assert-Equal $places.Count 1
        }
    }

    $modelFile = Join-Path $script:UserFolder 'chatLanguageModels.json'
    $entry = {
        param($id, $name)
        [ordered]@{ id = $id; name = $name; url = $script:Url }
    }
    $groups = Read-ModelFile $modelFile
    $small = & $entry 'id-small' 'Small'
    $small.maxInputTokens = 160
    $groups = $groups + @(
        [ordered]@{ name = 'First'; vendor = 'customendpoint'
            apiKey = '${env:PSTUI_IT_KEY}'
            models = @(
                (& $entry 'id-haiku' 'Haiku'), (& $entry 'id-sonnet' 'Sonnet')
                $small
            )
        }
        [ordered]@{ name = 'Second'; vendor = 'customendpoint'
            apiKey = '${input:second}'; models = @(, (& $entry 'id-neon' 'Neon')) }
    )
    Write-TextFile $modelFile (Format-JsonText $groups)
    $env:PSTUI_IT_KEY = 'test-key'
    Test-Scenario 'Models of the models file can be switched in one chat' {
        Send-Text '/model haiku'
        Send-Key 'Enter'
        Wait-Screen 'First / Haiku'
        Send-Text 'which model?'
        Send-Key 'Enter'
        Wait-Screen 'I am id-haiku'
        Wait-Screen '(?m)^ (Ready|Done)'
        Send-Key 'Alt+P'
        Wait-Screen 'Sonnet +First +id-sonnet'
        Send-Text 'neon'
        Send-Key 'Enter'
        Wait-Screen 'Second / Neon'
        Send-Text 'which model?'
        Send-Key 'Enter'
        Wait-Screen 'API key for Second'
        Send-Text 'test-key'
        Send-Key 'Enter'
        Wait-Screen 'I am id-neon'
        Invoke-Check 'the file key is stored encrypted' {
            $text = [IO.File]::ReadAllText((Get-KeyFilePath))
            Assert-Equal $text.Contains('test-key') $false
            Assert-Equal @($script:SavedKeys.Keys) @('custom', 'second')
        }
    }

    Test-Scenario 'The selected file model and its key survive a restart' {
        Wait-Screen 'Second / Neon'
        Send-Text 'which model?'
        Send-Key 'Enter'
        Wait-Screen 'I am id-neon'
        Wait-Screen '(?m)^ (Ready|Done)'
        Send-Text '/model mock-model'
        Send-Key 'Enter'
        Wait-Screen 'Custom / mock-model'
    }

    Test-Scenario 'Shift+Enter and a multi-line paste do not send' {
        Send-Text 'one'
        Send-Key 'Shift+Enter'
        Send-Text "two`rthree`r" -Paste
        Wait-Screen 'three'
        Invoke-Check 'the prompt keeps every line' {
            Assert-Equal $script:Editor.Text "one`ntwo`nthree`n"
            Assert-Equal $script:Session.messages.Count 0
        }
    }

    Test-Scenario 'The external editor changes the prompt' {
        $script:Editing = Join-Path $script:Paths.Temp 'prompt.txt'
        if ($script:OnWindows) {
            $env:EDITOR = Join-Path $script:Folder 'edit.cmd'
            [IO.File]::WriteAllText($env:EDITOR, "@>>`"%~1`" echo  edited`r`n@exit`r`n")
        }
        else {
            $env:EDITOR = Join-Path $script:Folder 'edit.sh'
            $text = "#!/bin/sh`necho ' edited' >> `"`$1`"`n"
            [IO.File]::WriteAllText($env:EDITOR, $text)
            chmod +x $env:EDITOR
        }
        Send-Text 'draft'
        Send-Key 'Ctrl+G'
        Wait-Screen 'Editing in'
        Wait-Until 'the editor saved the file' {
            try { [IO.File]::ReadAllText($script:Editing).Contains('edited') }
            catch [IO.IOException] { $false }
        }
        Send-Key 'Enter'
        Wait-Screen 'draft edited'
    }
    $env:EDITOR = ''

    Test-Scenario 'Escape stops a command and everything it started' {
        $script:Old = @(Get-Process ping -ErrorAction SilentlyContinue |
                ForEach-Object { $_.Id })
        $script:FindPing = {
            @(Get-Process ping -ErrorAction SilentlyContinue |
                    Where-Object { $_.Id -notin $script:Old })
        }
        Send-Text '/tools'
        Send-Key 'Enter'
        Wait-Screen 'Tools on'
        Send-Key 'Shift+Tab'
        Wait-Screen 'accept edits'
        Send-Text 'ping'
        Send-Key 'Enter'
        Wait-Screen 'Allow run_shell_command'
        # The panel ignores keys that come right after it opens.
        Wait-Time 900
        Send-Key 'Y'
        Wait-Screen 'Running command'
        if ($script:OnWindows) {
            Wait-Until 'ping runs' { (& $script:FindPing).Count -gt 0 }
        }
        Send-Key 'Escape'
        Wait-Screen 'The command result arrived'
        Invoke-Check 'the command was stopped' {
            $result = @($script:Session.messages | Where-Object { $_.role -eq 'tool' })
            Assert-Equal $result[0].content.EndsWith('Stopped by the user.') $true
            Assert-Equal (& $script:FindPing).Count 0
        }
    }

    Test-Scenario 'Resizing during a reply wraps the text again' {
        Send-Text 'hello'
        Send-Key 'Enter'
        Wait-Screen 'This paragraph'
        Invoke-Check 'the window gets smaller' { $script:Size = @(60, 24) }
        Wait-Screen 'Done, \d+ tokens/s'
        Wait-Time 400
        Invoke-Check 'rows fit the window' {
            $rows = (Get-ScreenText).Split([char]10)
            Assert-Equal $rows.Count 24
            $wide = @($rows | Where-Object { (Get-TextWidth $_) -gt 60 })
            Assert-Equal $wide.Count 0
            $text = @($rows | Where-Object { $_ -match 'paragraph' })
            if ($text.Count -lt 5) { throw "only $($text.Count) paragraph rows" }
        }
    }

    Test-Scenario 'Escape keeps a partial reply and saved chats open again' {
        Send-Text 'hello'
        Send-Key 'Enter'
        Wait-Screen 'Test reply'
        Send-Key 'Escape'
        Wait-Screen 'interrupted'
        Send-Text '/clear'
        Send-Key 'Enter'
        Wait-Screen 'New chat'
        Send-Text '/resume'
        Send-Key 'Enter'
        Wait-Screen 'Type to filter  Enter open'
        Send-Key 'Enter'
        Wait-Screen 'interrupted'
    }

    Test-Scenario 'Common keys and prefixes work' {
        $folder = Join-Path $script:UserFolder 'commands'
        $null = [IO.Directory]::CreateDirectory($folder)
        $path = Join-Path $folder 'ask.md'
        [IO.File]::WriteAllText($path, 'Say which model $ARGUMENTS')
        $script:Note = Join-Path $script:Folder 'note.txt'
        [IO.File]::WriteAllText($script:Note, 'note')
        Send-Text '?'
        Wait-Screen 'Switch the permission mode'
        Send-Key 'Escape'
        Send-Text 'one two'
        Send-Key 'Ctrl+W', 'Ctrl+Y', 'Ctrl+Y'
        Wait-Screen 'one twotwo'
        Send-Key 'Escape', 'Escape'
        Wait-Screen 'Message, or /'
        Send-Text "which model @$($script:Note)"
        Send-Key 'Enter'
        Wait-Screen 'I am mock-model'
        Wait-Screen '(?m)^ (Ready|Done)'
        Invoke-Check 'the named file is attached' {
            Assert-Equal $script:Session.messages[0].attachments[0].name 'note.txt'
        }
        Send-Key 'Escape', 'Escape'
        Wait-Screen 'Take back the last prompt'
        Send-Key 'Y'
        Wait-Screen '> which model @'
        Invoke-Check 'the chat is empty again' {
            Assert-Equal $script:Session.messages.Count 0
            Assert-Equal $script:UI.Attachments.Count 0
        }
        Send-Key 'Ctrl+C'
        Send-Text '/ask now'
        Send-Key 'Enter'
        Wait-Screen 'I am mock-model'
        Wait-Screen '(?m)^ (Ready|Done)'
        Invoke-Check 'the command file was sent' {
            Assert-Equal $script:Session.messages[0].content 'Say which model now'
        }
        $script:Quits = $true
        Send-Key 'Ctrl+D', 'Ctrl+D'
    }

    Test-Scenario 'A typed command runs and the model answers its output' {
        Send-Text '!Write-Output "which model $(40 + 2)"'
        Wait-Screen 'Enter runs this in PowerShell'
        Send-Key 'Enter'
        Wait-Screen 'I am mock-model'
        Wait-Screen '(?m)^ (Ready|Done)'
        Wait-Screen 'which model 42'
        Send-Text '!Start-Sleep 60'
        Send-Key 'Enter'
        Wait-Screen 'Running command'
        Send-Key 'Escape'
        Wait-Screen 'Stopped by the user'
        Invoke-Check 'the stopped command gets no answer' {
            Assert-Equal $script:Net.State 'Idle'
            Assert-Equal $script:Session.messages.Count 3
        }
    }

    Test-Scenario '/init turns tools on and writes AGENTS.md after approval' {
        Invoke-Check 'tools are off' { $script:Config.toolsEnabled = $false }
        Send-Text '/init'
        Send-Key 'Enter'
        Wait-Screen 'Tools are off'
        Send-Key 'Y'
        Wait-Screen 'Allow write_file'
        Invoke-Check 'nothing is written yet' {
            $script:Agents = Join-Path $script:StartFolder 'AGENTS.md'
            Assert-Equal ([IO.File]::Exists($script:Agents)) $false
        }
        # The panel ignores keys at first, so that typed text cannot approve.
        Wait-Time 800
        Send-Key 'Y'
        Wait-Screen 'The command result arrived'
        Wait-Screen '(?m)^ (Ready|Done)'
        Invoke-Check 'the file is written and loaded' {
            Assert-Equal (Get-InstructionFile) $script:Agents
            [IO.File]::Delete($script:Agents)
            [IO.File]::Delete((Get-SessionPath $script:Session.id))
        }
    }

    Test-Scenario 'Skills are used by the model after approval and by the user' {
        $script:Greet = Join-Path $script:AgentsFolder 'skills'
        $script:Greet = Join-Path $script:Greet 'greet'
        $null = [IO.Directory]::CreateDirectory($script:Greet)
        $text = "---`nname: greet`ndescription: $('Say hello. ' * 40)`n---`nSay hi."
        [IO.File]::WriteAllText((Join-Path $script:Greet 'SKILL.md'), $text)
        Send-Text '/skills'
        Send-Key 'Enter'
        Wait-Screen 'greet +\(user\) Say hello'
        Send-Key 'Escape'
        Send-Text '?'
        Wait-Screen 'Esc close'
        Send-Key 'End'
        Wait-Screen '/greet +\(user\) Say hello'
        Invoke-Check 'the help fits the window' {
            $wide = @((Get-ScreenText).Split([char]10) |
                    Where-Object { (Get-TextWidth $_) -gt 100 })
            Assert-Equal $wide.Count 0
        }
        Send-Key 'Escape'
        Send-Text 'use a skill'
        Send-Key 'Enter'
        Wait-Screen 'Allow activate_skill'
        Wait-Time 800
        Send-Key 'Y'
        Wait-Screen 'The command result arrived'
        Wait-Screen '(?m)^ (Ready|Done)'
        Send-Text '/greet Ann'
        Send-Key 'Enter'
        Wait-Screen 'This paragraph'
        Wait-Screen '(?m)^ (Ready|Done)'
        Invoke-Check 'both messages have the instructions' {
            $messages = $script:Session.messages
            Assert-Equal $messages[2].content.Contains('Say hi.') $true
            Assert-Equal $messages[4].content.EndsWith('ARGUMENTS: Ann') $true
            Assert-Equal $messages[4].skill '/greet Ann'
        }
        Send-Text '/undo'
        Send-Key 'Enter'
        Wait-Screen '> /greet Ann'
        Invoke-Check 'the skill is removed' {
            [IO.Directory]::Delete($script:Greet, $true)
            [IO.File]::Delete((Get-SessionPath $script:Session.id))
        }
    }

    Test-Scenario '/plan shows a plan that can be refused and started' {
        Send-Text '/plan make a plan'
        Send-Key 'Enter'
        Wait-Screen 'Start this plan'
        Wait-Screen 'tools on, plan mode'
        Wait-Time 800
        Send-Key 'N'
        Wait-Screen 'Turn stopped'
        Wait-Screen '1\. Add a test'
        Send-Text 'make a plan again'
        Send-Key 'Enter'
        Wait-Screen 'Start this plan'
        Wait-Time 800
        Send-Key 'Y'
        Wait-Screen 'The command result arrived'
        Wait-Screen '(?m)^ (Ready|Done)'
        Invoke-Check 'plan mode is off' {
            Assert-Equal $script:UI.PermissionMode 'default'
            [IO.File]::Delete((Get-SessionPath $script:Session.id))
        }
        Send-Key 'Shift+Tab', 'Shift+Tab'
        Wait-Screen 'tools on, plan mode'
        Send-Text '/init'
        Send-Key 'Enter'
        Wait-Screen 'leave plan mode'
    }

    Test-Scenario 'pstui asks before it loads the files of a new project' {
        $script:Trust = Join-Path $script:UserFolder 'trustedFolders.json'
        $script:Rules = [IO.File]::ReadAllText($script:Trust)
        [IO.File]::WriteAllText($script:Trust, '{}')
        $script:Agents = Join-Path $script:StartFolder 'AGENTS.md'
        [IO.File]::WriteAllText($script:Agents, 'Use tabs.')
        $script:Local = Get-SettingPath -Project
        [IO.File]::WriteAllText($script:Local, '{"systemPrompt":"theirs"}')
        Wait-Screen 'Do you trust the files'
        Wait-Screen 'AGENTS.md'
        Invoke-Check 'nothing is loaded yet' {
            Assert-Equal @(Get-InstructionFile).Count 0
            Assert-Equal $script:Session.system ''
        }
        Wait-Time 800
        Send-Key 'N'
        Wait-Screen 'Project files are not loaded'
        Send-Text '/permissions trust'
        Send-Key 'Enter'
        Wait-Screen 'Do you trust the files'
        Wait-Time 800
        Send-Key 'Y'
        Wait-Screen 'The project is trusted'
        Wait-Screen 'Restart pstui to apply'
        Invoke-Check 'the answer is saved' {
            Assert-Equal (Get-InstructionFile) $script:Agents
            $rules = ConvertFrom-JsonMap ([IO.File]::ReadAllText($script:Trust))
            Assert-Equal $rules[$script:StartFolder] 'TRUST_FOLDER'
            [IO.File]::WriteAllText($script:Trust, '{}')
        }
    }

    Test-Scenario 'A project that is trusted at startup is loaded at once' {
        Wait-Screen 'Do you trust the files'
        Wait-Time 800
        Send-Key 'Y'
        # A long path can hide the file name.
        Wait-Screen 'Using '
        Invoke-Check 'the settings are applied' {
            Assert-Equal (Get-InstructionFile) $script:Agents
            Assert-Equal $script:Session.system 'theirs'
            [IO.File]::Delete($script:Agents)
            [IO.File]::Delete($script:Local)
            [IO.File]::WriteAllText($script:Trust, $script:Rules)
        }
    }

    Test-Scenario 'The last chat of the folder can be continued' {
        $script:Options.Continue = $true
        Wait-Screen 'which model 42'
        Invoke-Check 'the chat is loaded' {
            Assert-Equal $script:Session.messages.Count 3
        }
    }

    Test-Case 'Command-line options with two dashes continue the chat' {
        $env:PSTUI_MODELS_FILE = $modelFile
        $app = Join-Path (Split-Path $PSScriptRoot) 'pstui.ps1'
        Push-Location $script:StartFolder
        try {
            $reply = '' | & $info.FileName -NoProfile -ExecutionPolicy Bypass `
                -File $app --data-path $script:Data --env-file $script:EmptyEnv `
                --model haiku --continue -p 'which model?'
        }
        finally {
            Pop-Location
            $env:PSTUI_MODELS_FILE = ''
        }
        Assert-Equal "$reply" 'I am id-haiku.'
        Assert-Equal (Get-LastSession).messages.Count 5
    }

    Test-Scenario 'An added model gets the context size that the provider reports' {
        Send-Text '/model'
        Send-Key 'Enter'
        Wait-Screen 'Add a model of Custom'
        Send-Text 'add custom'
        Send-Key 'Enter'
        Wait-Screen 'mock-sized'
        Send-Text 'sized'
        Send-Key 'Enter'
        Wait-Screen 'Custom / mock-sized'
        Invoke-Check 'the size is in the file and in use' {
            $text = [IO.File]::ReadAllText((Get-ModelFilePath))
            Assert-Equal $text.Contains('"contextWindow": 8000') $true
            Assert-Equal (Get-Provider).max_input 8000
            Assert-Equal $script:Session.messages.Count 0
        }
        Send-Text '/model mock-model'
        Send-Key 'Enter'
        Wait-Screen 'Custom / mock-model'
    }

    Test-Scenario 'A full context is compacted and the prompt or task continues' {
        Invoke-Check 'tools are on' { $script:Config.toolsEnabled = $true }
        Send-Text '/model small'
        Send-Key 'Enter'
        Wait-Screen 'First / Small'
        Send-Text 'hello'
        Send-Key 'Enter'
        Wait-Screen 'in 100/160'
        Wait-Screen '(?m)^ (Ready|Done)'
        Send-Text 'which model?'
        Send-Key 'Enter'
        Wait-Screen 'The context was almost full'
        Wait-Screen 'I am id-small'
        Wait-Screen '(?m)^ (Ready|Done)'
        Invoke-Check 'the summary and the prompt are in a new chat' {
            $messages = @($script:Session.messages |
                    Where-Object { $_.role -ne 'note' })
            Assert-Equal $messages.Count 3
            Assert-Equal $messages[0].content.EndsWith('They said hello.') $true
            Assert-Equal $messages[1].content 'which model?'
        }
        Send-Text '/clear'
        Send-Key 'Enter'
        Wait-Screen 'New chat'
        Send-Text '/init'
        Send-Key 'Enter'
        Wait-Screen 'Allow write_file'
        Wait-Time 800
        Send-Key 'Y'
        Wait-Screen 'The context was almost full'
        Wait-Screen 'in 100/160'
        Wait-Screen '(?m)^ (Ready|Done)'
        Invoke-Check 'the task continues from the summary' {
            $messages = @($script:Session.messages |
                    Where-Object { $_.role -ne 'note' })
            Assert-Equal $messages.Count 2
            $summary = $messages[0].content
            Assert-Equal $summary.EndsWith('Continue the task from here.') $true
            [IO.File]::Delete((Join-Path $script:StartFolder 'AGENTS.md'))
            $script:Config.toolsEnabled = $false
        }
        Send-Text '/model mock-model'
        Send-Key 'Enter'
        Wait-Screen 'Custom / mock-model'
    }

    if ($script:OnWindows -and $PSVersionTable.PSVersion.Major -eq 5) {
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing
        $oldText = Get-Clipboard -Raw
        Test-Scenario 'The clipboard copies replies and attaches images' {
            Send-Text 'hello'
            Send-Key 'Enter'
            Wait-Screen 'Done, \d+ tokens/s'
            Send-Text '/copy'
            Send-Key 'Enter'
            Wait-Screen 'Whole reply'
            Send-Key 'Enter'
            Wait-Screen 'Copied reply'
            Invoke-Check 'the clipboard has the reply' {
                $reply = $script:Session.messages[1].content
                Assert-Equal ([string](Get-Clipboard -Raw)) $reply
                $image = [Drawing.Bitmap]::new(4, 4)
                [Windows.Forms.Clipboard]::SetImage($image)
                $image.Dispose()
            }
            Send-Key 'Ctrl+V'
            Wait-Screen '1 attached'
        }
        if ($oldText) { Set-Clipboard -Value $oldText }
    }
    else { Write-Output 'skip  The clipboard test needs Windows PowerShell 5.1' }
}
finally {
    if (-not $mock.HasExited) { $mock.Kill() }
    $mock.Dispose()
}
Complete-Test
