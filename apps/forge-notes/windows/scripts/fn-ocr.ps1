<#
  fn-ocr.ps1 - reads the text in caption frames for Forge Notes, with
  Windows' own text recognition (Windows.Media.Ocr; the languages of the
  user's Windows profile that have OCR, at least English).

    powershell -NoProfile -ExecutionPolicy Bypass -File fn-ocr.ps1 -Frames <dir> -Out <file.jsonl>

  For each .png in <dir> (in name order), one JSON line:
    {"frame":"000001.png","lines":[{"text":"...","x":0,"y":0,"w":0,"h":0}, ...]}
  x/y/w/h are the line's box in pixels; h is the height of its letters,
  which tells a speaker's name (smaller) from the caption text. The engine
  (lib/caption_ocr.dart) turns these into who-said-what.
  Progress on stderr as "progress = N%".
#>
param(
  [Parameter(Mandatory = $true)] [string]$Frames,
  [Parameter(Mandatory = $true)] [string]$Out
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType = WindowsRuntime]
$null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]

# WinRT async from Windows PowerShell 5.1: through .NET's AsTask.
$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
  $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1
function Wait-WinRt($op, [Type]$type) {
  $task = $asTask.MakeGenericMethod($type).Invoke($null, @($op))
  [void]$task.Wait(-1)
  $task.Result
}

$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if ($null -eq $engine) { $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage([Windows.Globalization.Language]::new('en-US')) }
if ($null -eq $engine) { [Console]::Error.WriteLine('fn-ocr: Windows text recognition is not available'); exit 1 }

$utf8 = New-Object System.Text.UTF8Encoding($false)
$writer = New-Object System.IO.StreamWriter($Out, $false, $utf8)
$files = @(Get-ChildItem -LiteralPath $Frames -Filter *.png | Sort-Object Name)
$last = -1
try {
  for ($i = 0; $i -lt $files.Count; $i++) {
    $f = $files[$i]
    $lines = @()
    $stream = $null
    try {
      $sf = Wait-WinRt ([Windows.Storage.StorageFile]::GetFileFromPathAsync($f.FullName)) ([Windows.Storage.StorageFile])
      $stream = Wait-WinRt ($sf.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
      $dec = Wait-WinRt ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
      $bmp = Wait-WinRt ($dec.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
      $res = Wait-WinRt ($engine.RecognizeAsync($bmp)) ([Windows.Media.Ocr.OcrResult])
      foreach ($l in $res.Lines) {
        $x0 = [double]::MaxValue; $y0 = [double]::MaxValue; $x1 = 0; $y1 = 0
        foreach ($wd in $l.Words) {
          $r = $wd.BoundingRect
          $x0 = [Math]::Min($x0, $r.X); $y0 = [Math]::Min($y0, $r.Y)
          $x1 = [Math]::Max($x1, $r.X + $r.Width); $y1 = [Math]::Max($y1, $r.Y + $r.Height)
        }
        if ($l.Words.Count -eq 0) { continue }
        $lines += [ordered]@{ text = $l.Text; x = [int]$x0; y = [int]$y0; w = [int]($x1 - $x0); h = [int]($y1 - $y0) }
      }
    } catch {
      [Console]::Error.WriteLine("fn-ocr: $($f.Name): $($_.Exception.Message)")
    } finally {
      if ($stream) { $stream.Dispose() }
    }
    $writer.WriteLine((ConvertTo-Json -Compress -Depth 4 ([ordered]@{ frame = $f.Name; lines = @($lines) })))
    $pct = [int](($i + 1) * 100 / $files.Count)
    if ($pct -ne $last) { [Console]::Error.WriteLine("progress = $pct%"); $last = $pct }
  }
} finally {
  $writer.Close()
}
