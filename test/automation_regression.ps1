param(
    [string]$Configuration = 'Release'
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$exePath = Join-Path $root "build\$Configuration\TrayEdge.exe"
if (-not (Test-Path $exePath)) {
    throw "Executable not found: $exePath. Build the project first."
}

Add-Type @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class TrayEdgeTestNative {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct NOTIFYICONIDENTIFIER {
        public uint cbSize;
        public IntPtr hWnd;
        public uint uID;
        public Guid guidItem;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct MENUITEMINFOW {
        public uint cbSize;
        public uint fMask;
        public uint fType;
        public uint fState;
        public uint wID;
        public IntPtr hSubMenu;
        public IntPtr hbmpChecked;
        public IntPtr hbmpUnchecked;
        public IntPtr dwItemData;
        public string dwTypeData;
        public uint cch;
        public IntPtr hbmpItem;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindow(string className, string windowTitle);

    [DllImport("user32.dll")]
    public static extern bool EnumWindows(EnumWindowsProc callback, IntPtr lParam);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetClassName(IntPtr hWnd, StringBuilder className, int maxCount);

    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool IsWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool PostMessage(IntPtr hWnd, uint message, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    public static extern IntPtr SendMessage(IntPtr hWnd, uint message, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

    [DllImport("user32.dll")]
    public static extern bool SetCursorPos(int x, int y);

    [DllImport("user32.dll")]
    public static extern int GetMenuItemCount(IntPtr hMenu);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern bool GetMenuItemInfoW(IntPtr hMenu, uint item, bool byPosition, ref MENUITEMINFOW itemInfo);

    [DllImport("user32.dll")]
    public static extern bool GetMenuItemRect(IntPtr hWnd, IntPtr hMenu, uint item, out RECT itemRect);

    [DllImport("user32.dll")]
    public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extraInfo);

    [DllImport("shell32.dll")]
    public static extern int Shell_NotifyIconGetRect(ref NOTIFYICONIDENTIFIER identifier, out RECT iconLocation);

    public static uint GetProcessId(IntPtr hWnd) {
        uint processId;
        GetWindowThreadProcessId(hWnd, out processId);
        return processId;
    }

    public static IntPtr[] FindVisibleWindowsByClass(string targetClass) {
        List<IntPtr> result = new List<IntPtr>();
        EnumWindows(delegate(IntPtr hWnd, IntPtr lParam) {
            if (!IsWindowVisible(hWnd)) {
                return true;
            }

            StringBuilder className = new StringBuilder(256);
            GetClassName(hWnd, className, className.Capacity);
            if (className.ToString() == targetClass) {
                result.Add(hWnd);
            }
            return true;
        }, IntPtr.Zero);
        return result.ToArray();
    }

        // 按窗口类名收集窗口，并返回其所属进程 ID。
    public static uint[] FindVisibleWindowProcessIdsByClass(string targetClass) {
        List<uint> result = new List<uint>();
        EnumWindows(delegate(IntPtr hWnd, IntPtr lParam) {
            if (!IsWindowVisible(hWnd)) {
                return true;
            }

            StringBuilder className = new StringBuilder(256);
            GetClassName(hWnd, className, className.Capacity);
            if (className.ToString() == targetClass) {
                uint processId;
                GetWindowThreadProcessId(hWnd, out processId);
                result.Add(processId);
            }
            return true;
        }, IntPtr.Zero);
        return result.ToArray();
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetWindowTextLength(IntPtr hWnd);

    // 列出属于 msedge.exe 进程、标题非空的可见 Chrome_WidgetWin_1 窗口。
    // Edge 打开新窗口时可能复用已有浏览器进程，因此按窗口而不是进程判定。
    public static IntPtr[] FindEdgeWindows() {
        HashSet<uint> edgeProcessIds = new HashSet<uint>();
        IntPtr snapshot = CreateToolhelp32Snapshot(0x00000002, 0);
        if (snapshot != IntPtr.Zero && snapshot != new IntPtr(-1)) {
            PROCESSENTRY32W entry = new PROCESSENTRY32W();
            entry.dwSize = (uint)Marshal.SizeOf(entry);
            if (Process32FirstW(snapshot, ref entry)) {
                do {
                    if (string.Equals(entry.szExeFile, "msedge.exe", StringComparison.OrdinalIgnoreCase)) {
                        edgeProcessIds.Add(entry.th32ProcessID);
                    }
                } while (Process32NextW(snapshot, ref entry));
            }
            CloseHandle(snapshot);
        }

        List<IntPtr> result = new List<IntPtr>();
        EnumWindows(delegate(IntPtr hWnd, IntPtr lParam) {
            if (!IsWindowVisible(hWnd)) {
                return true;
            }

            StringBuilder className = new StringBuilder(256);
            GetClassName(hWnd, className, className.Capacity);
            if (className.ToString() != "Chrome_WidgetWin_1") {
                return true;
            }

            uint processId;
            GetWindowThreadProcessId(hWnd, out processId);
            if (!edgeProcessIds.Contains(processId)) {
                return true;
            }

            // 过滤掉 Edge 内部的隐藏辅助窗口，只保留有标题的浏览器窗口。
            if (GetWindowTextLength(hWnd) == 0) {
                return true;
            }

            result.Add(hWnd);
            return true;
        }, IntPtr.Zero);

        return result.ToArray();
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct PROCESSENTRY32W {
        public uint dwSize;
        public uint cntUsage;
        public uint th32ProcessID;
        public IntPtr th32DefaultHeapID;
        public uint th32ModuleID;
        public uint cntThreads;
        public uint th32ParentProcessID;
        public int pcPriClassBase;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string szExeFile;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint processId);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    public static extern bool Process32FirstW(IntPtr snapshot, ref PROCESSENTRY32W entry);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    public static extern bool Process32NextW(IntPtr snapshot, ref PROCESSENTRY32W entry);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr handle);
}
'@

$trayCallbackMessage = 0x8001
$trayIconId = [IntPtr]1
$wmLeftButtonUp = [IntPtr]0x0202
$wmRightButtonUp = [IntPtr]0x0205
$wmClose = 0x0010
$menuExitCommand = [uint32]2000
$menuStartupCommand = [uint32]2001
$menuOpenCommand = [uint32]2002
$menuInPrivateCommand = [uint32]2003

$runKeyPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$startupValueName = 'TrayEdge'

$script:passCount = 0
$script:failCount = 0
$script:openedWindows = New-Object System.Collections.Generic.List[IntPtr]
$script:originalStartupValue = $null
$script:originalStartupExists = $false
$script:process = $null
$script:trayWindow = [IntPtr]::Zero

function Write-TestResult {
    param(
        [bool]$Condition,
        [string]$Message
    )

    if ($Condition) {
        $script:passCount++
        Write-Host "PASS: $Message"
    } else {
        $script:failCount++
        Write-Host "FAIL: $Message"
    }
}

function Get-TrayWindow {
    param([int]$ProcessId)

    $window = [TrayEdgeTestNative]::FindWindow('TrayEdgeWindowClass', 'TrayEdge')
    if ($window -eq [IntPtr]::Zero) {
        return [IntPtr]::Zero
    }

    if ([TrayEdgeTestNative]::GetProcessId($window) -ne $ProcessId) {
        return [IntPtr]::Zero
    }

    return $window
}

function Wait-TrayWindow {
    param(
        [int]$ProcessId,
        [int]$TimeoutMilliseconds = 10000
    )

    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMilliseconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        $window = Get-TrayWindow -ProcessId $ProcessId
        if ($window -ne [IntPtr]::Zero) {
            return $window
        }
        Start-Sleep -Milliseconds 100
    }

    return [IntPtr]::Zero
}

function Test-TrayIconRegistered {
    param([IntPtr]$TrayWindow)

    $identifier = New-Object TrayEdgeTestNative+NOTIFYICONIDENTIFIER
    $identifier.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($identifier)
    $identifier.hWnd = $TrayWindow
    $identifier.uID = 1
    $identifier.guidItem = [Guid]::Empty

    $iconRect = New-Object TrayEdgeTestNative+RECT
    $result = [TrayEdgeTestNative]::Shell_NotifyIconGetRect([ref]$identifier, [ref]$iconRect)
    return $result -eq 0
}

function Get-StartupValue {
    $value = (Get-ItemProperty -Path $runKeyPath -Name $startupValueName -ErrorAction SilentlyContinue).$startupValueName
    if ($null -eq $value) {
        return $null
    }

    $text = [string]$value
    if ($text.Length -eq 0) {
        return $null
    }
    return $text
}

function Set-StartupValue {
    param([object]$Value)

    $text = if ($null -eq $Value) { $null } else { [string]$Value }
    if ($null -eq $text -or $text.Length -eq 0) {
        Remove-ItemProperty -Path $runKeyPath -Name $startupValueName -ErrorAction SilentlyContinue
        return
    }

    if (-not (Test-Path $runKeyPath)) {
        New-Item -Path $runKeyPath -Force | Out-Null
    }
    Set-ItemProperty -Path $runKeyPath -Name $startupValueName -Value $text -Type String
}

function Close-StrayMenus {
    param([IntPtr]$TrayWindow)

    # 上一次点击失败时弹出菜单会留在屏幕上，先用 Esc 关掉，避免它吃掉后续的鼠标事件。
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        $menuWindow = [TrayEdgeTestNative]::FindWindow('#32768', $null)
        if ($menuWindow -eq [IntPtr]::Zero) {
            return
        }

        [TrayEdgeTestNative]::PostMessage($menuWindow, 0x0100, [IntPtr]0x1B, [IntPtr]::Zero) | Out-Null
        [TrayEdgeTestNative]::PostMessage($TrayWindow, 0x0100, [IntPtr]0x1B, [IntPtr]::Zero) | Out-Null
        Start-Sleep -Milliseconds 200
    }
}

function Invoke-TrayMenuClickOnce {
    param(
        [IntPtr]$TrayWindow,
        [uint32]$CommandId,
        [int]$TimeoutMilliseconds = 5000
    )

    [TrayEdgeTestNative]::SetCursorPos(100, 100) | Out-Null
    [TrayEdgeTestNative]::PostMessage(
        $TrayWindow,
        $trayCallbackMessage,
        $trayIconId,
        $wmRightButtonUp) | Out-Null

    $trayProcessId = [TrayEdgeTestNative]::GetProcessId($TrayWindow)
    $menuWindow = [IntPtr]::Zero
    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMilliseconds)

    while ([DateTime]::UtcNow -lt $deadline) {
        $candidate = [TrayEdgeTestNative]::FindWindow('#32768', $null)
        if ($candidate -ne [IntPtr]::Zero -and
            [TrayEdgeTestNative]::GetProcessId($candidate) -eq $trayProcessId) {
            $menuWindow = $candidate
            break
        }
        Start-Sleep -Milliseconds 50
    }

    if ($menuWindow -eq [IntPtr]::Zero) {
        return $false
    }

    # 菜单有展开动画，等它稳定下来再取条目矩形，否则点击坐标可能落在菜单外。
    Start-Sleep -Milliseconds 300

    $menuHandle = [TrayEdgeTestNative]::SendMessage(
        $menuWindow,
        0x01E1,
        [IntPtr]::Zero,
        [IntPtr]::Zero)
    if ($menuHandle -eq [IntPtr]::Zero) {
        return $false
    }

    $itemCount = [TrayEdgeTestNative]::GetMenuItemCount($menuHandle)
    $itemIndex = -1
    for ($index = 0; $index -lt $itemCount; $index++) {
        $itemInfo = New-Object TrayEdgeTestNative+MENUITEMINFOW
        $itemInfo.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($itemInfo)
        $itemInfo.fMask = 0x00000002
        if ([TrayEdgeTestNative]::GetMenuItemInfoW(
                $menuHandle,
                [uint32]$index,
                $true,
                [ref]$itemInfo) -and
            $itemInfo.wID -eq $CommandId) {
            $itemIndex = $index
            break
        }
    }

    if ($itemIndex -lt 0) {
        return $false
    }

    $itemRect = New-Object TrayEdgeTestNative+RECT
    if (-not [TrayEdgeTestNative]::GetMenuItemRect(
            $menuWindow,
            $menuHandle,
            [uint32]$itemIndex,
            [ref]$itemRect)) {
        return $false
    }

    $clickX = [int](($itemRect.Left + $itemRect.Right) / 2)
    $clickY = [int](($itemRect.Top + $itemRect.Bottom) / 2)
    [TrayEdgeTestNative]::SetCursorPos($clickX, $clickY) | Out-Null
    Start-Sleep -Milliseconds 200
    [TrayEdgeTestNative]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 80
    [TrayEdgeTestNative]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)

    $deadline = [DateTime]::UtcNow.AddSeconds(3)
    while ([DateTime]::UtcNow -lt $deadline) {
        if (-not [TrayEdgeTestNative]::IsWindow($menuWindow)) {
            return $true
        }
        Start-Sleep -Milliseconds 50
    }

    return $false
}

# 菜单点击偶尔会被动画或焦点抢走，失败就重试几次；每次重试前先清掉残留菜单。
function Invoke-TrayMenuItem {
    param(
        [IntPtr]$TrayWindow,
        [uint32]$CommandId,
        [int]$TimeoutMilliseconds = 5000
    )

    for ($attempt = 1; $attempt -le 3; $attempt++) {
        Close-StrayMenus -TrayWindow $TrayWindow
        if (Invoke-TrayMenuClickOnce -TrayWindow $TrayWindow -CommandId $CommandId -TimeoutMilliseconds $TimeoutMilliseconds) {
            return $true
        }
        Start-Sleep -Milliseconds 300
    }

    return $false
}

function Wait-StartupState {
    param(
        [bool]$Enabled,
        [int]$TimeoutMilliseconds = 5000
    )

    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMilliseconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        $value = Get-StartupValue
        if ($Enabled -and $null -ne $value) {
            return $value
        }
        if (-not $Enabled -and $null -eq $value) {
            return $null
        }
        Start-Sleep -Milliseconds 100
    }

    return Get-StartupValue
}

# Edge 主窗口的窗口类名是 Chrome_WidgetWin_1，与 Chrome 共用，因此还要按进程名过滤。
function Get-EdgeWindows {
    return @([TrayEdgeTestNative]::FindEdgeWindows())
}

function Get-NewEdgeWindows {
    param([Int64[]]$ExistingWindowHandles)

    $result = New-Object System.Collections.Generic.List[IntPtr]
    foreach ($window in Get-EdgeWindows) {
        if ($ExistingWindowHandles -notcontains $window.ToInt64()) {
            $result.Add($window)
        }
    }
    return $result.ToArray()
}

function Close-EdgeWindows {
    param([IntPtr[]]$Windows)

    foreach ($window in $Windows) {
        if ([TrayEdgeTestNative]::IsWindow($window)) {
            [TrayEdgeTestNative]::PostMessage($window, $wmClose, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
        }
    }
}

try {
    $script:originalStartupValue = Get-StartupValue
    $script:originalStartupExists = $null -ne $script:originalStartupValue

    $script:process = Start-Process -FilePath $exePath -PassThru
    $script:trayWindow = Wait-TrayWindow -ProcessId $script:process.Id

    Write-TestResult ($script:trayWindow -ne [IntPtr]::Zero) 'tray window created'
    if ($script:trayWindow -eq [IntPtr]::Zero) {
        throw 'Tray window was not created.'
    }
    Write-TestResult (Test-TrayIconRegistered -TrayWindow $script:trayWindow) 'tray icon registered'

    # 单实例：再启动一个进程应立刻自行退出，进程数保持为 1，托盘图标仍只有一个。
    Start-Process -FilePath $exePath | Out-Null
    $singleInstanceKept = $false
    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    while ([DateTime]::UtcNow -lt $deadline) {
        $instances = @(Get-Process -Name 'TrayEdge' -ErrorAction SilentlyContinue)
        if ($instances.Count -eq 1) {
            $singleInstanceKept = $true
            break
        }
        Start-Sleep -Milliseconds 100
    }
    # 再多等一会儿，确认第二个进程不是慢启动而是真的退出了。
    Start-Sleep -Milliseconds 500
    $finalInstances = @(Get-Process -Name 'TrayEdge' -ErrorAction SilentlyContinue)
    $stillAlive = $null -ne (Get-Process -Id $script:process.Id -ErrorAction SilentlyContinue)
    Write-TestResult `
        ($singleInstanceKept -and $finalInstances.Count -eq 1 -and $stillAlive) `
        'second launch exits and keeps a single tray icon'

    $existingEdgeWindows = Get-EdgeWindows
    $existingEdgeWindowIds = @($existingEdgeWindows | ForEach-Object { $_.ToInt64() })

    # 左键单击托盘图标：应新开一个 Edge 窗口。
    [TrayEdgeTestNative]::SendMessage(
        $script:trayWindow,
        $trayCallbackMessage,
        $trayIconId,
        $wmLeftButtonUp) | Out-Null

    $newEdgeWindows = @()
    $deadline = [DateTime]::UtcNow.AddSeconds(25)
    while ([DateTime]::UtcNow -lt $deadline) {
        $newEdgeWindows = @(Get-NewEdgeWindows -ExistingWindowHandles $existingEdgeWindowIds)
        if ($newEdgeWindows.Count -gt 0) {
            break
        }
        Start-Sleep -Milliseconds 300
    }

    foreach ($window in $newEdgeWindows) {
        $script:openedWindows.Add($window)
    }
    Write-TestResult ($newEdgeWindows.Count -gt 0) 'left click opens a new Edge window'

    # 等新窗口站稳再关，避免和后续步骤互相干扰。
    Start-Sleep -Milliseconds 1000
    Close-EdgeWindows -Windows $newEdgeWindows
    Start-Sleep -Milliseconds 1000

    # 右键菜单「新建 InPrivate 窗口」：应再新开一个 Edge 窗口。
    $inPrivateClicked = Invoke-TrayMenuItem -TrayWindow $script:trayWindow -CommandId $menuInPrivateCommand
    $windowsBeforeInPrivate = @((Get-EdgeWindows) | ForEach-Object { $_.ToInt64() })

    $inPrivateWindows = @()
    $deadline = [DateTime]::UtcNow.AddSeconds(25)
    while ([DateTime]::UtcNow -lt $deadline) {
        $inPrivateWindows = @(Get-NewEdgeWindows -ExistingWindowHandles $windowsBeforeInPrivate)
        if ($inPrivateWindows.Count -gt 0) {
            break
        }
        Start-Sleep -Milliseconds 300
    }

    foreach ($window in $inPrivateWindows) {
        $script:openedWindows.Add($window)
    }
    Write-TestResult ($inPrivateClicked -and $inPrivateWindows.Count -gt 0) 'InPrivate menu opens an Edge window'

    Close-EdgeWindows -Windows $inPrivateWindows
    Start-Sleep -Milliseconds 800

    $toggleOnSucceeded = Invoke-TrayMenuItem -TrayWindow $script:trayWindow -CommandId $menuStartupCommand
    $expectedEnabled = -not $script:originalStartupExists
    $startupValue = Wait-StartupState -Enabled $expectedEnabled
    $expectedCommand = '"' + $exePath + '"'
    $startupStateMatches = if ($expectedEnabled) {
        $null -ne $startupValue -and $startupValue -ieq $expectedCommand
    } else {
        $null -eq $startupValue
    }
    Write-TestResult ($toggleOnSucceeded -and $startupStateMatches) 'startup menu toggles the Run registry value'

    $toggleBackSucceeded = Invoke-TrayMenuItem -TrayWindow $script:trayWindow -CommandId $menuStartupCommand
    $restoredValue = Wait-StartupState -Enabled $script:originalStartupExists
    $restoredStateMatches = if ($script:originalStartupExists) {
        $null -ne $restoredValue
    } else {
        $null -eq $restoredValue
    }
    Write-TestResult ($toggleBackSucceeded -and $restoredStateMatches) 'startup menu toggles back to the original state'

    $exitSucceeded = Invoke-TrayMenuItem -TrayWindow $script:trayWindow -CommandId $menuExitCommand
    $processExited = $false
    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    while ([DateTime]::UtcNow -lt $deadline) {
        if ($null -eq (Get-Process -Id $script:process.Id -ErrorAction SilentlyContinue)) {
            $processExited = $true
            break
        }
        Start-Sleep -Milliseconds 100
    }
    Write-TestResult ($exitSucceeded -and $processExited) 'exit menu closes the program'
} finally {
    Close-EdgeWindows -Windows $script:openedWindows.ToArray()

    if ($null -ne $script:process -and
        $null -ne (Get-Process -Id $script:process.Id -ErrorAction SilentlyContinue)) {
        if ($script:trayWindow -ne [IntPtr]::Zero) {
            [TrayEdgeTestNative]::PostMessage(
                $script:trayWindow,
                $wmClose,
                [IntPtr]::Zero,
                [IntPtr]::Zero) | Out-Null
            Start-Sleep -Milliseconds 500
        }

        if ($null -ne (Get-Process -Id $script:process.Id -ErrorAction SilentlyContinue)) {
            Stop-Process -Id $script:process.Id -Force
        }
    }

    Set-StartupValue -Value $script:originalStartupValue
}

Write-Host ''
Write-Host "Passed: $script:passCount, Failed: $script:failCount"

if ($script:failCount -gt 0) {
    exit 1
}
exit 0
