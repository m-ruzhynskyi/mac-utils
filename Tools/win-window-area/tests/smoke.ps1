# Live check on Windows (CI): a test program with two windows whose titles do not contain its name, then one
# main window with an MDI child and an off-screen taskbar tab window.
# ASCII only: Windows PowerShell reads files without BOM as ANSI.
param([Parameter(Mandatory)][string]$Source)
$ErrorActionPreference = 'Continue'
$dir = Join-Path ([IO.Path]::GetTempPath()) ("mu-area-" + [guid]::NewGuid())
New-Item -ItemType Directory $dir | Out-Null
$tool = Join-Path $dir 'win-window-area.exe'
Copy-Item $Source $tool
$app = Join-Path $dir 'twowindows.exe'
Add-Type -OutputAssembly $app -OutputType WindowsApplication -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System; using System.Drawing; using System.Windows.Forms;
static class P {
    static Form Make(string title, int x, int y, int w, int h) {
        var f = new Form { Text = title, FormBorderStyle = FormBorderStyle.None, StartPosition = FormStartPosition.Manual, TopMost = true };
        f.Bounds = new Rectangle(x, y, w, h); f.Show(); return f;
    }
    [STAThread] static void Main(string[] args) {
        if (args.Length > 0 && args[0].StartsWith("size")) {
            var f = new Form { Text = "Sized", StartPosition = FormStartPosition.Manual };
            f.Bounds = new Rectangle(150, 120, 420, 310);
            if (args[0] == "size-min") f.MinimumSize = new Size(900, 650);
            f.Show();
            if (args[0] == "size-max") f.WindowState = FormWindowState.Maximized;
            if (args[0] == "size-tray") f.WindowState = FormWindowState.Minimized;
            Application.Run();
            return;
        }
        if (args.Length > 0 && args[0] != "move") {
            var main = new Form { Text = "Main Frame", FormBorderStyle = FormBorderStyle.None, StartPosition = FormStartPosition.Manual, IsMdiContainer = true };
            main.Bounds = new Rectangle(200, 150, 400, 300); main.Show();
            new Form { Text = "Inner Journal", MdiParent = main }.Show();
            Make("Tab Thumbnail", -5000, -5000, 300, 200);
            if (args[0] == "minimized") main.WindowState = FormWindowState.Minimized;
            Application.Run();
            return;
        }
        Make("Journal A", 100, 100, 300, 200);
        var b = Make("Journal B", 500, 300, 250, 150);
        b.Activate(); b.BringToFront();
        if (args.Length > 0) {
            var move = new Timer { Interval = 5000 }; move.Tick += delegate { move.Stop(); b.Location = new Point(520, 310); }; move.Start();
            var quit = new Timer { Interval = 9000 }; quit.Tick += delegate { Application.Exit(); }; quit.Start();
        }
        Application.Run();
    }
}
'@
$script:failed = 0
function Check($name, $text, $pattern) {
    if ("$text" -match $pattern) { Write-Host "ok   $name" } else { Write-Host "FAIL $name`n  expected: $pattern`n  got: $text"; $script:failed++ }
}
$active = 'MU-AREA x=500 y=300 w=250 h=150 screen='
$p = Start-Process $app -PassThru
Start-Sleep 3
Check 'nothing found, no console input: exits' $('' | & $tool no-such-program 2>$null; "code $LASTEXITCODE") 'code 1'
Check 'by title of any window' (& $tool 'journal a' 2>$null) $active
Check 'by exe path: the active window' (& $tool $app 2>$null) $active
Check 'only the path is remembered' (Get-Content (Join-Path $dir 'win-window-area.txt')) ('^' + [regex]::Escape($app) + '$')
Check 'Windows scale is in the line' (& $tool 2>$null) 'monitor=1 scale=\d+'
Check 'remembered program' (& $tool 2>$null) $active
Check 'all windows in one frame' (& $tool --all 2>$null) 'MU-AREA x=100 y=100 w=650 h=350 screen='
Remove-Item (Join-Path $dir 'win-window-area.txt')
Check 'chosen from the list by a pasted path' ("`"$app`"" | & $tool --choose 2>$null) $active
$list = '' | & $tool --choose 2>&1 | Out-String
Check 'list is grouped by program' $list '(?s)\d+\. twowindows\.exe .*Journal B.*Journal A'
Stop-Process $p

$p = Start-Process $app -ArgumentList move -PassThru
Start-Sleep 2
$out = Join-Path $dir 'watch.txt'
$w = Start-Process $tool -ArgumentList "`"$app`"", '--watch' -RedirectStandardOutput $out -RedirectStandardError (Join-Path $dir 'watch-err.txt') -PassThru -WindowStyle Hidden
$ended = $w.WaitForExit(20000)
if (-not $ended) { Stop-Process $w }
$text = Get-Content $out -Raw
Check 'watch: first area' $text $active
Check 'watch: after the move' $text 'MU-AREA x=520 y=310 w=250 h=150 screen='
Check 'watch: exits when the program closes' "$ended" 'True'

$frame = 'MU-AREA x=200 y=150 w=400 h=300 screen='
$p = Start-Process $app -ArgumentList mdi -PassThru
Start-Sleep 3
Check 'MDI child title leads to the main window' (& $tool 'inner journal' 2>$null) $frame
Check 'taskbar tab title leads to the main window' (& $tool 'tab thumbnail' 2>$null) $frame
Check 'by the folder of the program' (& $tool $dir 2>$null) $frame
Stop-Process $p

$p = Start-Process $app -ArgumentList minimized -PassThru
Start-Sleep 3
$err = Join-Path $dir 'min-err.txt'
$w = Start-Process $tool -ArgumentList '"inner journal"' -RedirectStandardError $err -RedirectStandardOutput (Join-Path $dir 'min-out.txt') -PassThru -WindowStyle Hidden
if (-not $w.WaitForExit(10000)) { Stop-Process $w }
$expand = -join (0x0420, 0x043E, 0x0437, 0x0433, 0x043E, 0x0440, 0x043D | ForEach-Object { [char]$_ })
Check 'minimized: asks to restore, not "not found"' (Get-Content $err -Raw -Encoding UTF8) $expand
Stop-Process $p

# Size of the window itself. State is read from the test process: 0 normal, 1 minimized, 2 maximized.
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class U {
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out R r);
    [StructLayout(LayoutKind.Sequential)] struct R { public int L, T, Ri, B; }
    public static string State(IntPtr h) { R r; GetWindowRect(h, out r); return (IsIconic(h) ? 1 : IsZoomed(h) ? 2 : 0) + " " + r.L + "," + r.T + "," + r.Ri + "," + r.B; }
}
'@
function Numbers($text) { if ("$text" -match 'x=(\d+) y=(\d+) w=(\d+) h=(\d+) screen=(\d+)x(\d+)') { 1..6 | ForEach-Object { [int]$Matches[$_] } } else { 0, 0, 0, 0, 1, 1 } }
$screen = (Get-CimInstance Win32_VideoController | Select-Object -First 1 | ForEach-Object { "$($_.CurrentHorizontalResolution)x$($_.CurrentVerticalResolution)" })
foreach ($case in 'size', 'size-max', 'size-tray') {
    $p = Start-Process $app -ArgumentList $case -PassThru
    Start-Sleep 3
    $p.Refresh(); $h = $p.MainWindowHandle
    $before = [U]::State($h)
    $small = Numbers (& $tool $app --zoom 1 2>$null)
    $medium = Numbers (& $tool $app --zoom 2 2>$null)
    $large = Numbers (& $tool $app --zoom 3 2>$null)
    Write-Host "     ${case}: before $before; areas $small / $medium / $large"
    $ratio = [Math]::Abs($large[2] / [Math]::Max(1, $large[3]) - $large[4] / $large[5]) -lt 0.02
    Check "${case}: screen proportions, three sizes" "$ratio $($small[2] -gt $medium[2]) $($medium[2] -gt $large[2]) $($large[2] -gt 0)" 'True True True True'
    & $tool --back 2>$null | Out-Null
    & $tool --back 2>$null | Out-Null
    Start-Sleep 1
    Check "${case}: size, place and state are back" ([U]::State($h)) ('^' + [regex]::Escape($before) + '$')
    Check "${case}: nothing left to restore" "$(Test-Path (Join-Path $dir 'win-window-area-back.txt'))" 'False'
    Stop-Process $p
}
$p = Start-Process $app -ArgumentList size-min -PassThru
Start-Sleep 3
$limited = Numbers (& $tool $app --zoom 3 2>$null)
Check 'minimum size of the program: the real area is used' "$($limited[2] -ge 880) $($limited[3] -ge 630)" 'True True'
Stop-Process $p
Check 'screen resolution is untouched' (Get-CimInstance Win32_VideoController | Select-Object -First 1 | ForEach-Object { "$($_.CurrentHorizontalResolution)x$($_.CurrentVerticalResolution)" }) ('^' + [regex]::Escape($screen) + '$')
exit $script:failed
