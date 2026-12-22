function Get-FeatherDisplayPath {
    param(
        [Parameter(Mandatory)][string]$FullPath,
        [string]$BaseDirectory
    )
    if (-not $BaseDirectory) {
        $BaseDirectory = (Get-Location).ProviderPath
    }
    try {
        $relative = [System.IO.Path]::GetRelativePath($BaseDirectory, $FullPath)
        if ($relative -eq '.') {
            $relative = [System.IO.Path]::GetFileName($FullPath)
        }
        return $relative.Replace('\', '/')
    } catch {
        return $FullPath.Replace('\', '/')
    }
}

function Resolve-FeatherPath {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$BaseDirectory
    )
    if (-not $BaseDirectory) {
        $BaseDirectory = (Get-Location).ProviderPath
    }
    if ([System.IO.Path]::IsPathRooted($Path)) {
        return [System.IO.Path]::GetFullPath($Path)
    }
    return [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($BaseDirectory, $Path))
}

function Get-GooseRoutePatternError {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Pattern)
    if ($Pattern.Length -eq 0 -or $Pattern[0] -ne [char]47) {
        return "route pattern '$Pattern' must start with '/'."
    }
    if ($Pattern.Length -gt 2048) {
        return "route pattern '$Pattern' exceeds 2048 bytes."
    }
    for ($i = 0; $i -lt $Pattern.Length; $i++) {
        $code = [int]$Pattern[$i]
        if ($code -eq 63) {
            return "route pattern '$Pattern' cannot contain '?'; query strings are matched separately."
        }
        if ($code -lt 33 -or $code -gt 126) {
            return 'route path may contain only printable ASCII bytes (33..126) and no ? character.'
        }
    }
    if ($Pattern -eq '/') {
        return $null
    }

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $paramCount = 0
    $pos = 1
    while ($true) {
        $end = $pos
        while ($end -lt $Pattern.Length -and $Pattern[$end] -ne [char]47) {
            $end += 1
        }
        $segmentLen = $end - $pos
        if ($segmentLen -eq 0) {
            if ($pos -ne $Pattern.Length) {
                return "route pattern '$Pattern' contains an empty segment; only '/' or a single trailing slash is allowed."
            }
        } elseif ($Pattern[$pos] -eq [char]58) {
            $nameLen = $segmentLen - 1
            if ($nameLen -lt 1 -or $nameLen -gt 32) {
                return "route pattern '$Pattern' has a parameter name that is not 1-32 characters long."
            }
            for ($ni = $pos + 1; $ni -lt $end; $ni++) {
                $ch = [int]$Pattern[$ni]
                $valid = ($ch -ge 48 -and $ch -le 57) -or ($ch -ge 65 -and $ch -le 90) -or ($ch -ge 97 -and $ch -le 122) -or $ch -eq 95
                if (-not $valid) {
                    return "route pattern '$Pattern' has a parameter name with characters other than ASCII letters, digits, and '_'."
                }
            }
            $name = $Pattern.Substring($pos + 1, $nameLen)
            if (-not $seen.Add($name)) {
                return "route pattern '$Pattern' repeats parameter ':$name'; parameter names must be unique per route."
            }
            if ($paramCount -ge 8) {
                return "route pattern '$Pattern' has more than 8 parameters."
            }
            $paramCount += 1
        }
        if ($end -eq $Pattern.Length) {
            break
        }
        $pos = $end + 1
    }
    return $null
}

function Get-GooseRoutePatternShape {
    param([Parameter(Mandatory)][string]$Pattern)
    if ($Pattern -eq '/') {
        return '/'
    }
    $segments = [System.Collections.Generic.List[string]]::new()
    $pos = 1
    while ($true) {
        $end = $pos
        while ($end -lt $Pattern.Length -and $Pattern[$end] -ne [char]47) {
            $end += 1
        }
        $segment = $Pattern.Substring($pos, $end - $pos)
        if ($segment.Length -gt 0 -and $segment[0] -eq [char]58) {
            $segments.Add(':')
        } else {
            $segments.Add($segment)
        }
        if ($end -eq $Pattern.Length) {
            break
        }
        $pos = $end + 1
    }
    return '/' + ($segments -join '/')
}

function Get-GooseDepthInfo {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Tokens,
        [Parameter(Mandatory)][string]$SourcePath
    )
    $count = $Tokens.Count
    $braceBefore = [int[]]::new($count)
    $parenBefore = [int[]]::new($count)
    $bracketBefore = [int[]]::new($count)
    $braceMatch = [int[]]::new($count)
    $parenMatch = [int[]]::new($count)
    $bracketMatch = [int[]]::new($count)
    for ($i = 0; $i -lt $count; $i++) {
        $braceMatch[$i] = -1
        $parenMatch[$i] = -1
        $bracketMatch[$i] = -1
    }

    $brace = 0
    $paren = 0
    $bracket = 0
    $braceStack = [System.Collections.Generic.Stack[int]]::new()
    $parenStack = [System.Collections.Generic.Stack[int]]::new()
    $bracketStack = [System.Collections.Generic.Stack[int]]::new()

    for ($i = 0; $i -lt $count; $i++) {
        $token = $Tokens[$i]
        $braceBefore[$i] = $brace
        $parenBefore[$i] = $paren
        $bracketBefore[$i] = $bracket
        switch -CaseSensitive ($token.Text) {
            '{' {
                $braceStack.Push($i)
                $brace += 1
            }
            '}' {
                if ($braceStack.Count -eq 0) {
                    Throw-FeatherDiagnostic -Path $SourcePath -Line $token.Line -Column $token.Column -Message "unmatched '}'"
                }
                $open = $braceStack.Pop()
                $braceMatch[$open] = $i
                $braceMatch[$i] = $open
                $brace -= 1
            }
            '(' {
                $parenStack.Push($i)
                $paren += 1
            }
            ')' {
                if ($parenStack.Count -eq 0) {
                    Throw-FeatherDiagnostic -Path $SourcePath -Line $token.Line -Column $token.Column -Message "unmatched ')'"
                }
                $open = $parenStack.Pop()
                $parenMatch[$open] = $i
                $parenMatch[$i] = $open
                $paren -= 1
            }
            '[' {
                $bracketStack.Push($i)
                $bracket += 1
            }
            ']' {
                if ($bracketStack.Count -eq 0) {
                    Throw-FeatherDiagnostic -Path $SourcePath -Line $token.Line -Column $token.Column -Message "unmatched ']'"
                }
                $open = $bracketStack.Pop()
                $bracketMatch[$open] = $i
                $bracketMatch[$i] = $open
                $bracket -= 1
            }
        }
    }

    if ($braceStack.Count -gt 0) {
        $idx = $braceStack.Peek()
        $token = $Tokens[$idx]
        Throw-FeatherDiagnostic -Path $SourcePath -Line $token.Line -Column $token.Column -Message "unclosed '{'"
    }
    if ($parenStack.Count -gt 0) {
        $idx = $parenStack.Peek()
        $token = $Tokens[$idx]
        Throw-FeatherDiagnostic -Path $SourcePath -Line $token.Line -Column $token.Column -Message "unclosed '('"
    }
    if ($bracketStack.Count -gt 0) {
        $idx = $bracketStack.Peek()
        $token = $Tokens[$idx]
        Throw-FeatherDiagnostic -Path $SourcePath -Line $token.Line -Column $token.Column -Message "unclosed '['"
    }

    return [pscustomobject]@{
        BraceBefore = $braceBefore
        ParenBefore = $parenBefore
        BracketBefore = $bracketBefore
        BraceMatch = $braceMatch
        ParenMatch = $parenMatch
        BracketMatch = $bracketMatch
    }
}

function Read-GooseDeclarationName {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Tokens,
        [Parameter(Mandatory)][int]$FnIndex
    )
    $k = $FnIndex + 1
    if ($k -ge $Tokens.Count) {
        return $null
    }
    $hasExplicit = $false
    $namespace = $null
    if ($Tokens[$k].Text -eq '::') {
        $hasExplicit = $true
        $namespace = ''
        $k += 1
        if ($k -ge $Tokens.Count -or $Tokens[$k].Kind -ne 'Identifier') {
            return $null
        }
        $name = $Tokens[$k].Text
        $k += 1
        return [pscustomobject]@{
            HasExplicitNamespace = $hasExplicit
            Namespace = $namespace
            Name = $name
            FnIndex = $FnIndex
            LastIndex = $k - 1
            NextIndex = $k
        }
    }
    if ($Tokens[$k].Kind -ne 'Identifier') {
        return $null
    }
    $first = $Tokens[$k].Text
    $k += 1
    if ($k + 1 -lt $Tokens.Count -and $Tokens[$k].Text -eq '::' -and $Tokens[$k + 1].Kind -eq 'Identifier') {
        $hasExplicit = $true
        $namespace = $first
        $name = $Tokens[$k + 1].Text
        $k += 2
    } else {
        $name = $first
    }
    return [pscustomobject]@{
        HasExplicitNamespace = $hasExplicit
        Namespace = $namespace
        Name = $name
        FnIndex = $FnIndex
        LastIndex = $k - 1
        NextIndex = $k
    }
}

function Get-GooseFileSummary {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Tokens,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Depth,
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$FullPath
    )
    $functions = [System.Collections.Generic.List[object]]::new()
    $imports = [System.Collections.Generic.List[object]]::new()
    $aliases = @{}
    $fileNamespace = ''
    $count = $Tokens.Count
    $i = 0

    while ($i -lt $count) {
        $token = $Tokens[$i]
        if ($Depth.BraceBefore[$i] -ne 0) {
            $i += 1
            continue
        }
        if ($token.Text -ceq 'namespace') {
            if ($i + 2 -lt $count -and $Tokens[$i + 1].Kind -eq 'Identifier' -and $Tokens[$i + 2].Text -eq ';') {
                $fileNamespace = $Tokens[$i + 1].Text
                $i += 3
                continue
            }
            if ($i + 4 -lt $count -and $Tokens[$i + 1].Kind -eq 'Identifier' -and $Tokens[$i + 2].Text -eq '=' -and $Tokens[$i + 3].Kind -eq 'Identifier' -and $Tokens[$i + 4].Text -eq ';') {
                $aliases[$Tokens[$i + 1].Text] = $Tokens[$i + 3].Text
                $i += 5
                continue
            }
            Throw-FeatherDiagnostic -Path $SourcePath -Line $token.Line -Column $token.Column -Message 'unsupported namespace declaration'
        }
        if ($token.Text -ceq 'import') {
            $start = $i
            $end = $i + 1
            while ($end -lt $count -and $Tokens[$end].Text -ne ';') {
                if ($Depth.BraceBefore[$end] -ne 0) {
                    Throw-FeatherDiagnostic -Path $SourcePath -Line $token.Line -Column $token.Column -Message 'malformed import statement'
                }
                $end += 1
            }
            if ($end -ge $count) {
                Throw-FeatherDiagnostic -Path $SourcePath -Line $token.Line -Column $token.Column -Message 'malformed import statement' -Reason 'expected ;'
            }
            $body = @()
            if ($end -gt $i + 1) {
                $body = $Tokens[($i + 1)..($end - 1)]
            }
            if ($body.Count -eq 0) {
                Throw-FeatherDiagnostic -Path $SourcePath -Line $token.Line -Column $token.Column -Message 'malformed import statement'
            }
            $fromIdx = -1
            for ($k = 0; $k -lt $body.Count; $k++) {
                if ($body[$k].Text -ceq 'from') {
                    $fromIdx = $k
                    break
                }
            }
            if ($fromIdx -ge 0) {
                if ($fromIdx -lt 1 -or $fromIdx + 1 -ge $body.Count) {
                    Throw-FeatherDiagnostic -Path $SourcePath -Line $token.Line -Column $token.Column -Message 'malformed package import'
                }
                if ($body[0].Kind -ne 'Identifier') {
                    Throw-FeatherDiagnostic -Path $SourcePath -Line $body[0].Line -Column $body[0].Column -Message 'malformed package import'
                }
                $sourceToken = $body[$fromIdx + 1]
                if ($sourceToken.Kind -ne 'String' -or $fromIdx + 2 -ne $body.Count) {
                    Throw-FeatherDiagnostic -Path $SourcePath -Line $sourceToken.Line -Column $sourceToken.Column -Message 'malformed package import' -Reason 'package source must be one string literal.'
                }
                $imports.Add([pscustomobject]@{
                    Kind = 'Package'
                    Name = $body[0].Text
                    SourceText = $sourceToken.Text
                    SourceValue = Get-GooseStringValue -Literal $sourceToken.Text
                    SourceToken = $sourceToken
                    Line = $token.Line
                    Column = $token.Column
                    FilePath = $FullPath
                })
            } else {
                $pathBuilder = [System.Text.StringBuilder]::new()
                $valid = $true
                foreach ($part in $body) {
                    if ($part.Kind -eq 'Identifier' -or $part.Text -eq '.') {
                        [void]$pathBuilder.Append($part.Text)
                    } else {
                        $valid = $false
                        break
                    }
                }
                if (-not $valid -or $pathBuilder.Length -eq 0) {
                    Throw-FeatherDiagnostic -Path $SourcePath -Line $token.Line -Column $token.Column -Message 'malformed import statement'
                }
                $modulePath = $pathBuilder.ToString()
                $imports.Add([pscustomobject]@{
                    Kind = 'Module'
                    Path = $modulePath
                    Relative = $modulePath.StartsWith('.')
                    Line = $token.Line
                    Column = $token.Column
                    FilePath = $FullPath
                })
            }
            $i = $end + 1
            continue
        }
        if ($token.Text -ceq 'fn') {
            $decl = Read-GooseDeclarationName -Tokens $Tokens -FnIndex $i
            if ($null -ne $decl) {
                $namespace = if ($decl.HasExplicitNamespace) { $decl.Namespace } else { $fileNamespace }
                $qualified = if ($namespace) { "${namespace}::$($decl.Name)" } else { $decl.Name }
                $functions.Add([pscustomobject]@{
                    Namespace = $namespace
                    Name = $decl.Name
                    Qualified = $qualified
                    FnIndex = $decl.FnIndex
                    Line = $token.Line
                    Column = $token.Column
                    FileDisplay = $SourcePath
                    FilePath = $FullPath
                })
            }
        }
        $i += 1
    }

    return [pscustomobject]@{
        Functions = $functions.ToArray()
        Imports = $imports.ToArray()
        Aliases = $aliases
        FileNamespace = $fileNamespace
    }
}

function Get-GooseCallArguments {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Tokens,
        [Parameter(Mandatory)][object]$Depth,
        [Parameter(Mandatory)][int]$OpenParen,
        [Parameter(Mandatory)][int]$CloseParen
    )
    $argsList = [System.Collections.Generic.List[object]]::new()
    if ($CloseParen -le $OpenParen + 1) {
        return [pscustomobject]@{ Arguments = $argsList.ToArray() }
    }
    $baseParen = $Depth.ParenBefore[$OpenParen] + 1
    $baseBrace = $Depth.BraceBefore[$OpenParen]
    $baseBracket = $Depth.BracketBefore[$OpenParen]
    $current = [System.Collections.Generic.List[object]]::new()
    for ($i = $OpenParen + 1; $i -lt $CloseParen; $i++) {
        $token = $Tokens[$i]
        $top = $Depth.ParenBefore[$i] -eq $baseParen -and $Depth.BraceBefore[$i] -eq $baseBrace -and $Depth.BracketBefore[$i] -eq $baseBracket
        if ($top -and $token.Text -eq ',') {
            $argsList.Add($current.ToArray())
            $current = [System.Collections.Generic.List[object]]::new()
            continue
        }
        $current.Add($token)
    }
    $argsList.Add($current.ToArray())
    return [pscustomobject]@{ Arguments = $argsList.ToArray() }
}

function Parse-GooseNamedReference {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$ArgTokens,
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$SourceText,
        [Parameter(Mandatory)][string]$DiagnosticMessage,
        [Parameter(Mandatory)][string]$DiagnosticReason,
        [AllowEmptyCollection()][hashtable]$Aliases
    )
    if ($ArgTokens.Count -eq 0) {
        return [pscustomobject]@{ Ok = $false; Token = $null }
    }
    $parts = [System.Collections.Generic.List[string]]::new()
    $isGlobal = $false
    $pos = 0
    if ($ArgTokens[0].Text -eq '::') {
        $isGlobal = $true
        $pos = 1
    }
    $valid = $true
    while ($pos -lt $ArgTokens.Count) {
        if ($ArgTokens[$pos].Kind -ne 'Identifier') {
            $valid = $false
            break
        }
        $parts.Add($ArgTokens[$pos].Text)
        $pos += 1
        if ($pos -eq $ArgTokens.Count) {
            break
        }
        if ($ArgTokens[$pos].Text -ne '::') {
            $valid = $false
            break
        }
        $pos += 1
        if ($pos -ge $ArgTokens.Count) {
            $valid = $false
            break
        }
    }
    if (-not $valid -or $parts.Count -eq 0) {
        $badToken = $ArgTokens[0]
        foreach ($candidate in $ArgTokens) {
            if ($candidate.Kind -ne 'Identifier' -and $candidate.Text -ne '::') {
                $badToken = $candidate
                break
            }
        }
        Throw-FeatherDiagnostic -Path $SourcePath -Line $badToken.Line -Column $badToken.Column -Message $DiagnosticMessage -Reason $DiagnosticReason
    }

    if (-not $isGlobal -and $parts.Count -ge 2 -and $Aliases -and $Aliases.ContainsKey($parts[0])) {
        $parts[0] = $Aliases[$parts[0]]
    }

    $first = $ArgTokens[0]
    $last = $ArgTokens[$ArgTokens.Count - 1]
    $spanText = $SourceText.Substring($first.Start, $last.End - $first.Start)
    if ($spanText.Contains("`n") -or $spanText.Contains("`r")) {
        Throw-FeatherDiagnostic -Path $SourcePath -Line $first.Line -Column $first.Column -Message 'multi-line handler names are not supported yet' -Reason 'write the handler name on one line.'
    }

    $name = $parts[$parts.Count - 1]
    $namespace = ''
    if (-not $isGlobal -and $parts.Count -gt 1) {
        $namespace = ($parts[0..($parts.Count - 2)] -join '::')
    }
    $callName = if ($isGlobal) { '::' + $name } else { $parts -join '::' }
    $lookupKey = if ($namespace) { "${namespace}::$name" } else { $name }

    return [pscustomobject]@{
        Ok = $true
        Parts = $parts.ToArray()
        Namespace = $namespace
        Name = $name
        IsGlobal = $isGlobal
        CallName = $callName
        LookupKey = $lookupKey
        Start = $first.Start
        End = $last.End
        Line = $first.Line
        Column = $first.Column
        FirstToken = $first
        LastToken = $last
    }
}

function Find-GooseStdlibDirectory {
    $stdlib = $env:GOOSE_STDLIB
    if ($stdlib -and (Test-Path -LiteralPath $stdlib -PathType Container)) {
        return $stdlib
    }
    $goose = Get-Command goose -ErrorAction SilentlyContinue
    if ($goose) {
        $candidate = Join-Path (Split-Path $goose.Source -Parent) 'stdlib'
        if (Test-Path -LiteralPath $candidate -PathType Container) {
            return $candidate
        }
    }
    return $null
}

function Resolve-GooseModuleImport {
    param(
        [Parameter(Mandatory)][object]$Import,
        [Parameter(Mandatory)][string]$CurrentFile,
        [Parameter(Mandatory)][string]$CurrentPackageRoot,
        [Parameter(Mandatory)][hashtable]$PackageMap,
        [string]$StdlibDir
    )
    $modulePath = $Import.Path
    $relativeFile = ($modulePath -replace '\.', '/') + '.goose'
    $candidates = [System.Collections.Generic.List[object]]::new()

    if ($modulePath.StartsWith('.')) {
        $stripped = $modulePath.Substring(1)
        $relFile = ($stripped -replace '\.', '/') + '.goose'
        $candidate = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine((Split-Path $CurrentFile -Parent), $relFile))
        $candidates.Add([pscustomobject]@{ Path = $candidate; PackageRoot = $CurrentPackageRoot })
    } else {
        if ($CurrentPackageRoot) {
            $candidate = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($CurrentPackageRoot, $relativeFile))
            $candidates.Add([pscustomobject]@{ Path = $candidate; PackageRoot = $CurrentPackageRoot })
        }
        $first = $modulePath.Split('.')[0]
        if ($PackageMap.ContainsKey($first)) {
            $pkg = $PackageMap[$first]
            if ($modulePath -eq $first) {
                $candidates.Add([pscustomobject]@{ Path = $pkg.Entry; PackageRoot = $pkg.Root })
            } else {
                $rest = $modulePath.Substring($first.Length + 1)
                $restFile = ($rest -replace '\.', '/') + '.goose'
                $candidate = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($pkg.Root, $restFile))
                $candidates.Add([pscustomobject]@{ Path = $candidate; PackageRoot = $pkg.Root })
            }
        }
    }

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate.Path -PathType Leaf) {
            return [pscustomobject]@{
                Found = $true
                Kind = 'Local'
                Path = $candidate.Path
                PackageRoot = $candidate.PackageRoot
            }
        }
    }

    if ($StdlibDir) {
        $stdFile = [System.IO.Path]::Combine($StdlibDir, $relativeFile)
        if (Test-Path -LiteralPath $stdFile -PathType Leaf) {
            return [pscustomobject]@{ Found = $true; Kind = 'Stdlib'; Path = $null; PackageRoot = $null }
        }
    }

    return [pscustomobject]@{ Found = $false; Kind = 'Unknown'; Path = $null; PackageRoot = $null }
}

function Get-FeatherDiscovery {
    param(
        [Parameter(Mandatory)][string]$InputPath,
        [string]$DisplayPath
    )
    $inputFull = Resolve-FeatherPath -Path $InputPath
    if (-not (Test-Path -LiteralPath $inputFull -PathType Leaf)) {
        Throw-FeatherInputError -Message "input file does not exist: $InputPath"
    }
    if ([System.IO.Path]::GetExtension($inputFull) -ne '.goose') {
        Throw-FeatherInputError -Message "input must be a .goose source file: $InputPath"
    }
    if (-not $DisplayPath) {
        $DisplayPath = Get-FeatherDisplayPath -FullPath $inputFull
    }
    $inputDir = Split-Path $inputFull -Parent
    $loaded = Read-GooseTextFile -Path $inputFull
    $text = $loaded.Text
    $hasBom = $loaded.HasBom
    $eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }

    $tokens = @(Get-GooseTokens -Text $text -SourcePath $DisplayPath)
    $depth = Get-GooseDepthInfo -Tokens $tokens -SourcePath $DisplayPath
    $summary = Get-GooseFileSummary -Tokens $tokens -Depth $depth -SourcePath $DisplayPath -FullPath $inputFull

    $mainFunctions = @($summary.Functions | Where-Object { $_.Namespace -eq '' -and $_.Name -ceq 'main' })
    if ($mainFunctions.Count -eq 0) {
        Throw-FeatherDiagnostic -Path $DisplayPath -Line 1 -Column 1 -Message 'main function not found' -Reason 'define fn main() { ... } in the root file.'
    }
    if ($mainFunctions.Count -gt 1) {
        $duplicate = $mainFunctions[1]
        Throw-FeatherDiagnostic -Path $DisplayPath -Line $duplicate.Line -Column $duplicate.Column -Message 'multiple main functions are not supported'
    }
    $main = $mainFunctions[0]
    $mainOpen = -1
    for ($i = $main.FnIndex + 1; $i -lt $tokens.Count; $i++) {
        if ($depth.BraceBefore[$i] -ne 0) {
            continue
        }
        if ($tokens[$i].Text -eq '{') {
            $mainOpen = $i
            break
        }
        if ($tokens[$i].Text -eq ';') {
            break
        }
    }
    if ($mainOpen -lt 0) {
        Throw-FeatherDiagnostic -Path $DisplayPath -Line $main.Line -Column $main.Column -Message 'main function has no body'
    }
    $mainClose = $depth.BraceMatch[$mainOpen]
    if ($mainClose -lt 0) {
        Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$mainOpen].Line -Column $tokens[$mainOpen].Column -Message 'main function has no closing brace'
    }
    $mainBraceBase = $depth.BraceBefore[$mainOpen]
    $mainDepth = $mainBraceBase + 1
    $mainParenBase = $depth.ParenBefore[$mainOpen]
    $mainBracketBase = $depth.BracketBefore[$mainOpen]

    $isDirectMain = {
        param([int]$Index)
        return ($Index -gt $mainOpen -and $Index -lt $mainClose -and
            $depth.BraceBefore[$Index] -eq $mainDepth -and
            $depth.ParenBefore[$Index] -eq $mainParenBase -and
            $depth.BracketBefore[$Index] -eq $mainBracketBase)
    }
    $isStatementStart = {
        param([int]$Index)
        if (-not (& $isDirectMain $Index)) { return $false }
        if ($Index -le 0) { return $false }
        $prev = $tokens[$Index - 1]
        return ($Index - 1 -eq $mainOpen -or $prev.Text -eq ';' -or $prev.Text -eq '}')
    }

    $app = $null
    $createOccurrences = 0
    for ($i = 0; $i + 2 -lt $tokens.Count; $i++) {
        if ($tokens[$i].Text -cne 'feather' -or $tokens[$i + 1].Text -ne '::' -or $tokens[$i + 2].Text -cne 'create') {
            continue
        }
        $createOccurrences += 1
        $exact = $false
        if ($i -ge 3 -and $i + 5 -lt $tokens.Count) {
            $letToken = $tokens[$i - 3]
            $nameToken = $tokens[$i - 2]
            $eqToken = $tokens[$i - 1]
            $openToken = $tokens[$i + 3]
            $closeToken = $tokens[$i + 4]
            $semiToken = $tokens[$i + 5]
            if (($letToken.Text -ceq 'let' -or $letToken.Text -ceq 'var') -and
                $nameToken.Kind -eq 'Identifier' -and
                $eqToken.Text -eq '=' -and
                $openToken.Text -eq '(' -and
                $closeToken.Text -eq ')' -and
                $semiToken.Text -eq ';' -and
                (& $isStatementStart ($i - 3)) -and
                (& $isDirectMain $i)) {
                $exact = $true
            }
        }
        if (-not $exact) {
            $insideMain = ($i -gt $mainOpen -and $i -lt $mainClose)
            if ($i + 3 -lt $tokens.Count -and $tokens[$i + 3].Text -eq '<') {
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i + 2].Line -Column $tokens[$i + 2].Column -Message 'application binding must use untyped feather::create()' -Reason 'remove the explicit generic arguments; Feather Generator supplies the generated handler and middleware types.'
            }
            if ($insideMain) {
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'unsupported feather::create() usage' -Reason 'bind it directly as let app = feather::create(); inside main.'
            }
            Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'application binding must be inside main' -Reason 'bind it directly as let app = feather::create(); inside main.'
        }
        if ($null -ne $app) {
            $bindingToken = $tokens[$i - 3]
            Throw-FeatherDiagnostic -Path $DisplayPath -Line $bindingToken.Line -Column $bindingToken.Column -Message 'multiple application instances are not supported' -Reason 'use one let app = feather::create(); binding in main.'
        }
        $bindToken = $tokens[$i - 3]
        $app = [pscustomobject]@{
            Name = $tokens[$i - 2].Text
            BindingToken = $bindToken
            BindingStart = $bindToken.Start
            BindingEnd = $tokens[$i + 5].End
            CreateToken = $tokens[$i + 2]
            CreateInsertPos = $tokens[$i + 2].End
            Line = $bindToken.Line
            Column = $bindToken.Column
            NameToken = $tokens[$i - 2]
        }
    }
    if ($null -eq $app) {
        Throw-FeatherDiagnostic -Path $DisplayPath -Line $main.Line -Column $main.Column -Message 'no application binding found' -Reason 'add let app = feather::create(); inside main.'
    }

    $routeMethods = @('get', 'head', 'post', 'put', 'patch', 'delete', 'options')
    $unsupportedRouteMethods = @('connect', 'trace')
    $recognizedMethods = @('get', 'head', 'post', 'put', 'patch', 'delete', 'options', 'connect', 'trace', 'use', 'listen', 'listen_config')
    $routes = [System.Collections.Generic.List[object]]::new()
    $routeShapes = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
    $middlewares = [System.Collections.Generic.List[object]]::new()
    $listenCalls = [System.Collections.Generic.List[object]]::new()
    $appName = $app.Name

    for ($i = 0; $i + 4 -lt $tokens.Count; $i++) {
        if (($tokens[$i].Text -ceq 'let' -or $tokens[$i].Text -ceq 'var') -and
            $tokens[$i + 1].Kind -eq 'Identifier' -and
            $tokens[$i + 2].Text -eq '=' -and
            $tokens[$i + 3].Text -ceq $appName -and
            $tokens[$i + 4].Text -eq ';' -and
            (& $isStatementStart $i)) {
            Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'application aliases are not supported' -Reason "register routes directly on ${appName}; aliasing the router is not supported."
        }
    }

    for ($i = 0; $i + 3 -lt $tokens.Count; $i++) {
        if ($tokens[$i].Text -ne $appName) {
            continue
        }
        if ($i -gt 0 -and ($tokens[$i - 1].Text -eq '.' -or $tokens[$i - 1].Text -eq '::')) {
            continue
        }
        if ($tokens[$i + 1].Text -ne '.' -or $tokens[$i + 2].Kind -ne 'Identifier' -or $tokens[$i + 3].Text -ne '(') {
            continue
        }
        $method = $tokens[$i + 2].Text
        if ($recognizedMethods -cnotcontains $method) {
            continue
        }
        $openIdx = $i + 3
        $closeIdx = $depth.ParenMatch[$openIdx]
        if ($closeIdx -lt 0) {
            Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$openIdx].Line -Column $tokens[$openIdx].Column -Message "unclosed '(' in application call"
        }
        if ($unsupportedRouteMethods -ccontains $method) {
            Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i + 2].Line -Column $tokens[$i + 2].Column -Message "unsupported route method 'app.$method'" -Reason 'Feather routes support app.get, app.head, app.post, app.put, app.patch, app.delete, and app.options.'
        }
        $direct = ((& $isStatementStart $i) -and $closeIdx + 1 -lt $tokens.Count -and $tokens[$closeIdx + 1].Text -eq ';')
        if (-not $direct) {
            $insideMain = ($i -gt $mainOpen -and $i -lt $mainClose)
            if ($routeMethods -ccontains $method) {
                if (-not $insideMain) {
                    Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'route registrations outside main are not supported' -Reason "move ${appName}.${method}(...) to a direct statement in main."
                }
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'route registrations must be direct statements in main' -Reason "move ${appName}.${method}(...) to a direct statement in main; nested blocks, conditionals, loops, wrappers, and helper functions are not supported."
            }
            if ($method -ceq 'use') {
                if (-not $insideMain) {
                    Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'middleware registrations outside main are not supported' -Reason "move ${appName}.use(...) to a direct statement in main."
                }
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'middleware registrations must be direct statements in main' -Reason "move ${appName}.use(...) to a direct statement in main."
            }
            if (-not $insideMain) {
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'app.listen calls outside main are not supported' -Reason "move ${appName}.${method}(...) to a direct statement in main."
            }
            Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'app.listen calls must be direct statements in main' -Reason "move ${appName}.${method}(...) to a direct statement in main; wrapping it in another expression is not supported."
        }

        $callInfo = Get-GooseCallArguments -Tokens $tokens -Depth $depth -OpenParen $openIdx -CloseParen $closeIdx
        $callArgs = $callInfo.Arguments
        if ($method -ceq 'listen_config') {
            if ($callArgs.Count -ne 2 -or @($callArgs[0]).Count -eq 0 -or @($callArgs[1]).Count -eq 0) {
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'unsupported app.listen_config call' -Reason 'use app.listen_config(config, error); the generator adds dispatcher arguments automatically.'
            }
            $listenCalls.Add([pscustomobject]@{
                AppToken = $tokens[$i]
                MethodToken = $tokens[$i + 2]
                Method = 'listen_config'
                OpenParen = $openIdx
                CloseParen = $closeIdx
                CloseParenStart = $tokens[$closeIdx].Start
                Line = $tokens[$i].Line
                Column = $tokens[$i].Column
            })
            continue
        }

        if ($routeMethods -ccontains $method) {
            if ($callArgs.Count -ne 2) {
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'unsupported route registration' -Reason "app.${method} requires exactly two arguments: a literal route path and a named handler."
            }
            $pathArg = @($callArgs[0])
            if ($pathArg.Count -ne 1 -or $pathArg[0].Kind -ne 'String') {
                $loc = if ($pathArg.Count -gt 0) { $pathArg[0] } else { $tokens[$i] }
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $loc.Line -Column $loc.Column -Message 'dynamic route paths are not supported yet' -Reason 'route path must be one string literal.'
            }
            $pathToken = $pathArg[0]
            $pathValue = Get-GooseStringValue -Literal $pathToken.Text
            $patternError = Get-GooseRoutePatternError -Pattern $pathValue
            if ($null -ne $patternError) {
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $pathToken.Line -Column $pathToken.Column -Message 'invalid route path' -Reason $patternError
            }
            $shapeKey = $method + [char]0 + (Get-GooseRoutePatternShape -Pattern $pathValue)
            if ($routeShapes.ContainsKey($shapeKey)) {
                $previous = $routeShapes[$shapeKey]
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $pathToken.Line -Column $pathToken.Column -Message 'duplicate route registration' -Reason "$($method.ToUpperInvariant()) $pathValue duplicates $($previous.Path) registered at $($DisplayPath):$($previous.Line):$($previous.Column); parameter names do not distinguish duplicate routes. Remove the duplicate or use another method or pattern."
            }
            $routeShapes[$shapeKey] = [pscustomobject]@{
                Method = $method.ToUpperInvariant()
                Path = $pathValue
                Line = $pathToken.Line
                Column = $pathToken.Column
            }
            $handlerArg = @($callArgs[1])
            $handlerRef = Parse-GooseNamedReference -ArgTokens $handlerArg -SourcePath $DisplayPath -SourceText $text -DiagnosticMessage 'unsupported route registration' -DiagnosticReason 'handler must be a named function identifier, for example HomeHandler or handlers::HomeHandler.' -Aliases $summary.Aliases
            $route = [pscustomobject]@{
                Index = $routes.Count
                Method = $method
                PathToken = $pathToken
                PathValue = $pathValue
                Handler = $handlerRef
                HandlerVariant = $null
                HandlerEntry = $null
                Declaration = $null
                AppToken = $tokens[$i]
                MethodToken = $tokens[$i + 2]
                OpenParen = $openIdx
                CloseParen = $closeIdx
                Line = $tokens[$i].Line
                Column = $tokens[$i].Column
                HandlerLine = $handlerRef.Line
                HandlerColumn = $handlerRef.Column
            }
            $routes.Add($route)
            continue
        }
        if ($method -ceq 'use') {
            if ($callArgs.Count -ne 1) {
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'unsupported middleware registration' -Reason "app.use requires one named middleware function, for example app.use(LoggerMiddleware)."
            }
            $middlewareArg = @($callArgs[0])
            $middlewareRef = Parse-GooseNamedReference -ArgTokens $middlewareArg -SourcePath $DisplayPath -SourceText $text -DiagnosticMessage 'unsupported middleware registration' -DiagnosticReason 'middleware must be a named function identifier, for example LoggerMiddleware.' -Aliases $summary.Aliases
            $middlewares.Add([pscustomobject]@{
                Index = $middlewares.Count
                Namespace = $middlewareRef.Namespace
                Name = $middlewareRef.Name
                LookupKey = $middlewareRef.LookupKey
                CallName = $middlewareRef.CallName
                Middleware = $middlewareRef
                VariantName = $null
                Entry = $null
                Declaration = $null
                AppToken = $tokens[$i]
                MethodToken = $tokens[$i + 2]
                OpenParen = $openIdx
                CloseParen = $closeIdx
                Start = $middlewareRef.Start
                End = $middlewareRef.End
                Line = $tokens[$i].Line
                Column = $tokens[$i].Column
                HandlerLine = $middlewareRef.Line
                HandlerColumn = $middlewareRef.Column
            })
            continue
        }
        if ($method -ceq 'listen') {
            if ($callArgs.Count -ne 1 -or @($callArgs[0]).Count -eq 0) {
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $tokens[$i].Line -Column $tokens[$i].Column -Message 'unsupported app.listen call' -Reason 'use app.listen(port); the generator adds dispatcher arguments automatically.'
            }
            $listenCalls.Add([pscustomobject]@{
                AppToken = $tokens[$i]
                MethodToken = $tokens[$i + 2]
                Method = 'listen'
                OpenParen = $openIdx
                CloseParen = $closeIdx
                CloseParenStart = $tokens[$closeIdx].Start
                Line = $tokens[$i].Line
                Column = $tokens[$i].Column
            })
        }
    }

    if ($routes.Count -eq 0) {
        Throw-FeatherDiagnostic -Path $DisplayPath -Line $main.Line -Column $main.Column -Message 'no route registrations found' -Reason 'register at least one route with app.get(...), app.post(...), app.put(...), app.patch(...), app.delete(...), app.head(...), or app.options(...).'
    }

    $packageMap = @{}
    $packageImports = [System.Collections.Generic.List[object]]::new()
    $unknownImport = $false
    foreach ($import in $summary.Imports) {
        if ($import.Kind -ne 'Package') {
            continue
        }
        $sourceValue = $import.SourceValue
        $isLocal = $false
        $candidate = $null
        if ($sourceValue.StartsWith('.') -or $sourceValue.StartsWith('/') -or $sourceValue.StartsWith('\') -or $sourceValue -match '^[A-Za-z]:[\\/]') {
            $isLocal = $true
        } else {
            $maybe = $null
            try {
                $maybe = Resolve-FeatherPath -Path $sourceValue -BaseDirectory $inputDir
            } catch {
                $maybe = $null
            }
            if ($maybe -and (Test-Path -LiteralPath $maybe -PathType Container)) {
                $isLocal = $true
            }
        }
        if (-not $isLocal) {
            $unknownImport = $true
            $packageImports.Add([pscustomobject]@{
                Name = $import.Name
                SourceValue = $sourceValue
                SourceToken = $import.SourceToken
                Local = $false
                TargetPath = $null
                Import = $import
            })
            continue
        }
        $candidate = Resolve-FeatherPath -Path $sourceValue -BaseDirectory $inputDir
        $entry = Join-Path $candidate "$($import.Name).goose"
        if (-not (Test-Path -LiteralPath $entry -PathType Leaf)) {
            Throw-FeatherDiagnostic -Path $DisplayPath -Line $import.SourceToken.Line -Column $import.SourceToken.Column -Message 'package entry file not found' -Reason "expected $entry"
        }
        if (-not $packageMap.ContainsKey($import.Name)) {
            $packageMap[$import.Name] = [pscustomobject]@{
                Name = $import.Name
                Root = $candidate
                Entry = $entry
            }
        }
        $packageImports.Add([pscustomobject]@{
            Name = $import.Name
            SourceValue = $sourceValue
            SourceToken = $import.SourceToken
            Local = $true
            TargetPath = $candidate
            Import = $import
        })
    }

    $declarations = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
    $addDeclaration = {
        param([object]$Fn)
        $key = $Fn.Qualified
        if (-not $declarations.ContainsKey($key)) {
            $declarations[$key] = [System.Collections.Generic.List[object]]::new()
        }
        $declarations[$key].Add($Fn)
    }
    foreach ($fn in $summary.Functions) {
        & $addDeclaration $fn
    }

    $stdlibDir = Find-GooseStdlibDirectory
    $queue = [System.Collections.Generic.Queue[object]]::new()
    $visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [void]$visited.Add($inputFull)
    $rootLocalModuleImports = [System.Collections.Generic.List[object]]::new()
    $packageRoots = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($pkg in $packageMap.Values) {
        [void]$packageRoots.Add($pkg.Root)
    }

    $enqueueResolved = {
        param([object]$Resolved)
        if ($Resolved.Found -and $Resolved.Kind -eq 'Local') {
            if ($visited.Add($Resolved.Path)) {
                $queue.Enqueue([pscustomobject]@{ Path = $Resolved.Path; PackageRoot = $Resolved.PackageRoot })
            }
        }
    }

    foreach ($import in $summary.Imports) {
        if ($import.Kind -ne 'Module') { continue }
        $resolved = Resolve-GooseModuleImport -Import $import -CurrentFile $inputFull -CurrentPackageRoot $inputDir -PackageMap $packageMap -StdlibDir $stdlibDir
        if ($resolved.Found -and $resolved.Kind -eq 'Local') {
            if ($resolved.PackageRoot -eq $inputDir) {
                $rootLocalModuleImports.Add([pscustomobject]@{ Import = $import; Path = $resolved.Path })
                & $enqueueResolved $resolved
            }
        } elseif (-not $resolved.Found) {
            $unknownImport = $true
        }
    }

    while ($queue.Count -gt 0) {
        $ctx = $queue.Dequeue()
        $fileLoaded = Read-GooseTextFile -Path $ctx.Path
        $fileDisplay = Get-FeatherDisplayPath -FullPath $ctx.Path
        $fileTokens = @(Get-GooseTokens -Text $fileLoaded.Text -SourcePath $fileDisplay)
        $fileDepth = Get-GooseDepthInfo -Tokens $fileTokens -SourcePath $fileDisplay
        $fileSummary = Get-GooseFileSummary -Tokens $fileTokens -Depth $fileDepth -SourcePath $fileDisplay -FullPath $ctx.Path
        foreach ($fn in $fileSummary.Functions) {
            & $addDeclaration $fn
        }
        foreach ($import in $fileSummary.Imports) {
            if ($import.Kind -eq 'Package') {
                if (-not $packageMap.ContainsKey($import.Name)) {
                    $unknownImport = $true
                }
                continue
            }
            $resolved = Resolve-GooseModuleImport -Import $import -CurrentFile $ctx.Path -CurrentPackageRoot $ctx.PackageRoot -PackageMap $packageMap -StdlibDir $stdlibDir
            if ($resolved.Found -and $resolved.Kind -eq 'Local') {
                if (-not $packageRoots.Contains($resolved.PackageRoot)) {
                    & $enqueueResolved $resolved
                }
            } elseif (-not $resolved.Found) {
                $unknownImport = $true
            }
        }
    }

    $needsPackageScan = $false
    foreach ($route in $routes) {
        if (-not $declarations.ContainsKey($route.Handler.LookupKey)) {
            $needsPackageScan = $true
            break
        }
    }
    if (-not $needsPackageScan) {
        foreach ($middleware in $middlewares) {
            if (-not $declarations.ContainsKey($middleware.LookupKey)) {
                $needsPackageScan = $true
                break
            }
        }
    }
    if ($needsPackageScan -and $packageMap.Count -gt 0) {
        $packageQueue = [System.Collections.Generic.Queue[object]]::new()
        foreach ($pkg in $packageMap.Values) {
            if ($visited.Add($pkg.Entry)) {
                $packageQueue.Enqueue([pscustomobject]@{ Path = $pkg.Entry; PackageRoot = $pkg.Root })
            }
        }
        while ($packageQueue.Count -gt 0) {
            $ctx = $packageQueue.Dequeue()
            $fileLoaded = Read-GooseTextFile -Path $ctx.Path
            $fileDisplay = Get-FeatherDisplayPath -FullPath $ctx.Path
            $fileTokens = @(Get-GooseTokens -Text $fileLoaded.Text -SourcePath $fileDisplay)
            $fileDepth = Get-GooseDepthInfo -Tokens $fileTokens -SourcePath $fileDisplay
            $fileSummary = Get-GooseFileSummary -Tokens $fileTokens -Depth $fileDepth -SourcePath $fileDisplay -FullPath $ctx.Path
            foreach ($fn in $fileSummary.Functions) {
                & $addDeclaration $fn
            }
            foreach ($import in $fileSummary.Imports) {
                if ($import.Kind -eq 'Package') {
                    if (-not $packageMap.ContainsKey($import.Name)) {
                        $unknownImport = $true
                    }
                    continue
                }
                $resolved = Resolve-GooseModuleImport -Import $import -CurrentFile $ctx.Path -CurrentPackageRoot $ctx.PackageRoot -PackageMap $packageMap -StdlibDir $stdlibDir
                if ($resolved.Found -and $resolved.Kind -eq 'Local') {
                    if ($visited.Add($resolved.Path)) {
                        $packageQueue.Enqueue([pscustomobject]@{ Path = $resolved.Path; PackageRoot = $resolved.PackageRoot })
                    }
                } elseif (-not $resolved.Found) {
                    $unknownImport = $true
                }
            }
        }
    }

    foreach ($route in $routes) {
        $key = $route.Handler.LookupKey
        $matches = if ($declarations.ContainsKey($key)) { $declarations[$key] } else { $null }
        if ($null -eq $matches -or $matches.Count -eq 0) {
            if (-not $unknownImport) {
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $route.HandlerLine -Column $route.HandlerColumn -Message "handler '$($route.Handler.CallName)' is not declared" -Reason 'declare it as a top-level fn or import the module that declares it; nested or local handlers cannot be called from the generated module.'
            }
            continue
        }
        if ($matches.Count -gt 1) {
            $locations = ($matches | ForEach-Object { "$($_.FileDisplay):$($_.Line):$($_.Column)" }) -join ', '
            Throw-FeatherDiagnostic -Path $DisplayPath -Line $route.HandlerLine -Column $route.HandlerColumn -Message "ambiguous handler '$($route.Handler.CallName)'" -Reason "multiple declarations match: $locations. Rename or disambiguate the handler."
        }
        $route.Declaration = $matches[0]
    }
    foreach ($middleware in $middlewares) {
        $key = $middleware.LookupKey
        $matches = if ($declarations.ContainsKey($key)) { $declarations[$key] } else { $null }
        if ($null -eq $matches -or $matches.Count -eq 0) {
            if (-not $unknownImport) {
                Throw-FeatherDiagnostic -Path $DisplayPath -Line $middleware.HandlerLine -Column $middleware.HandlerColumn -Message "middleware '$($middleware.CallName)' is not declared" -Reason 'declare it as a top-level fn or import the module that declares it; nested or local middleware cannot be called from the generated module.'
            }
            continue
        }
        if ($matches.Count -gt 1) {
            $locations = ($matches | ForEach-Object { "$($_.FileDisplay):$($_.Line):$($_.Column)" }) -join ', '
            Throw-FeatherDiagnostic -Path $DisplayPath -Line $middleware.HandlerLine -Column $middleware.HandlerColumn -Message "ambiguous middleware '$($middleware.CallName)'" -Reason "multiple declarations match: $locations. Rename or disambiguate the middleware."
        }
        $middleware.Declaration = $matches[0]
    }

    $handlerEntries = [System.Collections.Generic.List[object]]::new()
    $handlerMap = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
    foreach ($route in $routes) {
        $key = $route.Handler.LookupKey
        if (-not $handlerMap.ContainsKey($key)) {
            $entry = [pscustomobject]@{
                Index = $handlerEntries.Count
                Key = $key
                CallName = $route.Handler.CallName
                VariantName = "Handler$($handlerEntries.Count)"
                Declaration = $route.Declaration
                File = $DisplayPath
                Line = $route.Line
                Column = $route.Column
                DeclarationFile = if ($route.Declaration) { $route.Declaration.FileDisplay } else { $null }
                DeclarationLine = if ($route.Declaration) { $route.Declaration.Line } else { 0 }
                DeclarationColumn = if ($route.Declaration) { $route.Declaration.Column } else { 0 }
                FirstRegistration = $route
            }
            $handlerMap[$key] = $entry
            $handlerEntries.Add($entry)
        }
        $entry = $handlerMap[$key]
        $route.HandlerVariant = $entry.VariantName
        $route.HandlerEntry = $entry
    }

    $middlewareEntries = [System.Collections.Generic.List[object]]::new()
    $middlewareMap = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
    foreach ($middleware in $middlewares) {
        $key = $middleware.LookupKey
        if (-not $middlewareMap.ContainsKey($key)) {
            $entry = [pscustomobject]@{
                Index = $middlewareEntries.Count
                Key = $key
                CallName = $middleware.CallName
                VariantName = "Middleware$($middlewareEntries.Count)"
                Declaration = $middleware.Declaration
                File = $DisplayPath
                Line = $middleware.Line
                Column = $middleware.Column
                DeclarationFile = if ($middleware.Declaration) { $middleware.Declaration.FileDisplay } else { $null }
                DeclarationLine = if ($middleware.Declaration) { $middleware.Declaration.Line } else { 0 }
                DeclarationColumn = if ($middleware.Declaration) { $middleware.Declaration.Column } else { 0 }
                FirstRegistration = $middleware
            }
            $middlewareMap[$key] = $entry
            $middlewareEntries.Add($entry)
        }
        $entry = $middlewareMap[$key]
        $middleware.VariantName = $entry.VariantName
        $middleware.Entry = $entry
    }

    return [pscustomobject]@{
        InputPath = $inputFull
        InputDir = $inputDir
        DisplayPath = $DisplayPath
        Text = $text
        HasBom = $hasBom
        Eol = $eol
        Tokens = $tokens
        Depth = $depth
        Main = $main
        MainOpen = $mainOpen
        MainClose = $mainClose
        App = $app
        Routes = $routes.ToArray()
        Middlewares = $middlewares.ToArray()
        ListenCalls = $listenCalls.ToArray()
        HandlerEntries = $handlerEntries.ToArray()
        MiddlewareEntries = $middlewareEntries.ToArray()
        PackageImports = $packageImports.ToArray()
        RootLocalModuleImports = $rootLocalModuleImports.ToArray()
        UnknownImport = $unknownImport
    }
}
