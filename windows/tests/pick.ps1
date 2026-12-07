param([int]$OwnerId, [string]$Title, [string]$Selection)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$root = [System.Windows.Automation.AutomationElement]::RootElement
function condition($property, $value) {
    [System.Windows.Automation.PropertyCondition]::new($property, $value)
}
$children = [System.Windows.Automation.TreeScope]::Children
$descendants = [System.Windows.Automation.TreeScope]::Descendants
$dialogCondition = [System.Windows.Automation.AndCondition]::new(
    (condition ([System.Windows.Automation.AutomationElement]::ProcessIdProperty) $OwnerId),
    (condition ([System.Windows.Automation.AutomationElement]::NameProperty) $Title)
)
$end = [DateTime]::UtcNow.AddSeconds(15)
do {
    $dialog = $root.FindFirst($children, $dialogCondition)
    if ($dialog) {
        $edit = $dialog.FindFirst($descendants, (condition ([System.Windows.Automation.AutomationElement]::AutomationIdProperty) '1148'))
        $ok = $dialog.FindFirst($descendants, (condition ([System.Windows.Automation.AutomationElement]::AutomationIdProperty) '1'))
        if ($edit -and $ok) {
            $value = $null
            if (!$edit.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$value)) {
                $edit = $edit.FindFirst($descendants, (condition ([System.Windows.Automation.AutomationElement]::ControlTypeProperty) ([System.Windows.Automation.ControlType]::Edit)))
                if ($edit) { $value = $edit.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern) }
            }
            if ($value) {
                $value.SetValue($Selection)
                $ok.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
                exit 0
            }
        }
    }
    Start-Sleep -Milliseconds 150
} while ([DateTime]::UtcNow -lt $end)
throw "Could not select a path in native dialog '$Title'."
