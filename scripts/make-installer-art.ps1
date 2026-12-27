# Draws the pictures of the Windows installers, in rust/app/installer, from the logo and
# kirloi's marks. Run it again only when one of them changes:
#   powershell -ExecutionPolicy Bypass -File scripts\make-installer-art.ps1
# WPF does the drawing: every Windows has it, and it reads the paths of an SVG as they are.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationCore, WindowsBase

$root = Split-Path $PSScriptRoot
$out = Join-Path $root 'rust\app\installer'
[void](New-Item -ItemType Directory -Force $out)

# kirloi's own red, as on the Mac's disk image.
$red = [Windows.Media.SolidColorBrush][Windows.Media.Color]::FromRgb(0xFF, 0, 0x2B)
$white = [Windows.Media.Brushes]::White

# The first path of a drawing. EvenOdd, or the holes of the letters fill up.
function Read-Shape($file) {
    $text = [IO.File]::ReadAllText((Join-Path $root "Assets\dmg\$file"))
    $shape = [Windows.Media.Geometry]::Parse('F0 ' + [regex]::Match($text, '<path[^>]*?\sd="([^"]+)"').Groups[1].Value)
    $shape.Freeze()
    $shape
}
$mark = Read-Shape 'kirloi.svg'
$word = Read-Shape 'header.svg'

$logo = New-Object Windows.Media.Imaging.BitmapImage
$logo.BeginInit()
$logo.CacheOption = 'OnLoad'
$logo.UriSource = New-Object Uri (Join-Path $root 'Assets\icon.png')
$logo.EndInit()

function Add-Shape($to, $shape, $x, $y, $height) {
    $scale = $height / $shape.Bounds.Height
    $place = New-Object Windows.Media.Matrix $scale, 0, 0, $scale, ($x - $shape.Bounds.X * $scale), ($y - $shape.Bounds.Y * $scale)
    $to.PushTransform((New-Object Windows.Media.MatrixTransform $place))
    $to.DrawGeometry($white, $null, $shape)
    $to.Pop()
}

function Add-Logo($to, $x, $y, $size) {
    # Drawn through a group: only there does WPF take the good way of making a picture smaller.
    $group = New-Object Windows.Media.DrawingGroup
    [Windows.Media.RenderOptions]::SetBitmapScalingMode($group, 'HighQuality')
    $group.Children.Add((New-Object Windows.Media.ImageDrawing $logo, (New-Object Windows.Rect $x, $y, $size, $size)))
    $to.DrawDrawing($group)
}

# The column beside the first and last page: the logo, and kirloi's name on red under it.
function Add-Column($to, $height) {
    Add-Logo $to 30 58 104
    $to.DrawRectangle($red, $null, (New-Object Windows.Rect 0, ($height - 84), 164, 84))
    Add-Shape $to $mark 29 ($height - 50) 16
    Add-Shape $to $word 52 ($height - 50) 16
}

function Save-Picture($name, $width, $height, $draw) {
    $visual = New-Object Windows.Media.DrawingVisual
    $to = $visual.RenderOpen()
    # The installers write in black over these, so what is behind the words stays white.
    $to.DrawRectangle($white, $null, (New-Object Windows.Rect 0, 0, $width, $height))
    & $draw $to
    $to.Close()
    $picture = New-Object Windows.Media.Imaging.RenderTargetBitmap $width, $height, 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
    $picture.Render($visual)
    # Neither installer reads a bitmap with transparency.
    $plain = New-Object Windows.Media.Imaging.FormatConvertedBitmap $picture, ([Windows.Media.PixelFormats]::Bgr24), $null, 0
    $encoder = New-Object Windows.Media.Imaging.BmpBitmapEncoder
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($plain))
    $file = [IO.File]::Create((Join-Path $out $name))
    try { $encoder.Save($file) } finally { $file.Close() }
}

# The sizes are the installers' own: any other is stretched.
Save-Picture 'msi-dialog.bmp' 493 312 { param($to) Add-Column $to 312 }
Save-Picture 'msi-banner.bmp' 493 58 { param($to) Add-Logo $to 441 8 42 }
Save-Picture 'setup-side.bmp' 164 314 { param($to) Add-Column $to 314 }
Save-Picture 'setup-header.bmp' 150 57 { param($to) Add-Logo $to 100 8 42 }
Write-Output "Drew $out"
