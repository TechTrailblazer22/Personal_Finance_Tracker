# Native Windows Toast Notification Helper
param(
    [string]$Title = "Personal Finance Tracker",
    [string]$Message = "New transaction alert"
)

$ErrorActionPreference = "SilentlyContinue"

try {
    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    $template = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
    $textNodes = $template.GetElementsByTagName("text")
    $textNodes.Item(0).AppendChild($template.CreateTextNode($Title)) | Out-Null
    $textNodes.Item(1).AppendChild($template.CreateTextNode($Message)) | Out-Null
    $toast = [Windows.UI.Notifications.ToastNotification]::new($template)
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier("Personal Finance Tracker").Show($toast)
} catch {
    # Fallback to system notification icon if toast is not supported
    try {
        [reflection.assembly]::loadwithpartialname('System.Windows.Forms') | Out-Null
        $notify = new-object system.windows.forms.notifyicon
        $notify.icon = [system.drawing.systemicons]::Information
        $notify.visible = $true
        $notify.showballoontip(6000, $Title, $Message, [system.windows.forms.tooltipicon]::Info)
        Start-Sleep -Milliseconds 500
        $notify.dispose()
    } catch {}
}
