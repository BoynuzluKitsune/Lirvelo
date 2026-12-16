$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationCore, PresentationFramework, WindowsBase

$repoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $repoRoot

[xml]$svg = Get-Content 'assets/icon/logo.svg' -Raw
$upperData = $svg.svg.path[0].d
$lowerData = $svg.svg.path[1].d
$upperColor = [Windows.Media.ColorConverter]::ConvertFromString($svg.svg.path[0].fill)
$lowerColor = [Windows.Media.ColorConverter]::ConvertFromString($svg.svg.path[1].fill)

function Render-AppIconTile([int]$size, [bool]$withShadow = $false) {
    $visual = [Windows.Media.DrawingVisual]::new()
    [Windows.Media.RenderOptions]::SetBitmapScalingMode($visual, [Windows.Media.BitmapScalingMode]::HighQuality)
    [Windows.Media.RenderOptions]::SetEdgeMode($visual, [Windows.Media.EdgeMode]::Unspecified)

    $ctx = $visual.RenderOpen()
    $ctx.PushTransform([Windows.Media.ScaleTransform]::new($size / 512.0, $size / 512.0))

    $pad = if ($size -le 32) { 12.0 } else { 20.0 }
    $tileSize = 512.0 - ($pad * 2.0)
    $radius = 112.0

    $bgBrush = [Windows.Media.LinearGradientBrush]::new(
        [Windows.Media.Color]::FromRgb(20, 34, 46),
        [Windows.Media.Color]::FromRgb(9, 15, 21),
        [Windows.Point]::new(0, 0),
        [Windows.Point]::new(0, 1)
    )
    $rimPen = [Windows.Media.Pen]::new(
        [Windows.Media.SolidColorBrush]::new([Windows.Media.Color]::FromArgb(72, 125, 211, 252)),
        $(if ($size -le 32) { 10.0 } else { 4.0 })
    )
    $ctx.DrawRoundedRectangle($bgBrush, $rimPen, [Windows.Rect]::new($pad, $pad, $tileSize, $tileSize), $radius, $radius)

    # Subtle upper ambient sheen inside the squircle
    $glowBrush = [Windows.Media.RadialGradientBrush]::new(
        [Windows.Media.Color]::FromArgb(46, 125, 211, 252),
        [Windows.Media.Color]::FromArgb(0, 125, 211, 252)
    )
    $glowBrush.GradientOrigin = [Windows.Point]::new(0.65, 0.22)
    $glowBrush.Center = [Windows.Point]::new(0.65, 0.22)
    $glowBrush.RadiusX = 0.72
    $glowBrush.RadiusY = 0.72
    $ctx.DrawRoundedRectangle($glowBrush, $null, [Windows.Rect]::new($pad, $pad, $tileSize, $tileSize), $radius, $radius)

    # Scale Phase-S mark slightly larger so it stays sharp at 16px-32px
    $markScale = if ($size -le 32) { 1.34 } else { 1.24 }
    $ctx.PushTransform([Windows.Media.TranslateTransform]::new(256.0, 256.0))
    $ctx.PushTransform([Windows.Media.ScaleTransform]::new($markScale, $markScale))
    $ctx.PushTransform([Windows.Media.TranslateTransform]::new(-256.0, -256.0))

    $ctx.DrawGeometry([Windows.Media.SolidColorBrush]::new($upperColor), $null, [Windows.Media.Geometry]::Parse($upperData))
    $ctx.DrawGeometry([Windows.Media.SolidColorBrush]::new($lowerColor), $null, [Windows.Media.Geometry]::Parse($lowerData))

    $ctx.Pop()
    $ctx.Pop()
    $ctx.Pop()
    $ctx.Pop()
    $ctx.Close()

    $bmp = [Windows.Media.Imaging.RenderTargetBitmap]::new($size, $size, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($visual)
    return $bmp
}

$sizes = @(16, 20, 24, 32, 40, 48, 64, 96, 128, 256)
$images = @()
$hiResBadge = $null
foreach ($size in $sizes) {
    $bmp = Render-AppIconTile $size
    if ($size -eq 256) { $hiResBadge = $bmp }
    $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $buf = [IO.MemoryStream]::new()
    $encoder.Save($buf)
    $images += ,($buf.ToArray())
}

$stream = [IO.MemoryStream]::new()
$writer = [IO.BinaryWriter]::new($stream)
$writer.Write([uint16]0)
$writer.Write([uint16]1)
$writer.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $dimByte = if ($sizes[$i] -ge 256) { 0 } else { [byte]$sizes[$i] }
    $writer.Write([byte]$dimByte)
    $writer.Write([byte]$dimByte)
    $writer.Write([uint16]0)
    $writer.Write([uint16]1)
    $writer.Write([uint16]32)
    $writer.Write([uint32]$images[$i].Length)
    $writer.Write([uint32]$offset)
    $offset += $images[$i].Length
}
foreach ($img in $images) { $writer.Write([byte[]]$img) }
[IO.File]::WriteAllBytes((Join-Path $repoRoot 'windows/runner/resources/app_icon.ico'), $stream.ToArray())

function Save-Bmp([Windows.Media.DrawingVisual]$view, [int]$w, [int]$h, [string]$outPath) {
    $render = [Windows.Media.Imaging.RenderTargetBitmap]::new($w, $h, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $render.Render($view)
    $bmp = [Windows.Media.Imaging.BmpBitmapEncoder]::new()
    $bmp.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($render))
    $out = [IO.File]::Create($outPath)
    try { $bmp.Save($out) } finally { $out.Dispose() }
}

# 1. Cover artwork (328x628) for Inno Setup Welcome/Finish pages
$coverW = 328.0
$coverH = 628.0
$coverView = [Windows.Media.DrawingVisual]::new()
[Windows.Media.RenderOptions]::SetBitmapScalingMode($coverView, [Windows.Media.BitmapScalingMode]::HighQuality)
$ctx = $coverView.RenderOpen()

$coverBg = [Windows.Media.LinearGradientBrush]::new(
    [Windows.Media.Color]::FromRgb(10, 17, 23),
    [Windows.Media.Color]::FromRgb(16, 30, 43),
    [Windows.Point]::new(0.2, 0),
    [Windows.Point]::new(0.8, 1)
)
$ctx.DrawRectangle($coverBg, $null, [Windows.Rect]::new(0, 0, $coverW, $coverH))

$ambientGlow = [Windows.Media.RadialGradientBrush]::new(
    [Windows.Media.Color]::FromArgb(72, 56, 134, 178),
    [Windows.Media.Color]::FromArgb(0, 10, 17, 23)
)
$ambientGlow.Center = [Windows.Point]::new(0.68, 0.34)
$ambientGlow.GradientOrigin = [Windows.Point]::new(0.68, 0.34)
$ambientGlow.RadiusX = 0.85
$ambientGlow.RadiusY = 0.65
$ctx.DrawRectangle($ambientGlow, $null, [Windows.Rect]::new(0, 0, $coverW, $coverH))

# Subtle acoustic vinyl grooves centered behind emblem
$grooveCenter = [Windows.Point]::new(164.0, 260.0)
for ($r = 92; $r -le 272; $r += 6) {
    $alpha = [byte][Math]::Max(8, [Math]::Min(36, 40 - ($r - 92) * 0.14))
    $pen = [Windows.Media.Pen]::new(
        [Windows.Media.SolidColorBrush]::new([Windows.Media.Color]::FromArgb($alpha, 125, 211, 252)),
        1.0
    )
    $ctx.DrawEllipse($null, $pen, $grooveCenter, $r, $r)
}

# Soft elevation shadow behind icon badge
$shadowBrush = [Windows.Media.RadialGradientBrush]::new(
    [Windows.Media.Color]::FromArgb(145, 0, 0, 0),
    [Windows.Media.Color]::FromArgb(0, 0, 0, 0)
)
$ctx.DrawEllipse($shadowBrush, $null, [Windows.Point]::new(164.0, 268.0), 96.0, 96.0)

# Centered 152x152 crisp app icon badge
$badgeSide = 152.0
$ctx.DrawImage($hiResBadge, [Windows.Rect]::new(($coverW - $badgeSide) / 2.0, 260.0 - ($badgeSide / 2.0), $badgeSide, $badgeSide))

# Clean wordmark + tagline below badge
$typefaceBold = [Windows.Media.Typeface]::new(
    [Windows.Media.FontFamily]::new('Segoe UI'),
    [Windows.FontStyles]::Normal,
    [Windows.FontWeights]::Bold,
    [Windows.FontStretches]::Normal
)
$titleText = [Windows.Media.FormattedText]::new(
    'Lirvelo',
    [System.Globalization.CultureInfo]::InvariantCulture,
    [Windows.FlowDirection]::LeftToRight,
    $typefaceBold,
    30.0,
    [Windows.Media.SolidColorBrush]::new([Windows.Media.Color]::FromRgb(237, 246, 252)),
    96.0
)
$ctx.DrawText($titleText, [Windows.Point]::new(($coverW - $titleText.Width) / 2.0, 366.0))

# Subtle accent rule
$ruleBrush = [Windows.Media.SolidColorBrush]::new([Windows.Media.Color]::FromArgb(170, 125, 211, 252))
$ctx.DrawRoundedRectangle($ruleBrush, $null, [Windows.Rect]::new(($coverW - 36.0) / 2.0, 412.0, 36.0, 3.0), 1.5, 1.5)

# Right-edge subtle separator
$edgePen = [Windows.Media.Pen]::new(
    [Windows.Media.SolidColorBrush]::new([Windows.Media.Color]::FromArgb(50, 125, 211, 252)),
    1.0
)
$ctx.DrawLine($edgePen, [Windows.Point]::new($coverW - 0.5, 0), [Windows.Point]::new($coverW - 0.5, $coverH))
$ctx.Close()
Save-Bmp $coverView 328 628 (Join-Path $repoRoot 'windows/runner/resources/cover.bmp')

# 2. Header artwork (110x110) for dark Inno Setup interior pages
$headerView = [Windows.Media.DrawingVisual]::new()
[Windows.Media.RenderOptions]::SetBitmapScalingMode($headerView, [Windows.Media.BitmapScalingMode]::HighQuality)
$hctx = $headerView.RenderOpen()
$headerBg = [Windows.Media.SolidColorBrush]::new([Windows.Media.Color]::FromRgb(11, 17, 22))
$hctx.DrawRectangle($headerBg, $null, [Windows.Rect]::new(0, 0, 110, 110))
$hSide = 88.0
$hctx.DrawImage($hiResBadge, [Windows.Rect]::new((110.0 - $hSide) / 2.0, (110.0 - $hSide) / 2.0, $hSide, $hSide))
$hctx.Close()
Save-Bmp $headerView 110 110 (Join-Path $repoRoot 'windows/runner/resources/header.bmp')

Write-Host 'Generated app_icon.ico, cover.bmp, and header.bmp successfully.'
