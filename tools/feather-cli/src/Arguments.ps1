$script:FeatherCliVersion = '0.16.0'

function Get-FeatherCliVersion {
    return $script:FeatherCliVersion
}

function Get-FeatherCliHelpText {
    param([string]$Command)
    switch ($Command) {
        'generate' {
            return @'
Feather Generate

Usage:
  feather generate <input.goose> [--out <output.goose|directory>] [--force]
  feather generate --help

Writes a transformed root source and a generated dispatcher module using the
Feather Generator. The original source is never modified.

Options:
  --out <path>      Generated root file or output directory
  --force           Overwrite unrelated output files
  --help, -h        Show this help

Compile the generated root with Goose or use `feather build` / `feather run`.
Direct `goose build app.goose` does not run the generator.
'@
        }
        'check' {
            return @'
Feather Check

Usage:
  feather check <input.goose> [options] [-- <extra goose args...>]

Generates into a temporary staging area, runs `goose check`, and removes
temporary artifacts. The original source and sidecar are never modified.

Options:
  --help, -h          Show this help
  --goose <path>      Goose compiler executable (default: FEATHER_GOOSE, then goose on PATH)
  --cc <compiler>     C compiler passed to Goose (or GOOSE_CC)
  -O0|-O1|-O2, --debug, -g, --stats, --color, --diagnostics, --offline,
  -D, --stdlib, --update, --stack-reserve, --no-bce, --bce-lines, --specs,
  --stacks, -v        Goose compiler options passed through
  --                  Pass remaining arguments verbatim to goose check
'@
        }
        'build' {
            return @'
Feather Build

Usage:
  feather build <input.goose> [options] [-- <extra goose args...>]

Generates, compiles with `goose build`, preserves the executable, and removes
temporary generated artifacts. `.build` sidecar settings and relative paths are
preserved.

Options:
  --help, -h          Show this help
  --out <exe>, -o <exe>
                      Executable output path (overwrites an explicitly named file)
  --goose <path>      Goose compiler executable (default: FEATHER_GOOSE, then goose on PATH)
  --cc <compiler>     C compiler passed to Goose (or GOOSE_CC)
  -O0|-O1|-O2, --debug, -g, --stats, --color, --diagnostics, --offline,
  -D, --stdlib, --update, --stack-reserve, --no-bce, --bce-lines, --specs,
  --stacks, --standalone, -v
                      Goose compiler options passed through
  --                  Pass remaining arguments verbatim to goose build
'@
        }
        'run' {
            return @'
Feather Run

Usage:
  feather run <input.goose> [options] [-- <application args...>]

Generates, compiles with `goose build` into a temporary executable, executes
it with inherited standard streams, returns the application exit code, and
removes temporary artifacts.

Options:
  --help, -h          Show this help
  --goose <path>      Goose compiler executable (default: FEATHER_GOOSE, then goose on PATH)
  --cc <compiler>     C compiler passed to Goose (or GOOSE_CC)
  -O0|-O1|-O2, --debug, -g, --stats, --color, --diagnostics, --offline,
  -D, --stdlib, --update, --stack-reserve, --no-bce, --bce-lines, --specs,
  --stacks, -v        Goose compiler options passed through
  --                  Everything after this is passed to the application
'@
        }
        default {
            return @'
Feather CLI 0.16.0

Usage:
  feather <command> <input.goose> [options]
  feather --help
  feather --version

Commands:
  generate  Write generated Goose source beside the input
  check     Generate and typecheck an application without building
  build     Generate and build an executable
  run       Generate, build, and execute an application

Run `feather <command> --help` for command options.
Goose compiler discovery: --goose <path>, then FEATHER_GOOSE, then goose on PATH.
Goose versions: Feather is verified only with Goose v2026.6; other versions are rejected.

Direct `goose build app.goose` does not run the Feather Generator. Use
`feather build app.goose` or generate first with `feather generate app.goose`.
'@
        }
    }
}

function New-FeatherCliUsageError {
    param([Parameter(Mandatory)][string]$Message)
    throw [System.ArgumentException]::new($Message)
}

function Get-FeatherOptionValue {
    param(
        [Parameter(Mandatory)][string[]]$Arguments,
        [Parameter(Mandatory)][int]$Index,
        [Parameter(Mandatory)][string]$Option,
        [Parameter(Mandatory)][string]$Command
    )
    if ($Index + 1 -ge $Arguments.Count) {
        New-FeatherCliUsageError -Message "feather ${Command}: $Option requires a value"
    }
    return $Arguments[$Index + 1]
}

function ConvertFrom-FeatherCliArguments {
    param(
        [AllowEmptyCollection()][string[]]$Arguments = @()
    )
    $list = @($Arguments)
    if ($list.Count -eq 0) {
        New-FeatherCliUsageError -Message 'feather: a command is required; run `feather --help` for usage.'
    }

    $first = $list[0]
    if ($first -eq '--help' -or $first -eq '-h' -or $first -eq 'help') {
        $helpCommand = $null
        if ($first -eq 'help' -and $list.Count -gt 1) {
            $helpCommand = $list[1]
            if ($helpCommand -notin @('generate', 'check', 'build', 'run')) {
                New-FeatherCliUsageError -Message "feather: unknown command '$helpCommand'"
            }
        }
        return [pscustomobject]@{
            Action = 'Help'
            Command = $helpCommand
        }
    }
    if ($first -eq '--version') {
        if ($list.Count -gt 1) {
            New-FeatherCliUsageError -Message "feather: --version does not accept arguments (got '$($list[1])')"
        }
        return [pscustomobject]@{
            Action = 'Version'
            Command = $null
        }
    }
    if ($first.StartsWith('-')) {
        New-FeatherCliUsageError -Message "feather: unknown option '$first'; run 'feather --help' for usage."
    }
    $command = $first
    if ($command -notin @('generate', 'check', 'build', 'run')) {
        New-FeatherCliUsageError -Message "feather: unknown command '$command'; expected generate, check, build, or run."
    }

    $rest = @()
    if ($list.Count -gt 1) {
        $rest = @($list[1..($list.Count - 1)])
    }

    if ($command -eq 'generate') {
        $inputPath = $null
        $outputPath = $null
        $force = $false
        $index = 0
        while ($index -lt $rest.Count) {
            $arg = $rest[$index]
            if ($arg -eq '--help' -or $arg -eq '-h') {
                return [pscustomobject]@{ Action = 'Help'; Command = 'generate' }
            }
            if ($arg -eq '--force') {
                $force = $true
                $index += 1
                continue
            }
            if ($arg -eq '--out') {
                if ($null -ne $outputPath) {
                    New-FeatherCliUsageError -Message 'feather generate: --out may be given only once'
                }
                $outputPath = Get-FeatherOptionValue -Arguments $rest -Index $index -Option '--out' -Command 'generate'
                $index += 2
                continue
            }
            if ($arg.StartsWith('--out=')) {
                if ($null -ne $outputPath) {
                    New-FeatherCliUsageError -Message 'feather generate: --out may be given only once'
                }
                $outputPath = $arg.Substring(6)
                if ([string]::IsNullOrWhiteSpace($outputPath)) {
                    New-FeatherCliUsageError -Message 'feather generate: --out requires a path'
                }
                $index += 1
                continue
            }
            if ($arg -eq '--') {
                New-FeatherCliUsageError -Message "feather generate: '--' is not supported; use --out <path>."
            }
            if ($arg.StartsWith('-')) {
                New-FeatherCliUsageError -Message "feather generate: unknown option '$arg'"
            }
            if ($null -ne $inputPath) {
                New-FeatherCliUsageError -Message "feather generate: exactly one input source file is supported; got '$inputPath' and '$arg'"
            }
            $inputPath = $arg
            $index += 1
        }
        if ($null -eq $inputPath) {
            New-FeatherCliUsageError -Message 'feather generate: input file is required'
        }
        return [pscustomobject]@{
            Action = 'Command'
            Command = 'generate'
            Input = $inputPath
            OutputPath = $outputPath
            Force = $force
        }
    }

    $allowedBoolean = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($opt in @('-O0', '-O1', '-O2', '--debug', '-g', '--debug-info', '--stats', '--offline', '--update', '--no-bce', '--bce-lines', '--specs', '--stacks', '-v')) {
        [void]$allowedBoolean.Add($opt)
    }
    if ($command -eq 'build') {
        [void]$allowedBoolean.Add('--standalone')
    }
    $allowedValue = @('--color', '--diagnostics', '--stdlib', '--stack-reserve')

    $inputPath = $null
    $goosePath = $null
    $outputPath = $null
    $ccSeen = $false
    $gooseArguments = [System.Collections.Generic.List[string]]::new()
    $afterSeparator = [System.Collections.Generic.List[string]]::new()
    $sawSeparator = $false
    $index = 0
    while ($index -lt $rest.Count) {
        $arg = $rest[$index]
        if ($sawSeparator) {
            $afterSeparator.Add($arg)
            $index += 1
            continue
        }
        if ($arg -eq '--') {
            $sawSeparator = $true
            $index += 1
            continue
        }
        if ($arg -eq '--help' -or $arg -eq '-h') {
            return [pscustomobject]@{ Action = 'Help'; Command = $command }
        }
        if ($arg -eq '--goose' -or $arg.StartsWith('--goose=')) {
            if ($null -ne $goosePath) {
                New-FeatherCliUsageError -Message "feather ${command}: --goose may be given only once"
            }
            if ($arg -eq '--goose') {
                $goosePath = Get-FeatherOptionValue -Arguments $rest -Index $index -Option '--goose' -Command $command
                $index += 2
            } else {
                $goosePath = $arg.Substring(8)
                if ([string]::IsNullOrWhiteSpace($goosePath)) {
                    New-FeatherCliUsageError -Message "feather ${command}: --goose requires a path"
                }
                $index += 1
            }
            continue
        }
        if ($arg -eq '--cc' -or $arg.StartsWith('--cc=')) {
            if ($ccSeen) {
                New-FeatherCliUsageError -Message "feather ${command}: --cc may be given only once"
            }
            $ccValue = $null
            if ($arg -eq '--cc') {
                $ccValue = Get-FeatherOptionValue -Arguments $rest -Index $index -Option '--cc' -Command $command
                $index += 2
            } else {
                $ccValue = $arg.Substring(5)
                if ([string]::IsNullOrWhiteSpace($ccValue)) {
                    New-FeatherCliUsageError -Message "feather ${command}: --cc requires a value"
                }
                $index += 1
            }
            $ccSeen = $true
            $gooseArguments.Add('--cc')
            $gooseArguments.Add($ccValue)
            continue
        }
        if ($command -eq 'build' -and ($arg -eq '--out' -or $arg -eq '-o' -or $arg.StartsWith('--out=') -or $arg.StartsWith('-o='))) {
            if ($null -ne $outputPath) {
                New-FeatherCliUsageError -Message 'feather build: output path may be given only once'
            }
            if ($arg -eq '--out' -or $arg -eq '-o') {
                $outputPath = Get-FeatherOptionValue -Arguments $rest -Index $index -Option $arg -Command $command
                $index += 2
            } else {
                $equals = $arg.IndexOf('=')
                $outputPath = $arg.Substring($equals + 1)
                if ([string]::IsNullOrWhiteSpace($outputPath)) {
                    New-FeatherCliUsageError -Message "feather build: $arg requires a path"
                }
                $index += 1
            }
            continue
        }
        if ($allowedBoolean.Contains($arg)) {
            $gooseArguments.Add($arg)
            $index += 1
            continue
        }
        if ($arg -eq '-D') {
            $defineValue = Get-FeatherOptionValue -Arguments $rest -Index $index -Option '-D' -Command $command
            $gooseArguments.Add('-D')
            $gooseArguments.Add($defineValue)
            $index += 2
            continue
        }
        if ($arg.StartsWith('-D') -and $arg.Length -gt 2) {
            $gooseArguments.Add($arg)
            $index += 1
            continue
        }
        $matchedValue = $null
        foreach ($option in $allowedValue) {
            if ($arg -eq $option -or $arg.StartsWith($option + '=')) {
                $matchedValue = $option
                break
            }
        }
        if ($null -ne $matchedValue) {
            if ($arg -eq $matchedValue) {
                $value = Get-FeatherOptionValue -Arguments $rest -Index $index -Option $matchedValue -Command $command
                $gooseArguments.Add($matchedValue)
                $gooseArguments.Add($value)
                $index += 2
            } else {
                $value = $arg.Substring($matchedValue.Length + 1)
                if ([string]::IsNullOrWhiteSpace($value)) {
                    New-FeatherCliUsageError -Message "feather ${command}: $matchedValue requires a value"
                }
                $gooseArguments.Add($matchedValue)
                $gooseArguments.Add($value)
                $index += 1
            }
            continue
        }
        if ($arg.StartsWith('-')) {
            New-FeatherCliUsageError -Message "feather ${command}: unknown option '$arg'"
        }
        if ($null -ne $inputPath) {
            New-FeatherCliUsageError -Message "feather ${command}: exactly one input source file is supported; got '$inputPath' and '$arg'"
        }
        $inputPath = $arg
        $index += 1
    }

    if ($null -eq $inputPath) {
        New-FeatherCliUsageError -Message "feather ${command}: input file is required"
    }

    $result = [ordered]@{
        Action = 'Command'
        Command = $command
        Input = $inputPath
        GoosePath = $goosePath
        GooseArguments = $gooseArguments.ToArray()
        ExtraGooseArguments = @()
        ApplicationArguments = @()
    }
    if ($command -eq 'build') {
        $result.OutputPath = $outputPath
    }
    if ($command -eq 'run') {
        $result.ApplicationArguments = $afterSeparator.ToArray()
    } else {
        $result.ExtraGooseArguments = $afterSeparator.ToArray()
    }
    return [pscustomobject]$result
}
