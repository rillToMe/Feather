$script:GooseKeywords = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
@(
    'import', 'namespace', 'struct', 'enum', 'type', 'fn', 'thread_fn', 'export', 'simd',
    'recursive', 'let', 'var', 'extern', 'const', 'pad', 'reusable', 'if', 'else', 'while',
    'for', 'in', 'loop', 'block', 'guard', 'defer', 'match', 'return', 'break', 'continue',
    'as', 'true', 'false', 'null', 'self', 'bool', 'varint', 'i8', 'i16', 'i32', 'i64',
    'u8', 'u16', 'u32', 'u64', 'f32', 'f64'
) | ForEach-Object { [void]$script:GooseKeywords.Add($_) }

function New-FeatherDiagnosticMessage {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][int]$Line,
        [Parameter(Mandatory)][int]$Column,
        [Parameter(Mandatory)][string]$Message,
        [string]$Reason
    )
    $text = "${Path}:${Line}:${Column}: $Message"
    if ($Reason) {
        $text += "`n  Reason: $Reason"
    }
    return $text
}

function Throw-FeatherDiagnostic {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][int]$Line,
        [Parameter(Mandatory)][int]$Column,
        [Parameter(Mandatory)][string]$Message,
        [string]$Reason
    )
    throw [System.Exception]::new((New-FeatherDiagnosticMessage -Path $Path -Line $Line -Column $Column -Message $Message -Reason $Reason))
}

function Throw-FeatherInputError {
    param([Parameter(Mandatory)][string]$Message, [string]$Reason)
    $text = "feather generate: $Message"
    if ($Reason) {
        $text += "`n  Reason: $Reason"
    }
    throw [System.Exception]::new($text)
}

function Read-GooseTextFile {
    param([Parameter(Mandatory)][string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $hasBom = $false
    $offset = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $hasBom = $true
        $offset = 3
    }
    try {
        $utf8 = [System.Text.UTF8Encoding]::new($false, $true)
        $text = $utf8.GetString($bytes, $offset, $bytes.Length - $offset)
    } catch {
        Throw-FeatherInputError -Message "file is not valid UTF-8: $Path" -Reason $_.Exception.Message
    }
    return [pscustomobject]@{
        Text = $text
        HasBom = $hasBom
    }
}

function Get-GooseStringValue {
    param([Parameter(Mandatory)][string]$Literal)
    if ($Literal.Length -ge 6 -and $Literal.StartsWith('"""') -and $Literal.EndsWith('"""')) {
        return $Literal.Substring(3, $Literal.Length - 6)
    }
    if ($Literal.Length -lt 2 -or $Literal[0] -ne [char]34 -or $Literal[$Literal.Length - 1] -ne [char]34) {
        return $Literal
    }
    $builder = [System.Text.StringBuilder]::new()
    $i = 1
    $end = $Literal.Length - 1
    while ($i -lt $end) {
        $ch = $Literal[$i]
        if ($ch -ne [char]92) {
            [void]$builder.Append($ch)
            $i += 1
            continue
        }
        if ($i + 1 -ge $end) {
            break
        }
        $next = $Literal[$i + 1]
        switch -CaseSensitive ($next) {
            'n' { [void]$builder.Append([char]10); $i += 2 }
            't' { [void]$builder.Append([char]9); $i += 2 }
            'r' { [void]$builder.Append([char]13); $i += 2 }
            '0' { [void]$builder.Append([char]0); $i += 2 }
            '\' { [void]$builder.Append([char]92); $i += 2 }
            '"' { [void]$builder.Append([char]34); $i += 2 }
            "'" { [void]$builder.Append([char]39); $i += 2 }
            'x' {
                if ($i + 3 -lt $end) {
                    try {
                        $value = [System.Convert]::ToByte($Literal.Substring($i + 2, 2), 16)
                        [void]$builder.Append([char]$value)
                        $i += 4
                    } catch {
                        [void]$builder.Append($next)
                        $i += 2
                    }
                } else {
                    [void]$builder.Append($next)
                    $i += 2
                }
            }
            default {
                [void]$builder.Append($next)
                $i += 2
            }
        }
    }
    return $builder.ToString()
}

function Get-GooseTokens {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [string]$SourcePath = '<source>'
    )
    $tokens = [System.Collections.Generic.List[object]]::new()
    $n = $Text.Length
    $i = 0
    $line = 1
    $col = 1
    $dq = [char]34
    $sq = [char]39
    $bs = [char]92
    $slash = [char]47
    $star = [char]42
    $colon = [char]58
    $cr = [char]13
    $lf = [char]10

    while ($i -lt $n) {
        $ch = $Text[$i]

        if ($ch -eq $cr) {
            if ($i + 1 -lt $n -and $Text[$i + 1] -eq $lf) {
                $i += 2
                $line += 1
                $col = 1
                continue
            }
            Throw-FeatherDiagnostic -Path $SourcePath -Line $line -Column $col -Message 'carriage return without line feed is not allowed'
        }
        if ($ch -eq $lf) {
            $i += 1
            $line += 1
            $col = 1
            continue
        }
        if ($ch -eq [char]32 -or $ch -eq [char]9 -or $ch -eq [char]11 -or $ch -eq [char]12) {
            $i += 1
            $col += 1
            continue
        }

        if ($ch -eq $slash -and $i + 1 -lt $n) {
            if ($Text[$i + 1] -eq $slash) {
                $i += 2
                $col += 2
                while ($i -lt $n -and $Text[$i] -ne $cr -and $Text[$i] -ne $lf) {
                    $i += 1
                    $col += 1
                }
                continue
            }
            if ($Text[$i + 1] -eq $star) {
                $startLine = $line
                $startCol = $col
                $depth = 1
                $i += 2
                $col += 2
                while ($i -lt $n -and $depth -gt 0) {
                    $c = $Text[$i]
                    if ($c -eq $slash -and $i + 1 -lt $n -and $Text[$i + 1] -eq $star) {
                        $depth += 1
                        $i += 2
                        $col += 2
                    } elseif ($c -eq $star -and $i + 1 -lt $n -and $Text[$i + 1] -eq $slash) {
                        $depth -= 1
                        $i += 2
                        $col += 2
                    } elseif ($c -eq $cr) {
                        if ($i + 1 -lt $n -and $Text[$i + 1] -eq $lf) {
                            $i += 2
                            $line += 1
                            $col = 1
                        } else {
                            Throw-FeatherDiagnostic -Path $SourcePath -Line $line -Column $col -Message 'carriage return without line feed is not allowed'
                        }
                    } elseif ($c -eq $lf) {
                        $i += 1
                        $line += 1
                        $col = 1
                    } else {
                        $i += 1
                        $col += 1
                    }
                }
                if ($depth -gt 0) {
                    Throw-FeatherDiagnostic -Path $SourcePath -Line $startLine -Column $startCol -Message 'unterminated block comment'
                }
                continue
            }
        }

        if ($ch -eq $dq) {
            $start = $i
            $startLine = $line
            $startCol = $col
            if ($i + 2 -lt $n -and $Text[$i + 1] -eq $dq -and $Text[$i + 2] -eq $dq) {
                $i += 3
                $col += 3
                $closed = $false
                while ($i -lt $n) {
                    if ($i + 2 -lt $n -and $Text[$i] -eq $dq -and $Text[$i + 1] -eq $dq -and $Text[$i + 2] -eq $dq) {
                        $i += 3
                        $col += 3
                        $closed = $true
                        break
                    }
                    $c = $Text[$i]
                    if ($c -eq $cr) {
                        if ($i + 1 -lt $n -and $Text[$i + 1] -eq $lf) {
                            $i += 2
                            $line += 1
                            $col = 1
                        } else {
                            Throw-FeatherDiagnostic -Path $SourcePath -Line $line -Column $col -Message 'carriage return without line feed is not allowed'
                        }
                    } elseif ($c -eq $lf) {
                        $i += 1
                        $line += 1
                        $col = 1
                    } else {
                        $i += 1
                        $col += 1
                    }
                }
                if (-not $closed) {
                    Throw-FeatherDiagnostic -Path $SourcePath -Line $startLine -Column $startCol -Message 'unterminated raw string literal'
                }
            } else {
                $i += 1
                $col += 1
                $closed = $false
                while ($i -lt $n) {
                    $c = $Text[$i]
                    if ($c -eq $dq) {
                        $i += 1
                        $col += 1
                        $closed = $true
                        break
                    }
                    if ($c -eq $bs) {
                        if ($i + 1 -ge $n) {
                            break
                        }
                        $next = $Text[$i + 1]
                        if ($next -eq $cr -or $next -eq $lf) {
                            break
                        }
                        $i += 2
                        $col += 2
                        continue
                    }
                    if ($c -eq $cr -or $c -eq $lf) {
                        break
                    }
                    $i += 1
                    $col += 1
                }
                if (-not $closed) {
                    Throw-FeatherDiagnostic -Path $SourcePath -Line $startLine -Column $startCol -Message 'unterminated string literal'
                }
            }
            $tokens.Add([pscustomobject]@{
                Kind = 'String'
                Text = $Text.Substring($start, $i - $start)
                Start = $start
                End = $i
                Line = $startLine
                Column = $startCol
            })
            continue
        }

        if ($ch -eq $sq) {
            $start = $i
            $startLine = $line
            $startCol = $col
            $i += 1
            $col += 1
            $closed = $false
            while ($i -lt $n) {
                $c = $Text[$i]
                if ($c -eq $sq) {
                    $i += 1
                    $col += 1
                    $closed = $true
                    break
                }
                if ($c -eq $bs) {
                    if ($i + 1 -ge $n) { break }
                    $next = $Text[$i + 1]
                    if ($next -eq $cr -or $next -eq $lf) { break }
                    $i += 2
                    $col += 2
                    continue
                }
                if ($c -eq $cr -or $c -eq $lf) { break }
                $i += 1
                $col += 1
            }
            if (-not $closed) {
                Throw-FeatherDiagnostic -Path $SourcePath -Line $startLine -Column $startCol -Message 'unterminated character literal'
            }
            $tokens.Add([pscustomobject]@{
                Kind = 'Char'
                Text = $Text.Substring($start, $i - $start)
                Start = $start
                End = $i
                Line = $startLine
                Column = $startCol
            })
            continue
        }

        $code = [int]$ch
        if (($code -ge 65 -and $code -le 90) -or ($code -ge 97 -and $code -le 122) -or $code -eq 95) {
            $start = $i
            $startLine = $line
            $startCol = $col
            $i += 1
            $col += 1
            while ($i -lt $n) {
                $c = [int]$Text[$i]
                if (($c -ge 65 -and $c -le 90) -or ($c -ge 97 -and $c -le 122) -or ($c -ge 48 -and $c -le 57) -or $c -eq 95) {
                    $i += 1
                    $col += 1
                } else {
                    break
                }
            }
            $tokenText = $Text.Substring($start, $i - $start)
            $kind = if ($script:GooseKeywords.Contains($tokenText)) { 'Keyword' } else { 'Identifier' }
            $tokens.Add([pscustomobject]@{
                Kind = $kind
                Text = $tokenText
                Start = $start
                End = $i
                Line = $startLine
                Column = $startCol
            })
            continue
        }

        if ($code -ge 48 -and $code -le 57) {
            $start = $i
            $startLine = $line
            $startCol = $col
            if ($ch -eq [char]48 -and $i + 1 -lt $n -and ($Text[$i + 1] -eq [char]120 -or $Text[$i + 1] -eq [char]88)) {
                $i += 2
                $col += 2
                while ($i -lt $n) {
                    $c = $Text[$i]
                    $cc = [int]$c
                    if (($cc -ge 48 -and $cc -le 57) -or ($cc -ge 65 -and $cc -le 70) -or ($cc -ge 97 -and $cc -le 102) -or $c -eq [char]95) {
                        $i += 1
                        $col += 1
                    } else {
                        break
                    }
                }
                if ($i + 1 -lt $n -and $Text[$i] -eq [char]46 -and $Text[$i + 1] -ne [char]46) {
                    $i += 1
                    $col += 1
                    while ($i -lt $n) {
                        $c = $Text[$i]
                        $cc = [int]$c
                        if (($cc -ge 48 -and $cc -le 57) -or ($cc -ge 65 -and $cc -le 70) -or ($cc -ge 97 -and $cc -le 102) -or $c -eq [char]95) {
                            $i += 1
                            $col += 1
                        } else {
                            break
                        }
                    }
                }
                if ($i -lt $n -and ($Text[$i] -eq [char]112 -or $Text[$i] -eq [char]80)) {
                    $i += 1
                    $col += 1
                    if ($i -lt $n -and ($Text[$i] -eq [char]43 -or $Text[$i] -eq [char]45)) {
                        $i += 1
                        $col += 1
                    }
                    while ($i -lt $n -and (([int]$Text[$i] -ge 48 -and [int]$Text[$i] -le 57) -or $Text[$i] -eq [char]95)) {
                        $i += 1
                        $col += 1
                    }
                }
            } else {
                $i += 1
                $col += 1
                while ($i -lt $n -and (([int]$Text[$i] -ge 48 -and [int]$Text[$i] -le 57) -or $Text[$i] -eq [char]95)) {
                    $i += 1
                    $col += 1
                }
                if ($i + 1 -lt $n -and $Text[$i] -eq [char]46 -and [int]$Text[$i + 1] -ge 48 -and [int]$Text[$i + 1] -le 57) {
                    $i += 1
                    $col += 1
                    while ($i -lt $n -and (([int]$Text[$i] -ge 48 -and [int]$Text[$i] -le 57) -or $Text[$i] -eq [char]95)) {
                        $i += 1
                        $col += 1
                    }
                }
                if ($i -lt $n -and ($Text[$i] -eq [char]101 -or $Text[$i] -eq [char]69)) {
                    $i += 1
                    $col += 1
                    if ($i -lt $n -and ($Text[$i] -eq [char]43 -or $Text[$i] -eq [char]45)) {
                        $i += 1
                        $col += 1
                    }
                    while ($i -lt $n -and (([int]$Text[$i] -ge 48 -and [int]$Text[$i] -le 57) -or $Text[$i] -eq [char]95)) {
                        $i += 1
                        $col += 1
                    }
                }
            }
            $tokens.Add([pscustomobject]@{
                Kind = 'Number'
                Text = $Text.Substring($start, $i - $start)
                Start = $start
                End = $i
                Line = $startLine
                Column = $startCol
            })
            continue
        }

        $start = $i
        $startLine = $line
        $startCol = $col
        if ($ch -eq $colon -and $i + 1 -lt $n -and $Text[$i + 1] -eq $colon) {
            $i += 2
            $col += 2
            $tokenText = '::'
        } else {
            $i += 1
            $col += 1
            $tokenText = [string]$ch
        }
        $tokens.Add([pscustomobject]@{
            Kind = 'Punct'
            Text = $tokenText
            Start = $start
            End = $i
            Line = $startLine
            Column = $startCol
        })
    }

    return $tokens.ToArray()
}
