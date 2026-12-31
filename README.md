# pstui-harness

A single-file, zero-dependency AI chat client and agent harness for Windows PowerShell and
any OpenAI-compatible API. No install, no admin rights. The command is `pstui`.

## Requirements

- Windows 11 with Windows PowerShell 5.1 (included in Windows)
- Windows Terminal or the Windows console, at least 40x12
- An endpoint that implements Chat Completions (`/chat/completions`)

## Start

Run `pstui.cmd` and type `/connect` to add a provider. Presets cover OpenAI, OpenRouter,
Azure OpenAI, Gemini, Anthropic, Groq, Mistral, DeepSeek, xAI, Ollama and LM Studio.
"Custom endpoint" accepts any base URL.

`/` lists all commands. `?` in an empty prompt lists all keys.

## Conventions

pstui uses the names, keys and file formats of common AI command-line tools.

| In pstui | Same as in |
|---|---|
| Models file in the format of `chatLanguageModels.json` | VS Code |
| `AGENTS.md` | Codex, OpenCode |
| `settings.json` for the user and the project, `-Settings`, `-SystemPrompt`, `-p` | Claude Code |
| `auth.json` for saved keys | Codex, OpenCode |
| `commands\*.md`, `$ARGUMENTS`, `/permissions`, `acceptEdits`, `/plan`, `/effort` | Claude Code |
| `SKILL.md`, `.agents\skills\`, `/skill-name` | Agent Skills standard and the tools that support it |
| `/connect`, `provider/model`, `/details` | OpenCode |
| `/mention` | Codex |
| Tool names and parameters, such as `read_file` and `file_path`, and `trustedFolders.json` | Gemini CLI |
| `/model`, `/new`, `/resume`, `/compact`, `/copy`, `/export`, `@path`, `!command`, `--continue`, `/init`, Esc, Ctrl+C, Ctrl+D, Ctrl+G, Ctrl+R | Several of them |

`/system`, `/params`, `/tools`, `/retry`, `/find` and `/detach` have no common equivalent.
Command-line options work with one dash or two.

## Models

`%USERPROFILE%\.pstui\chatLanguageModels.json` lists the models of all providers, in the
format of the VS Code file with that name. `/connect` and `/model` add entries to it, and
you can edit it by hand.

`/model` or Alt+P switches models, also within a chat. `/model haiku` switches by name.
Part of a name is enough if only one model matches.

```json
[
  {
    "name": "Anthropic",
    "vendor": "customendpoint",
    "apiKey": "${env:ANTHROPIC_API_KEY}",
    "models": [
      { "id": "claude-haiku-5-5", "name": "Haiku", "url": "https://api.anthropic.com/v1" },
      { "id": "claude-sonnet-5-6", "name": "Sonnet", "url": "https://api.anthropic.com/v1" }
    ]
  },
  {
    "name": "My endpoint",
    "vendor": "customendpoint",
    "apiKey": "${input:my-endpoint}",
    "models": [ { "id": "neon", "name": "Neon", "url": "https://example.com/v1" } ]
  }
]
```

"Edit the models file" in `/model` opens the file. pstui reads it again each time you open
`/model`. To share one file with VS Code, set `modelsFile` to its path. `/connect` then adds
its entries there.

| Property | Effect in pstui |
|---|---|
| `apiKey` | `${env:NAME}` reads a variable. `${input:name}` asks once and saves the key encrypted. No `apiKey` means no key. A key in plain text is refused |
| `url` | Address of the model. `/v1` is added if the version is missing. A URL that ends in `/chat/completions` is used as written. A query string is kept |
| `apiType` | Only `chat-completions`. Other models are left out with a warning |
| `toolCalling`, `vision` | `false` stops tools or images from being sent |
| `streaming` | `false` turns streaming off |
| `requestHeaders` | Extra headers. `${apiKey}` is replaced by the key |
| `modelOptions` | Fields added to every request, for example `temperature` |
| `supportsReasoningEffort` | Reasoning efforts that may be sent |
| `maxInputTokens` | Input limit of the model. Shown next to the token count, and used for automatic compaction |
| `contextWindow`, `maxOutputTokens` | Without `maxInputTokens`, the input limit is `contextWindow` minus `maxOutputTokens` |

Other properties are ignored.

## Files

| Path | Content |
|---|---|
| `pstui.cmd` | Launcher |
| `pstui.ps1` | The app |
| `tests\Test-Pstui.ps1` | Unit tests |
| `tests\Test-Integration.ps1` | Runs the whole app with scripted keys against the mock server |
| `tests\Common.ps1` | Helpers of both test scripts |
| `tests\Start-MockServer.ps1` | Fake API on this computer, to try pstui without a key |
| `data\` | Created on first start: chats, attachments, log |
| `%USERPROFILE%\.pstui\settings.json` | User settings |
| `%USERPROFILE%\.pstui\chatLanguageModels.json` | Models of all providers |
| `%USERPROFILE%\.pstui\auth.json` | API keys, encrypted |
| `%USERPROFILE%\.pstui\trustedFolders.json` | Projects that you trust |
| `%USERPROFILE%\.pstui\AGENTS.md` | Instructions for every project |
| `%USERPROFILE%\.pstui\commands\` | Custom commands |
| `%USERPROFILE%\.agents\skills\`, `%USERPROFILE%\.pstui\skills\` | Skills |
| `.pstui\settings.json` | Project settings, in the folder that pstui starts in |
| `.pstui\commands\` | Custom commands of the project |
| `.agents\skills\`, `.pstui\skills\` | Skills of the project |

If the folder is read-only, `data` moves to `%USERPROFILE%\.pstui\data`.
`-DataPath <folder>` selects another place.

## Settings

A source higher in this list wins. `params` are combined one by one.

1. Command line: `-Model`, `-SystemPrompt`
2. Environment variables: `PSTUI_` and the setting name, for example `PSTUI_SYSTEM_PROMPT`
   for `systemPrompt`
3. Env file, with the same names
4. `-Settings <path>` or `PSTUI_SETTINGS`
5. Project settings
6. User settings
7. Defaults

Changes made in the app are saved to the user settings. A source above them still wins on
the next start. `/status` lists the files that are loaded.

| Setting | Default | Meaning |
|---|---|---|
| `model` | first model | Name, id or `provider/model` |
| `modelsFile` | `chatLanguageModels.json` | Path of the models file |
| `systemPrompt` | | System prompt for new chats |
| `params` | | `temperature`, `top_p`, `max_tokens`, `reasoning_effort`, `seed`, as named in the API |
| `theme` | `dark` | `dark`, `light`, `contrast` or `mono` |
| `verbose` | `false` | Show reasoning and full tool output |
| `toolsEnabled` | `false` | Local tools |
| `loadAgents` | `true` | Load `AGENTS.md` |
| `autoCompactEnabled` | `true` | Compact long chats automatically |
| `maxTurns` | 25 | Tool rounds for one prompt before pstui asks to continue |
| `responseTimeout` | 300 | Seconds without data before a request fails |

Project settings may contain only `model`, `systemPrompt` and `params`. Other
settings there are ignored with a warning, because a downloaded project could otherwise
send your key to another address or turn on tools.

```json
{ "model": "Anthropic/Haiku", "params": { "temperature": 0.2 } }
```

### Trusted projects

When you start pstui in a project that has settings, `AGENTS.md`, commands or skills, or go
there with `/cd`, it asks whether you trust the project before it loads them. A project is
the Git repository that contains the working directory, or the working directory itself.

Without trust, you can still chat and use the tools, but pstui loads nothing from the
project, and `acceptEdits` is not available. `/permissions trust` asks again. `-p` never
asks. It skips the files of a project that is not trusted, and says so.

The answers are in `%USERPROFILE%\.pstui\trustedFolders.json`, in the format of Gemini CLI:

```json
{ "C:\\work\\app": "TRUST_FOLDER", "C:\\downloads\\demo": "DO_NOT_TRUST" }
```

A rule also applies to the folders below it, and the longest path wins. `TRUST_PARENT` trusts
the folder that contains the path. Trust in your home folder, or in a folder above it, does
not apply to the folders below it.

### Links in projects

If a project's settings, `AGENTS.md`, command or skill is a link, pstui follows it only if it
stays in the project. It skips the others and shows a warning.

### AGENTS.md

These files are added after the system prompt, in this order:

1. `%USERPROFILE%\.pstui\AGENTS.md`
2. `AGENTS.md` in each folder from the root of the Git repository down to the working
   directory. Outside a repository, only the one in the working directory. A repository in
   your home folder itself does not count for the folders below it

pstui reads them again for every request, so edits apply at once.

`/init` lets the model read the project and write or improve `AGENTS.md` in the working
directory. It needs tools and, in `default` mode, asks before it saves the file.
`/init <focus>` adds your own remarks.

### Custom commands

A Markdown file in a `commands` folder is a command. `commands\review.md` becomes
`/review`, and `commands\git\log.md` becomes `/git:log`.

```
---
description: Review a file
argument-hint: <file>
---
Review $ARGUMENTS for bugs. Follow @docs/style.md.
```

Without `$ARGUMENTS`, the arguments are added at the end. pstui reads the files at startup
and after `/cd`. In these files, `@path` works only for files in the working directory.

### Skills

A skill is a folder with a `SKILL.md`, in the [Agent Skills](https://agentskills.io) format:

```
---
name: release-notes
description: Write release notes. Use when the user asks for a changelog.
---
Read the commits since the last tag. Follow references/style.md.
```

With tools on, the model sees the name and description of each skill, and gets the
instructions with `activate_skill` when a task needs them. pstui asks first. The model can
then read the other files of the skill without asking, until exit or `/cd`. Scripts of a
skill run as commands and always ask.

`/release-notes <text>` uses a skill directly, also with tools off. `/skills` lists all
skills and loads new ones. With `disable-model-invocation: true` in the front matter, only
you can use the skill.

Links in your own skill folders are followed. To use a skill from another place in every
project, link it in `%USERPROFILE%\.agents\skills\`.

If two skills have the same name, a project's skill wins over yours, and `.agents` wins over
`.pstui`. A skill wins over a custom command. Built-in commands win over both. The
command list shows `(user)` or `(project)` before the description of a skill or command.

## API keys

| `apiKey` in the models file | Behavior |
|---|---|
| `${input:name}` | Asked once, then saved in `auth.json`, encrypted with Windows DPAPI. Only the same Windows user on the same computer can decrypt it |
| `${env:NAME}` | Read from an environment variable, then from an env file |

`/connect` creates these entries. `/login` replaces a key. A key entered for an environment
variable is kept only until exit. On another computer, pstui asks for encrypted keys again.

### Env files

pstui loads `.env` from its own folder at startup. `-EnvFile <path>` loads another file
instead, for example `-EnvFile .env.work`.

```
# One NAME=value per line. Quotes are optional.
OPENAI_API_KEY=your-key
```

- An environment variable wins over the same name in the file.
- Values are only used as API keys and `PSTUI_` settings. Commands that the model runs do
  not inherit them.
- A project's `.env` is not loaded by itself. Use `-EnvFile .env`.
- Values are literal. Variables such as `$NAME` are not expanded.
- The file is plain text. `.gitignore` excludes `.env*`.

Chats are stored as plain text. pstui does not follow HTTP redirects, so an endpoint
cannot forward the key to another host.

## Tools

`/tools` lets the model use files and commands. Tools are off by default.

| Action | `default` | `acceptEdits` | `plan` |
|---|---|---|---|
| List, find, read or search files in the working directory | Allowed | Allowed | Allowed |
| Write or edit in the working directory | Asks | Allowed | No |
| Change files in `.git`, `.pstui`, `.agents` or `.vscode` | Asks | Asks | No |
| Read a path outside the working directory, any link, or any `.env*` file | Asks | Asks | Asks |
| Change a path outside the working directory, any link, or any `.env*` file | Asks | Asks | No |
| Run a PowerShell command | Asks | Asks | No |

Shift+Tab or `/permissions` switches the mode. It returns to `default` on exit and after
`/cd`.

`/plan <prompt>` switches to `plan` and sends the prompt. When the plan is ready, pstui
shows it. Y starts the work in `default`, A starts it in `acceptEdits`, and N stays in
`plan`, so that you can say what to change. If the model writes the plan as a normal reply,
leave the mode with Shift+Tab and tell it to start.

Searches skip `.env*` files, the file given with `-EnvFile`, links, and folders such as
`node_modules`, `bin` and `obj`.

The working directory is the folder that pstui was started from. `/cd <path>` changes it.
File content that a tool reads is sent to the provider. Commands run with your own
permissions and are not sandboxed.

## Long chats

`/compact` asks the model for a summary and continues in a new chat that starts with it. The
original chat stays in `/resume`. `/compact <focus>` tells the model what to keep.

pstui does this by itself before a request that would use 90% of the model's input limit,
also between tool calls, and then continues with your prompt or the task. This needs
`maxInputTokens` or `contextWindow` in the models file. It does not apply to `-p`.

`/connect` and `/model` save `contextWindow` and `maxOutputTokens` when the provider's model
list reports them. They tell you when the context size is missing. They also tell you when
the output limit is left out, because more than half of the context window would leave too
little room for input. For a local server, check that the values match the size the model
runs with.

## Files in prompts

`@path` adds a text file or image to the prompt, and `@"path with spaces"` does the same.
Tab completes the path. Env files and network paths are not added this way. Use
`/mention <path>` for those.

## Shell commands

`!command` runs a PowerShell command in the working directory, for example `!git status`.
It needs no approval, because you typed it. The command and its output are added to the
chat, and the model answers. Esc stops the command. Commands cannot ask for input. A space
before `!` sends the text as a normal prompt.

## Command line

```powershell
.\pstui.cmd "Explain this project"
.\pstui.cmd -p "Explain the error in @build.log" -m haiku
Get-Content .\notes.txt | .\pstui.cmd -p "Summarize this"
.\pstui.cmd --continue
```

The first form opens the app and sends the prompt. `-p` prints the reply and exits.
`--continue` or `-c` opens the newest chat of the current folder. With `-p`, it adds the
prompt and the reply to that chat. Without it, `-p` saves no chat.

The reply goes to standard output as UTF-8. The exit code is 1 after an error. Settings
and `AGENTS.md` apply as in the full-screen app.

## Tests

The tests need no API key and use temporary settings and data.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Test-Pstui.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Test-Integration.ps1
```

The integration tests take about a minute. They use the clipboard: text in it is restored,
other content is lost.

To try pstui by hand without a key, start `tests\Start-MockServer.ps1` and use
`/connect` with "Custom endpoint" and the base URL and key that it prints.

## License

[Apache-2.0](LICENSE)
