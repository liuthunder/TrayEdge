#include <windows.h>
#include <objbase.h>
#include <shellapi.h>

#include <string>

namespace {

constexpr wchar_t kWindowClassName[] = L"TrayEdgeWindowClass";
constexpr wchar_t kWindowTitle[] = L"TrayEdge";
constexpr wchar_t kTrayTooltip[] = L"\u6258\u76D8 Edge \u6D4F\u89C8\u5668";
constexpr wchar_t kOpenMenuText[] = L"\u6253\u5F00 Edge \u6D4F\u89C8\u5668(&E)";
constexpr wchar_t kInPrivateMenuText[] = L"\u65B0\u5EFA InPrivate \u7A97\u53E3(&N)";
constexpr wchar_t kStartupMenuText[] = L"\u5F00\u673A\u81EA\u542F\u52A8(&S)";
constexpr wchar_t kExitMenuText[] = L"\u9000\u51FA(&X)";
constexpr wchar_t kOpenErrorMessage[] = L"\u65E0\u6CD5\u6253\u5F00 Edge \u6D4F\u89C8\u5668\u3002";
constexpr wchar_t kStartupUpdateErrorMessage[] = L"\u65E0\u6CD5\u66F4\u65B0\u5F00\u673A\u81EA\u542F\u52A8\u8BBE\u7F6E\u3002";
constexpr wchar_t kStartupRunKeyPath[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kStartupRunValueName[] = L"TrayEdge";
constexpr wchar_t kEdgeAppPathKey[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\App Paths\\msedge.exe";
constexpr wchar_t kEdgeProtocol[] = L"microsoft-edge:";
constexpr wchar_t kSingleInstanceMutexName[] = L"Local\\TrayEdgeSingleInstance";
constexpr UINT kTrayCallbackMessage = WM_APP + 1;
constexpr UINT kTrayIconId = 1;
constexpr UINT kMenuExitCommand = 2000;
constexpr UINT kMenuStartupCommand = 2001;
constexpr UINT kMenuOpenCommand = 2002;
constexpr UINT kMenuInPrivateCommand = 2003;
constexpr int kDesignIconSize = 16;

UINT gTaskbarCreatedMessage = 0;
HICON gTrayIcon = nullptr;
bool gLaunchAtStartupEnabled = false;
DWORD gLastOpenTick = 0;
HANDLE gSingleInstanceMutex = nullptr;

// 尝试占用单实例互斥体。返回 false 表示已有实例在运行，此时托盘图标已由那个实例提供。
bool AcquireSingleInstanceMutex() {
    gSingleInstanceMutex = CreateMutexW(nullptr, TRUE, kSingleInstanceMutexName);
    if (gSingleInstanceMutex == nullptr) {
        // 互斥体创建失败时不做拦截，避免程序完全无法启动。
        return true;
    }

    if (GetLastError() == ERROR_ALREADY_EXISTS) {
        // 没有拿到所有权，后面不负责释放。
        CloseHandle(gSingleInstanceMutex);
        gSingleInstanceMutex = nullptr;
        return false;
    }

    return true;
}

void ReleaseSingleInstanceMutex() {
    if (gSingleInstanceMutex == nullptr) {
        return;
    }

    ReleaseMutex(gSingleInstanceMutex);
    CloseHandle(gSingleInstanceMutex);
    gSingleInstanceMutex = nullptr;
}

std::wstring GetStartupCommandValue() {
    wchar_t executablePath[MAX_PATH]{};
    const DWORD pathLength = GetModuleFileNameW(nullptr, executablePath, static_cast<DWORD>(std::size(executablePath)));
    if (pathLength == 0 || pathLength >= std::size(executablePath)) {
        return {};
    }

    std::wstring commandValue = L"\"";
    commandValue += executablePath;
    commandValue += L"\"";
    return commandValue;
}

bool IsLaunchAtStartupEnabled() {
    wchar_t valueData[1024]{};
    DWORD valueSize = sizeof(valueData);
    const LSTATUS status = RegGetValueW(
        HKEY_CURRENT_USER,
        kStartupRunKeyPath,
        kStartupRunValueName,
        RRF_RT_REG_SZ,
        nullptr,
        valueData,
        &valueSize);

    return status == ERROR_SUCCESS && valueData[0] != L'\0';
}

bool SetLaunchAtStartupEnabled(bool enabled) {
    if (enabled) {
        const std::wstring commandValue = GetStartupCommandValue();
        if (commandValue.empty()) {
            return false;
        }

        HKEY runKey = nullptr;
        const LSTATUS createStatus = RegCreateKeyExW(
            HKEY_CURRENT_USER,
            kStartupRunKeyPath,
            0,
            nullptr,
            REG_OPTION_NON_VOLATILE,
            KEY_SET_VALUE,
            nullptr,
            &runKey,
            nullptr);
        if (createStatus != ERROR_SUCCESS) {
            return false;
        }

        const LSTATUS setStatus = RegSetValueExW(
            runKey,
            kStartupRunValueName,
            0,
            REG_SZ,
            reinterpret_cast<const BYTE*>(commandValue.c_str()),
            static_cast<DWORD>((commandValue.size() + 1) * sizeof(wchar_t)));
        RegCloseKey(runKey);
        return setStatus == ERROR_SUCCESS;
    }

    HKEY runKey = nullptr;
    const LSTATUS openStatus = RegOpenKeyExW(HKEY_CURRENT_USER, kStartupRunKeyPath, 0, KEY_SET_VALUE, &runKey);
    if (openStatus == ERROR_FILE_NOT_FOUND) {
        return true;
    }
    if (openStatus != ERROR_SUCCESS) {
        return false;
    }

    const LSTATUS deleteStatus = RegDeleteValueW(runKey, kStartupRunValueName);
    RegCloseKey(runKey);
    return deleteStatus == ERROR_SUCCESS || deleteStatus == ERROR_FILE_NOT_FOUND;
}

void RefreshLaunchAtStartupState() {
    gLaunchAtStartupEnabled = IsLaunchAtStartupEnabled();
}

bool ShouldSuppressDuplicateOpen() {
    constexpr DWORD kDuplicateWindowMs = 300;
    const DWORD currentTick = GetTickCount();
    if (currentTick - gLastOpenTick <= kDuplicateWindowMs) {
        return true;
    }

    gLastOpenTick = currentTick;
    return false;
}

bool FileExists(const std::wstring& path) {
    if (path.empty()) {
        return false;
    }
    const DWORD attributes = GetFileAttributesW(path.c_str());
    return attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

// 从注册表 App Paths 读取 Edge 可执行文件路径，去掉值两侧可能存在的引号。
std::wstring ReadEdgePathFromRegistry(HKEY root) {
    wchar_t valueData[MAX_PATH * 2]{};
    DWORD valueSize = sizeof(valueData);
    const LSTATUS status = RegGetValueW(root, kEdgeAppPathKey, nullptr, RRF_RT_REG_SZ, nullptr, valueData, &valueSize);
    if (status != ERROR_SUCCESS) {
        return {};
    }

    std::wstring path = valueData;
    while (!path.empty() && (path.front() == L'"' || path.front() == L' ')) {
        path.erase(path.begin());
    }
    while (!path.empty() && (path.back() == L'"' || path.back() == L' ')) {
        path.pop_back();
    }

    return FileExists(path) ? path : std::wstring{};
}

std::wstring GetEnvironmentPath(const wchar_t* variableName) {
    wchar_t buffer[MAX_PATH * 2]{};
    const DWORD length = GetEnvironmentVariableW(variableName, buffer, static_cast<DWORD>(std::size(buffer)));
    if (length == 0 || length >= std::size(buffer)) {
        return {};
    }
    return buffer;
}

// 解析 Edge 可执行文件路径：先查注册表 App Paths，再回退到常见安装目录。
std::wstring ResolveEdgeExecutablePath() {
    std::wstring path = ReadEdgePathFromRegistry(HKEY_CURRENT_USER);
    if (!path.empty()) {
        return path;
    }

    path = ReadEdgePathFromRegistry(HKEY_LOCAL_MACHINE);
    if (!path.empty()) {
        return path;
    }

    constexpr wchar_t kRelativePath[] = L"\\Microsoft\\Edge\\Application\\msedge.exe";
    const wchar_t* environmentVariables[] = {L"ProgramFiles(x86)", L"ProgramFiles", L"LOCALAPPDATA"};
    for (const wchar_t* variableName : environmentVariables) {
        const std::wstring basePath = GetEnvironmentPath(variableName);
        if (basePath.empty()) {
            continue;
        }

        const std::wstring candidate = basePath + kRelativePath;
        if (FileExists(candidate)) {
            return candidate;
        }
    }

    return {};
}

void OpenEdge(HWND windowHandle, bool inPrivate) {
    // --new-window 保证每次都新开一个浏览器窗口，而不是复用已有窗口。
    // --inprivate 直接开无痕窗口。
    const std::wstring parameters = inPrivate ? L"--inprivate" : L"--new-window";
    const std::wstring edgePath = ResolveEdgeExecutablePath();

    HINSTANCE result = nullptr;
    if (!edgePath.empty()) {
        result = ShellExecuteW(windowHandle, L"open", edgePath.c_str(), parameters.c_str(), nullptr, SW_SHOWNORMAL);
    } else {
        // 找不到 exe 时退回 microsoft-edge: 协议，让系统按默认方式拉起 Edge。
        result = ShellExecuteW(windowHandle, L"open", kEdgeProtocol, nullptr, nullptr, SW_SHOWNORMAL);
    }

    if (reinterpret_cast<INT_PTR>(result) <= 32) {
        MessageBoxW(windowHandle, kOpenErrorMessage, kWindowTitle, MB_OK | MB_ICONERROR);
    }
}

int ScaleIconCoordinate(int value, int iconSize) {
    return MulDiv(value, iconSize, kDesignIconSize);
}

// 在彩色位图上画 Edge 风格图形：蓝绿圆盘 + 白色小写 e。
void DrawEdgeGlyph(HDC deviceContext, int iconSize) {
    LOGFONTW fontDescription{};
    fontDescription.lfHeight = -ScaleIconCoordinate(11, iconSize);
    fontDescription.lfWeight = FW_BOLD;
    fontDescription.lfQuality = ANTIALIASED_QUALITY;
    lstrcpynW(fontDescription.lfFaceName, L"Segoe UI", LF_FACESIZE);

    HFONT glyphFont = CreateFontIndirectW(&fontDescription);
    HGDIOBJ previousFont = glyphFont != nullptr ? SelectObject(deviceContext, glyphFont) : nullptr;

    SetBkMode(deviceContext, TRANSPARENT);
    SetTextColor(deviceContext, RGB(255, 255, 255));

    RECT glyphBounds{0, 0, iconSize, iconSize};
    // 文字基线略偏，垂直居中在这里用 DT_VCENTER 即可，再做 1px 微调视觉上更居中。
    OffsetRect(&glyphBounds, 0, ScaleIconCoordinate(0, iconSize) + (iconSize >= 24 ? 1 : 0));
    DrawTextW(deviceContext, L"e", -1, &glyphBounds, DT_CENTER | DT_VCENTER | DT_SINGLELINE);

    if (previousFont != nullptr) {
        SelectObject(deviceContext, previousFont);
    }
    if (glyphFont != nullptr) {
        DeleteObject(glyphFont);
    }
}

HICON CreateTrayIcon() {
    int iconSize = GetSystemMetrics(SM_CXSMICON);
    if (iconSize < kDesignIconSize) {
        iconSize = kDesignIconSize;
    }

    HDC screenDc = GetDC(nullptr);
    if (screenDc == nullptr) {
        return nullptr;
    }

    HDC colorDc = CreateCompatibleDC(screenDc);
    HDC maskDc = CreateCompatibleDC(screenDc);
    HBITMAP colorBitmap = CreateCompatibleBitmap(screenDc, iconSize, iconSize);
    HBITMAP maskBitmap = CreateBitmap(iconSize, iconSize, 1, 1, nullptr);
    if (colorDc == nullptr || maskDc == nullptr || colorBitmap == nullptr || maskBitmap == nullptr) {
        if (colorBitmap != nullptr) {
            DeleteObject(colorBitmap);
        }
        if (maskBitmap != nullptr) {
            DeleteObject(maskBitmap);
        }
        if (colorDc != nullptr) {
            DeleteDC(colorDc);
        }
        if (maskDc != nullptr) {
            DeleteDC(maskDc);
        }
        ReleaseDC(nullptr, screenDc);
        return nullptr;
    }

    HGDIOBJ previousColorBitmap = SelectObject(colorDc, colorBitmap);
    HGDIOBJ previousMaskBitmap = SelectObject(maskDc, maskBitmap);

    RECT iconBounds{0, 0, iconSize, iconSize};
    FillRect(colorDc, &iconBounds, static_cast<HBRUSH>(GetStockObject(WHITE_BRUSH)));
    PatBlt(maskDc, 0, 0, iconSize, iconSize, WHITENESS);

    // 底板：Edge 主色蓝绿圆盘。
    HBRUSH discBrush = CreateSolidBrush(RGB(0, 120, 212));
    HPEN discPen = CreatePen(PS_SOLID, 1, RGB(0, 90, 170));
    HGDIOBJ previousDiscBrush = SelectObject(colorDc, discBrush);
    HGDIOBJ previousDiscPen = SelectObject(colorDc, discPen);
    Ellipse(colorDc, 0, 0, iconSize, iconSize);
    SelectObject(colorDc, previousDiscBrush);
    SelectObject(colorDc, previousDiscPen);
    DeleteObject(discBrush);
    DeleteObject(discPen);

    // 白色小写 e 是图标主体，颜色位图画完后再单独处理掩码圆盘。
    DrawEdgeGlyph(colorDc, iconSize);

    // 掩码：黑色圆盘表示不透明区域，白色表示透明。
    HBRUSH maskBrush = CreateSolidBrush(RGB(0, 0, 0));
    HGDIOBJ previousMaskBrush = SelectObject(maskDc, maskBrush);
    Ellipse(maskDc, 0, 0, iconSize, iconSize);
    SelectObject(maskDc, previousMaskBrush);
    DeleteObject(maskBrush);

    ICONINFO iconInfo{};
    iconInfo.fIcon = TRUE;
    iconInfo.hbmColor = colorBitmap;
    iconInfo.hbmMask = maskBitmap;
    HICON iconHandle = CreateIconIndirect(&iconInfo);

    SelectObject(colorDc, previousColorBitmap);
    SelectObject(maskDc, previousMaskBitmap);
    DeleteObject(colorBitmap);
    DeleteObject(maskBitmap);
    DeleteDC(colorDc);
    DeleteDC(maskDc);
    ReleaseDC(nullptr, screenDc);

    return iconHandle;
}

bool UpdateTrayIcon(HWND windowHandle, DWORD message) {
    NOTIFYICONDATAW notifyIcon{};
    notifyIcon.cbSize = sizeof(notifyIcon);
    notifyIcon.hWnd = windowHandle;
    notifyIcon.uID = kTrayIconId;
    notifyIcon.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    notifyIcon.uCallbackMessage = kTrayCallbackMessage;
    notifyIcon.hIcon = gTrayIcon != nullptr
        ? gTrayIcon
        : LoadIconW(nullptr, MAKEINTRESOURCEW(32512));
    lstrcpynW(notifyIcon.szTip, kTrayTooltip, static_cast<int>(std::size(notifyIcon.szTip)));

    return Shell_NotifyIconW(message, &notifyIcon) == TRUE;
}

void AddTrayIcon(HWND windowHandle) {
    UpdateTrayIcon(windowHandle, NIM_ADD);
}

void RemoveTrayIcon(HWND windowHandle) {
    NOTIFYICONDATAW notifyIcon{};
    notifyIcon.cbSize = sizeof(notifyIcon);
    notifyIcon.hWnd = windowHandle;
    notifyIcon.uID = kTrayIconId;
    Shell_NotifyIconW(NIM_DELETE, &notifyIcon);
}

void ForceForegroundWindow(HWND windowHandle) {
    const DWORD currentThreadId = GetCurrentThreadId();
    HWND foregroundWindow = GetForegroundWindow();
    const DWORD foregroundThreadId = foregroundWindow != nullptr
        ? GetWindowThreadProcessId(foregroundWindow, nullptr)
        : 0;
    const bool attachInput = foregroundThreadId != 0 && foregroundThreadId != currentThreadId;

    if (attachInput) {
        AttachThreadInput(currentThreadId, foregroundThreadId, TRUE);
    }

    BringWindowToTop(windowHandle);
    SetForegroundWindow(windowHandle);
    SetActiveWindow(windowHandle);

    if (attachInput) {
        AttachThreadInput(currentThreadId, foregroundThreadId, FALSE);
    }
}

void ShowContextMenu(HWND windowHandle, POINT cursorPosition) {
    HMENU menu = CreatePopupMenu();
    if (menu == nullptr) {
        return;
    }

    RefreshLaunchAtStartupState();
    AppendMenuW(menu, MF_STRING, kMenuOpenCommand, kOpenMenuText);
    AppendMenuW(menu, MF_STRING, kMenuInPrivateCommand, kInPrivateMenuText);
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(
        menu,
        MF_STRING | (gLaunchAtStartupEnabled ? MF_CHECKED : MF_UNCHECKED),
        kMenuStartupCommand,
        kStartupMenuText);
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, kMenuExitCommand, kExitMenuText);
    SetMenuDefaultItem(menu, kMenuOpenCommand, FALSE);

    ForceForegroundWindow(windowHandle);
    const UINT command = TrackPopupMenu(
        menu,
        TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
        cursorPosition.x,
        cursorPosition.y,
        0,
        windowHandle,
        nullptr);
    DestroyMenu(menu);
    PostMessageW(windowHandle, WM_NULL, 0, 0);

    switch (command) {
    case kMenuOpenCommand:
        OpenEdge(windowHandle, false);
        return;

    case kMenuInPrivateCommand:
        OpenEdge(windowHandle, true);
        return;

    case kMenuStartupCommand: {
        const bool targetState = !gLaunchAtStartupEnabled;
        if (SetLaunchAtStartupEnabled(targetState)) {
            gLaunchAtStartupEnabled = targetState;
        } else {
            RefreshLaunchAtStartupState();
            MessageBoxW(windowHandle, kStartupUpdateErrorMessage, kWindowTitle, MB_OK | MB_ICONERROR);
        }
        return;
    }

    case kMenuExitCommand:
        DestroyWindow(windowHandle);
        return;

    default:
        return;
    }
}

LRESULT CALLBACK WindowProcedure(HWND windowHandle, UINT message, WPARAM wParam, LPARAM lParam) {
    if (message == gTaskbarCreatedMessage) {
        AddTrayIcon(windowHandle);
        return 0;
    }

    switch (message) {
    case WM_CREATE:
        RefreshLaunchAtStartupState();
        gTrayIcon = CreateTrayIcon();
        AddTrayIcon(windowHandle);
        return 0;

    case kTrayCallbackMessage: {
        const UINT trayId = static_cast<UINT>(wParam);
        if (trayId != kTrayIconId) {
            return 0;
        }

        switch (static_cast<UINT>(lParam)) {
        case WM_LBUTTONUP:
        case NIN_SELECT:
        case NIN_KEYSELECT:
            if (ShouldSuppressDuplicateOpen()) {
                return 0;
            }
            OpenEdge(windowHandle, false);
            return 0;

        case WM_RBUTTONUP:
        case WM_CONTEXTMENU: {
            POINT cursorPosition{};
            GetCursorPos(&cursorPosition);
            ShowContextMenu(windowHandle, cursorPosition);
            return 0;
        }

        default:
            return 0;
        }
    }

    case WM_DESTROY:
        RemoveTrayIcon(windowHandle);
        if (gTrayIcon != nullptr) {
            DestroyIcon(gTrayIcon);
            gTrayIcon = nullptr;
        }
        PostQuitMessage(0);
        return 0;

    default:
        return DefWindowProcW(windowHandle, message, wParam, lParam);
    }
}

}  // namespace

int WINAPI wWinMain(HINSTANCE instanceHandle, HINSTANCE, PWSTR, int) {
    // 单实例检查放在最前面：已有实例在运行时直接退出，保证托盘里只有一个图标。
    // 这不影响使用——托盘图标单击本来就是新开一个 Edge 窗口。
    if (!AcquireSingleInstanceMutex()) {
        return 0;
    }

    const HRESULT comResult = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    gTaskbarCreatedMessage = RegisterWindowMessageW(L"TaskbarCreated");

    WNDCLASSEXW windowClass{};
    windowClass.cbSize = sizeof(windowClass);
    windowClass.lpfnWndProc = WindowProcedure;
    windowClass.hInstance = instanceHandle;
    windowClass.lpszClassName = kWindowClassName;
    windowClass.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32512));

    if (RegisterClassExW(&windowClass) == 0) {
        if (SUCCEEDED(comResult)) {
            CoUninitialize();
        }
        ReleaseSingleInstanceMutex();
        return 1;
    }

    HWND windowHandle = CreateWindowExW(
        0,
        kWindowClassName,
        kWindowTitle,
        WS_OVERLAPPEDWINDOW,
        CW_USEDEFAULT,
        CW_USEDEFAULT,
        CW_USEDEFAULT,
        CW_USEDEFAULT,
        nullptr,
        nullptr,
        instanceHandle,
        nullptr);

    if (windowHandle == nullptr) {
        if (SUCCEEDED(comResult)) {
            CoUninitialize();
        }
        ReleaseSingleInstanceMutex();
        return 1;
    }

    MSG message{};
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }

    if (SUCCEEDED(comResult)) {
        CoUninitialize();
    }
    ReleaseSingleInstanceMutex();

    return static_cast<int>(message.wParam);
}
