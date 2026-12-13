<#
.SYNOPSIS
    Silently reapplies ModernUI3's login theme, root icons, and redirect shim if overwritten by a Blue Iris update.

.DESCRIPTION
    Self-contained post-update check designed to run as NT AUTHORITY\SYSTEM via Windows Task Scheduler
    (registered by install.ps1 -ThemeLogin -AutoReapply). Performs zero disk writes when ModernUI3 hooks
    and icons are already intact, and exits quietly if ModernUI3 has been uninstalled.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$TargetPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$BeginMarker    = '// === BEGIN MODERNUI3 REDIRECT ==='
$EndMarker      = '// === END MODERNUI3 REDIRECT ==='
$LoginHeadBegin = '<!-- === BEGIN MODERNUI3 LOGIN HEAD === -->'
$LoginHeadEnd   = '<!-- === END MODERNUI3 LOGIN HEAD === -->'
$LoginBodyBegin = '<!-- === BEGIN MODERNUI3 LOGIN BODY === -->'
$LoginBodyEnd   = '<!-- === END MODERNUI3 LOGIN BODY === -->'

function Write-Utf8NoBomCrlf {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$Content
    )
    $crlf = [regex]::Replace($Content, "`r?`n", "`r`n")
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($FilePath, $crlf, $utf8NoBom)
}

function Test-FilesEqual {
    param(
        [Parameter(Mandatory = $true)][string]$PathA,
        [Parameter(Mandatory = $true)][string]$PathB
    )
    if (-not (Test-Path -LiteralPath $PathA -PathType Leaf) -or -not (Test-Path -LiteralPath $PathB -PathType Leaf)) {
        return $false
    }
    $itemA = Get-Item -LiteralPath $PathA
    $itemB = Get-Item -LiteralPath $PathB
    if ($itemA.Length -ne $itemB.Length) {
        return $false
    }
    $hashA = (Get-FileHash -LiteralPath $PathA -Algorithm SHA256).Hash
    $hashB = (Get-FileHash -LiteralPath $PathB -Algorithm SHA256).Hash
    return ($hashA -eq $hashB)
}

function Get-InstalledModernUI3Version {
    param([Parameter(Mandatory = $true)][string]$ModernHtmPath)
    if (Test-Path -LiteralPath $ModernHtmPath -PathType Leaf) {
        $content = [System.IO.File]::ReadAllText($ModernHtmPath, [System.Text.Encoding]::UTF8)
        $m = [regex]::Match($content, 'var\s+ui_version\s*=\s*"([^"]+)"\s*;')
        if ($m.Success) {
            return $m.Groups[1].Value
        }
    }
    return '1.0.0'
}

try {
    $destRoot = [System.IO.Path]::GetFullPath($TargetPath).TrimEnd('\', '/')
    $modernHtmPath = Join-Path $destRoot 'modernui3.htm'
    $appletModernDir = Join-Path $destRoot 'applet\modernui3'

    # Exit quietly if ModernUI3 is no longer installed
    if (-not (Test-Path -LiteralPath $destRoot -PathType Container) `
        -or -not (Test-Path -LiteralPath $modernHtmPath -PathType Leaf) `
        -or -not (Test-Path -LiteralPath $appletModernDir -PathType Container)) {
        exit 0
    }

    # 1. Reapply login.htm hooks if missing (overwritten by Blue Iris update)
    $loginPath = Join-Path $destRoot 'login.htm'
    if (Test-Path -LiteralPath $loginPath -PathType Leaf) {
        $content = [System.IO.File]::ReadAllText($loginPath, [System.Text.Encoding]::UTF8)
        $headPattern = "(?s)$([regex]::Escape($LoginHeadBegin)).*?$([regex]::Escape($LoginHeadEnd))"
        $bodyPattern = "(?s)$([regex]::Escape($LoginBodyBegin)).*?$([regex]::Escape($LoginBodyEnd))"
        $hasHead = [regex]::IsMatch($content, $headPattern)
        $hasBody = [regex]::IsMatch($content, $bodyPattern)

        if (-not $hasHead -or -not $hasBody) {
            # If neither marker pair exists (or no backup exists yet), save fresh stock login.htm as .bak
            $backupPath = "$loginPath.modernui3.bak"
            if ((-not $hasHead -and -not $hasBody) -or -not (Test-Path -LiteralPath $backupPath -PathType Leaf)) {
                Copy-Item -LiteralPath $loginPath -Destination $backupPath -Force
            }

            $uiVersion = Get-InstalledModernUI3Version -ModernHtmPath $modernHtmPath
            $headTemplate = @'
__HEAD_BEGIN__
	<style type="text/css">html,body{background:#090D14!important;color-scheme:dark;}</style>
	<link href="applet/modernui3/login-theme.css?v=__VERSION__" rel="stylesheet" />
	<script type="text/javascript">(function(){try{var vp=document.querySelector('meta[name="viewport"]');if(vp&&vp.content.indexOf('viewport-fit')===-1)vp.content+=', viewport-fit=cover';var tc=document.querySelector('meta[name="theme-color"]');if(tc)tc.content='#090D14';var cs=document.querySelector('meta[name="color-scheme"]');if(!cs){cs=document.createElement('meta');cs.name='color-scheme';cs.content='dark';document.head.appendChild(cs);}var m=document.getElementById('ui3manifest');if(m)m.href='applet/modernui3/manifest.json?v=__VERSION__';var i1=document.getElementById('ui3launcher1');if(i1)i1.href='applet/modernui3/logos/launcher-icon48.png?v=__VERSION__';var i2=document.getElementById('ui3launcher2');if(i2)i2.href='applet/modernui3/logos/launcher-icon256_ios.webp?v=__VERSION__';}catch(e){}})();</script>
__HEAD_END__
'@
            $bodyTemplate = @'
__BODY_BEGIN__
	<script src="applet/modernui3/login-theme.js?v=__VERSION__"></script>
__BODY_END__
'@
            $headBlock = $headTemplate.Replace('__HEAD_BEGIN__', $LoginHeadBegin).Replace('__HEAD_END__', $LoginHeadEnd).Replace('__VERSION__', $uiVersion)
            $bodyBlock = $bodyTemplate.Replace('__BODY_BEGIN__', $LoginBodyBegin).Replace('__BODY_END__', $LoginBodyEnd).Replace('__VERSION__', $uiVersion)

            $modified = $false
            if (-not $hasHead -and [regex]::IsMatch($content, '(?i)</head>')) {
                $headCloseRx = New-Object System.Text.RegularExpressions.Regex('(?i)</head>')
                $content = $headCloseRx.Replace(
                    $content,
                    [System.Text.RegularExpressions.MatchEvaluator]{ param($m) "$headBlock`r`n$($m.Value)" },
                    1
                )
                $modified = $true
            }
            if (-not $hasBody -and [regex]::IsMatch($content, '(?i)</body>')) {
                $bodyCloseRx = New-Object System.Text.RegularExpressions.Regex('(?i)</body>')
                $content = $bodyCloseRx.Replace(
                    $content,
                    [System.Text.RegularExpressions.MatchEvaluator]{ param($m) "$bodyBlock`r`n$($m.Value)" },
                    1
                )
                $modified = $true
            }
            if ($modified) {
                Write-Utf8NoBomCrlf -FilePath $loginPath -Content $content
            }
        }
    }

    # 2. Reapply root icons if overwritten or missing
    $iconPairs = @(
        @{ Src = 'applet\modernui3\favicon.ico';  Dst = 'favicon.ico' },
        @{ Src = 'applet\modernui3\BlueIris.png'; Dst = 'BlueIris.png' }
    )
    foreach ($pair in $iconPairs) {
        $srcPath = Join-Path $destRoot $pair.Src
        $dstPath = Join-Path $destRoot $pair.Dst
        if ((Test-Path -LiteralPath $srcPath -PathType Leaf) -and -not (Test-FilesEqual -PathA $srcPath -PathB $dstPath)) {
            if (Test-Path -LiteralPath $dstPath -PathType Leaf) {
                Copy-Item -LiteralPath $dstPath -Destination "$dstPath.modernui3.bak" -Force
            }
            Copy-Item -LiteralPath $srcPath -Destination $dstPath -Force
        }
    }

    # 3. Safety check: ensure redirect shim in ui3\ui3-local-overrides.js is intact
    $shimSourcePath = Join-Path $destRoot 'modernui3\redirect-shim.js'
    $ui3Dir = Join-Path $destRoot 'ui3'
    $overridesPath = Join-Path $ui3Dir 'ui3-local-overrides.js'
    if ((Test-Path -LiteralPath $shimSourcePath -PathType Leaf) -and (Test-Path -LiteralPath $ui3Dir -PathType Container)) {
        $shimNeeded = $true
        $existingOverrides = ''
        if (Test-Path -LiteralPath $overridesPath -PathType Leaf) {
            $existingOverrides = [System.IO.File]::ReadAllText($overridesPath, [System.Text.Encoding]::UTF8)
            $markerPattern = "(?s)$([regex]::Escape($BeginMarker)).*?$([regex]::Escape($EndMarker))"
            if ([regex]::IsMatch($existingOverrides, $markerPattern)) {
                $shimNeeded = $false
            }
        }
        if ($shimNeeded) {
            $shimBody = [System.IO.File]::ReadAllText($shimSourcePath, [System.Text.Encoding]::UTF8).TrimEnd("`r", "`n")
            $fenced = "$BeginMarker`r`n$shimBody`r`n$EndMarker"
            if ([string]::IsNullOrWhiteSpace($existingOverrides)) {
                $updated = "$fenced`r`n"
            } else {
                $trimmedExisting = $existingOverrides.TrimStart("`r", "`n")
                $updated = "$fenced`r`n`r`n$trimmedExisting"
            }
            Write-Utf8NoBomCrlf -FilePath $overridesPath -Content $updated
        }
    }

    exit 0
} catch {
    Write-Error $_.Exception.Message
    exit 1
}
