# Tests how the smooth-scroll mod turns wheel notches into finger movement, with a stand-in for the
# virtual touchpad and a simulated clock. Scrolls nothing and needs no administrator rights:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\SmoothScroll.Tests.ps1
$ErrorActionPreference = 'Stop'
$mod = Join-Path (Split-Path -Parent $PSScriptRoot) 'mods\smooth-scroll\smooth-scroll.ps1'
$source = [regex]::Match([IO.File]::ReadAllText($mod), "(?s)\`$source = @'\r?\n(.*?)\r?\n'@").Groups[1].Value
$references = @{ ReferencedAssemblies = @('System.Windows.Forms', 'System.Drawing') }
if ($PSVersionTable.PSEdition -eq 'Core') {
    # The helper always runs in Windows PowerShell. Here, only the motion logic can be compiled.
    $references = @{}
    $motion = [regex]::Match($source, '(?s)    public sealed class ScrollMotion.*?(?=\r?\n    // Receives the wheel)').Value
    $source = "using System;`nusing System.Collections.Generic;`nnamespace SunshineVddMods {`n$motion`n}"
}
Add-Type @references -TypeDefinition ($source + @'

public class FakePad : SunshineVddMods.ScrollMotion.IOutput {
    public int Downs, Ups, WheelY, BiggestWheel; public double Y, Now, Reach, LiftSpeed, LiftedAt; public bool Backwards;
    double step;
    public SunshineVddMods.ScrollMotion Motion;
    public FakePad(double speed, double glide) { Motion = new SunshineVddMods.ScrollMotion(this, speed, glide); }
    public bool Finishes = true;
    public bool Down() { Downs++; Y = 0; return Finishes; }
    public void Move(double x, double y) { step = y - Y; if (step < -0.001) Backwards = true; Y = y; Reach = y; }
    public void Up() { Ups++; LiftSpeed = step / 8; LiftedAt = Now; }
    public void Wheel(int x, int y) { WheelY += y; BiggestWheel = System.Math.Max(BiggestWheel, System.Math.Abs(y)); }
    public void Run(double ms) { for (double end = Now + ms; Now < end; ) { Now += 8; Motion.Tick(Now); } }
    public void Notches(int count, double gap) { for (int i = 0; i < count; i++) { Motion.Input(Now, 0, 120); Run(gap); } }
}
'@)
$script:failed = 0
function Assert-True($Condition, [string]$What) {
    if ($Condition) { Write-Host "ok   $What" } else { $script:failed++; Write-Host "FAIL $What" -ForegroundColor Red }
}

$pad = New-Object FakePad 1, 1
$pad.Notches(1, 600)
Assert-True ($pad.Downs -eq 0 -and $pad.WheelY -eq 120) "a lone notch becomes a wheel movement of the same size ($($pad.WheelY))"
Assert-True ($pad.BiggestWheel -lt 60) "in small steps ($($pad.BiggestWheel))"
Assert-True (-not $pad.Motion.Active) 'and leaves nothing running'

$pad = New-Object FakePad 1, 0
$pad.Notches(10, 16); $pad.Run(1000)
Assert-True ($pad.Downs -eq 1 -and $pad.Ups -eq 1) 'a flick is one swipe'
Assert-True ($pad.LiftSpeed -gt 4) "that lifts while still moving ($($pad.LiftSpeed))"
Assert-True (-not $pad.Backwards) 'and never moves backwards'
Assert-True (-not $pad.Motion.Active) 'and ends'
$short = $pad.Reach

$pad = New-Object FakePad 1, 1
$pad.Notches(10, 16); $end = $pad.Now; $pad.Run(3000)
Assert-True ($pad.Reach -gt $short * 1.5) "glide 1 carries on after the last notch ($($pad.Reach) against $short)"
Assert-True ($pad.LiftSpeed -lt 0.75) "and has slowed right down before Windows takes over ($($pad.LiftSpeed))"
Assert-True ($pad.LiftedAt - $end -lt 1000) "but lifts in time for a page to spring back ($($pad.LiftedAt - $end) ms)"

$pad = New-Object FakePad 1, 1
$pad.Notches(10, 16); $pad.Run(100); $pad.Motion.Stop()
Assert-True ($pad.Ups -eq 1 -and -not $pad.Motion.Active) 'a click stops a glide'

$pad = New-Object FakePad 1, 1
$pad.Notches(10, 16); $pad.Run(100); $pad.Notches(5, 16)
Assert-True ($pad.Downs -eq 1) 'scrolling on during a glide keeps the same swipe'
$pad.Run(100); $at = $pad.Reach
$pad.Motion.Input($pad.Now, 0, -120); $pad.Run(8); $pad.Motion.Input($pad.Now, 0, -120); $pad.Run(40)
Assert-True ($pad.Reach -lt $at) 'and turning around takes effect at once'

$pad = New-Object FakePad 1, 1
$pad.Notches(20, 40); $before = $pad.Reach
Assert-True ([Math]::Abs($before - 2400) -lt 360) "a steady scroll keeps up with its notches ($before of 2400)"

$pad = New-Object FakePad 1, 1
$pad.Finishes = $false
$pad.Notches(10, 16); $pad.Run(4000)
Assert-True ($pad.Ups -eq 1 -and $pad.LiftSpeed -lt 0.1) "without a touchpad the glide runs out by itself ($($pad.LiftSpeed))"

$pad = New-Object FakePad 2, 0
$pad.Notches(1, 600)
Assert-True ($pad.WheelY -eq 240) 'speed 2 doubles the distance'

if ($script:failed) { Write-Host "$($script:failed) failed"; exit 1 }
Write-Host 'All passed'
