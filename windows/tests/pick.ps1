param([string]$Title, [string]$Selection)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class TestDialogs {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    public static extern IntPtr FindWindow(string className, string title);
}
'@
$end = [DateTime]::UtcNow.AddSeconds(15)
$descendants = [System.Windows.Automation.TreeScope]::Descendants
$all = [System.Windows.Automation.Condition]::TrueCondition
$editType = [System.Windows.Automation.PropertyCondition]::new(
    [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
    [System.Windows.Automation.ControlType]::Edit)
$okId = [System.Windows.Automation.PropertyCondition]::new(
    [System.Windows.Automation.AutomationElement]::AutomationIdProperty, '1')
do {
    # Windows may host the common item dialog in a separate process.
    $handle = [TestDialogs]::FindWindow('#32770', $Title)
    if ($handle -ne [IntPtr]::Zero) {
        $dialog = [System.Windows.Automation.AutomationElement]::FromHandle($handle)
        $ok = $dialog.FindFirst($descendants, $okId)
        $edits = $dialog.FindAll($descendants, $editType)
        foreach ($edit in $edits) {
            if (!$edit.Current.IsEnabled -or $edit.Current.Name -match 'Search|Address') { continue }
            $value = $null
            if ($ok -and $edit.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$value) -and !$value.Current.IsReadOnly) {
                $value.SetValue($Selection)
                $ok.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
                exit 0
            }
        }
    }
    Start-Sleep -Milliseconds 150
} while ([DateTime]::UtcNow -lt $end)
if ($dialog) {
    $dialog.FindAll($descendants, $all) | ForEach-Object { Write-Output "$($_.Current.AutomationId) $($_.Current.Name)" }
} else {
    [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $all) |
        ForEach-Object { Write-Output "$($_.Current.ClassName) $($_.Current.Name)" }
}
throw "Could not select a path in native dialog '$Title'."
