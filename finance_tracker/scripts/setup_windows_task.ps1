# Windows Task Scheduler Setup Script for Personal Finance Tracker
# Registers a background task that syncs new Gmail alerts every 15 minutes automatically.

$TaskName = "PersonalFinanceTrackerSync"
$ProjectDir = (Get-Item $PSScriptRoot).Parent.FullName
$VenvPython = Join-Path $ProjectDir "venv\Scripts\python.exe"

# Fallback to system python if venv python not found
if (-not (Test-Path $VenvPython)) {
    $VenvPython = "python.exe"
}

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " Personal Finance Tracker - Windows Task Scheduler Setup" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Project Directory: $ProjectDir"
Write-Host "Python Executable: $VenvPython"

# Check if unregister requested
if ($args[0] -eq "--unregister") {
    Write-Host "`nUnregistering existing task '$TaskName'..." -ForegroundColor Yellow
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "Task successfully removed." -ForegroundColor Green
    exit 0
}

# 1. Define Action: run python -m src.scheduler --run-once
$Argument = "-m src.scheduler --run-once"
$Action = New-ScheduledTaskAction -Execute $VenvPython -Argument $Argument -WorkingDirectory $ProjectDir

# 2. Define Trigger: Repeat every 15 minutes indefinitely
$Trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 15)

# 3. Define Settings: Start when available, don't stop on battery
$Settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

# 4. Register Task
try {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger -Settings $Settings -Description "Automated 15-minute Gmail sync for Personal Finance Tracker" | Out-Null
    Write-Host "`n[SUCCESS] Windows Task '$TaskName' registered successfully!" -ForegroundColor Green
    Write-Host "It will run in the background every 15 minutes automatically." -ForegroundColor Green
    Write-Host "To remove it later, run: .\scripts\setup_windows_task.ps1 --unregister" -ForegroundColor Gray
} catch {
    Write-Host "`n[ERROR] Failed to register task: $_" -ForegroundColor Red
}
