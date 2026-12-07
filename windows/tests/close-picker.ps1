param([string]$Title)
$ErrorActionPreference = 'Stop'
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class TestDialogs {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    public static extern IntPtr FindWindow(string className, string title);
    [DllImport("user32.dll")]
    public static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
}
'@
$end = [DateTime]::UtcNow.AddSeconds(15)
do {
    $handle = [TestDialogs]::FindWindow('#32770', $Title)
    if ($handle -ne [IntPtr]::Zero) {
        if (![TestDialogs]::PostMessage($handle, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)) { throw 'Cannot close dialog' }
        exit 0
    }
    Start-Sleep -Milliseconds 100
} while ([DateTime]::UtcNow -lt $end)
throw "Native dialog did not open: $Title"
