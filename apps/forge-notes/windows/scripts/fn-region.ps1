<#
  fn-region.ps1 - lets the user drag a box around the captions on screen, for
  Forge Notes' "Captions" recordings. Dims every screen; drag to draw the box,
  Enter keeps the box shown (the last one, passed as -Current), Esc cancels.

    powershell -NoProfile -ExecutionPolicy Bypass -File fn-region.ps1 [-Current x,y,w,h]

  Prints "x,y,w,h" in real screen pixels (what ffmpeg's gdigrab takes,
  measured from the main screen's top-left; other screens can be negative),
  or nothing if cancelled.
#>
param([string]$Current = '')
$ErrorActionPreference = 'Stop'
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class FnDpi {
  [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
}
'@
# Per-monitor aware (v2): coordinates in real pixels on every screen.
[void][FnDpi]::SetProcessDpiAwarenessContext([IntPtr]::new(-4))
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
$form = New-Object System.Windows.Forms.Form
$form.FormBorderStyle = 'None'
$form.StartPosition = 'Manual'
$form.Bounds = $vs
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.BackColor = [System.Drawing.Color]::Black
$form.Opacity = 0.45
$form.Cursor = [System.Windows.Forms.Cursors]::Cross
$form.KeyPreview = $true
$form.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($form, $true, $null)

$script:rect = [System.Drawing.Rectangle]::Empty   # in form coordinates
if ($Current -match '^(-?\d+),(-?\d+),(\d+),(\d+)$') {
  $script:rect = New-Object System.Drawing.Rectangle(([int]$Matches[1] - $vs.X), ([int]$Matches[2] - $vs.Y), [int]$Matches[3], [int]$Matches[4])
}
$script:start = $null
$script:result = ''

$font = New-Object System.Drawing.Font('Segoe UI', 16)
$form.Add_Paint({
  param($s, $e)
  $g = $e.Graphics
  $msg = 'Drag a box around the captions.   Enter: use the box   Esc: cancel'
  $size = $g.MeasureString($msg, $font)
  $primary = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $x = $primary.X - $vs.X + ($primary.Width - $size.Width) / 2
  $g.FillRectangle([System.Drawing.Brushes]::White, $x - 12, 28, $size.Width + 24, $size.Height + 12)
  $g.DrawString($msg, $font, [System.Drawing.Brushes]::Black, $x, 34)
  if ($script:rect.Width -gt 0) {
    $g.FillRectangle([System.Drawing.Brushes]::White, $script:rect)
    $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::DeepSkyBlue, 4)
    $g.DrawRectangle($pen, $script:rect)
    $pen.Dispose()
  }
})
$form.Add_MouseDown({
  param($s, $e)
  if ($e.Button -eq 'Left') { $script:start = $e.Location; $script:rect = [System.Drawing.Rectangle]::Empty; $form.Invalidate() }
})
$form.Add_MouseMove({
  param($s, $e)
  if ($null -ne $script:start) {
    $x0 = [Math]::Min($script:start.X, $e.X); $y0 = [Math]::Min($script:start.Y, $e.Y)
    $script:rect = New-Object System.Drawing.Rectangle($x0, $y0, [Math]::Abs($e.X - $script:start.X), [Math]::Abs($e.Y - $script:start.Y))
    $form.Invalidate()
  }
})
function Complete-Selection {
  if ($script:rect.Width -ge 40 -and $script:rect.Height -ge 20) {
    # Even sizes: the video encoder needs them.
    $w = $script:rect.Width - ($script:rect.Width % 2); $h = $script:rect.Height - ($script:rect.Height % 2)
    $script:result = '{0},{1},{2},{3}' -f ($script:rect.X + $vs.X), ($script:rect.Y + $vs.Y), $w, $h
    $form.Close()
  }
}
$form.Add_MouseUp({
  param($s, $e)
  if ($null -ne $script:start) { $script:start = $null; Complete-Selection }
})
$form.Add_KeyDown({
  param($s, $e)
  if ($e.KeyCode -eq 'Escape') { $script:result = ''; $form.Close() }
  elseif ($e.KeyCode -eq 'Enter') { Complete-Selection }
})
$form.Add_Shown({ $form.Activate() })
[void]$form.ShowDialog()
if ($script:result) { [Console]::Out.WriteLine($script:result) }
