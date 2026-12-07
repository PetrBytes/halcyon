// Halcyon Link for Windows: the main window, the tray icon and its flyout mixer.
#include <windows.h>

#include <dwmapi.h>
#include <objbase.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>
#include <cwchar>
#include <string>
#include <vector>

#include "../ui/pages.h"
#include "../win/util.h"
#include "hub.h"

namespace {

using namespace hl;
using namespace hl::ui;

constexpr UINT kMsgData = WM_APP + 1;  // wParam: Hub::Changed bits
constexpr UINT kMsgTray = WM_APP + 2;
constexpr UINT kMsgShow = WM_APP + 3;  // a second copy was started: come to the front
constexpr wchar_t kMainClass[] = L"HalcyonLinkMain";
constexpr wchar_t kFlyoutClass[] = L"HalcyonLinkFlyout";
constexpr UINT_PTR kFrameTimer = 1, kShotTimer = 2;
constexpr int kIconId = 101;
constexpr float kFlyoutWidth = 380;
constexpr COLORREF kChrome = RGB(10, 11, 18);  // theme::sidebar

enum MenuItem { MenuOpen = 1, MenuMixer, MenuSystem, MenuPair, MenuQuit };

struct Options {
    bool tray = false;
    bool pair = false;
    ServerOptions server;
    std::wstring data_dir;
    std::wstring shots_dir;  // save a picture of every page here, then quit
    unsigned shot_delay = 4000;
    Page page = Page::Mixer;
};

struct View {
    HWND hwnd = nullptr;
    Canvas canvas;
    Ui ui{canvas};
    float scale = 1;
    bool tracking = false;
    UINT timer = 0;
};

class App {
public:
    explicit App(const Options& options) : options_(options), pages_(hub_) { pages_.page = options.page; }

    int run(HINSTANCE instance) {
        instance_ = instance;
        if (!hub_.start(options_.server, [this](int what) {
                if (main_.hwnd) PostMessageW(main_.hwnd, kMsgData, static_cast<WPARAM>(what), 0);
            })) {
            MessageBoxW(nullptr, L"Halcyon Link couldn't create its encryption key.", L"Halcyon Link", MB_ICONERROR);
            return 1;
        }
        dark_menus();
        if (!create_windows()) return 1;
        bool shots = !options_.shots_dir.empty();
        if (shots) {
            hub_.set_ui_demand(true, true);
            SetTimer(main_.hwnd, kShotTimer, options_.shot_delay, nullptr);
        } else {
            add_tray_icon();
            if (!options_.tray) show_main();
        }
        if (options_.pair) pages_.start_pairing();
        update_activity();

        MSG message;
        while (GetMessageW(&message, nullptr, 0, 0) > 0) {
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
        remove_tray_icon();
        hub_.stop();
        return 0;
    }

private:
    // ------------------------------------------------------------ windows

    bool create_windows() {
        HICON large = static_cast<HICON>(LoadImageW(instance_, MAKEINTRESOURCEW(kIconId), IMAGE_ICON, 0, 0, LR_DEFAULTSIZE));
        HICON small = static_cast<HICON>(LoadImageW(instance_, MAKEINTRESOURCEW(kIconId), IMAGE_ICON,
                                                    GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0));
        small_icon_ = small;
        WNDCLASSEXW c{};
        c.cbSize = sizeof c;
        c.hInstance = instance_;
        c.lpfnWndProc = &App::proc;
        c.hCursor = LoadCursorW(nullptr, IDC_ARROW);
        c.hbrBackground = CreateSolidBrush(RGB(13, 15, 23));
        c.hIcon = large;
        c.hIconSm = small;
        c.lpszClassName = kMainClass;
        if (!RegisterClassExW(&c)) return false;
        c.lpszClassName = kFlyoutClass;
        c.style = CS_DROPSHADOW;
        if (!RegisterClassExW(&c)) return false;

        taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
        main_.hwnd = CreateWindowExW(0, kMainClass, L"Halcyon Link", WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT,
                                     1060, 740, nullptr, nullptr, instance_, this);
        flyout_.hwnd = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_TOPMOST, kFlyoutClass, L"Halcyon Link mixer", WS_POPUP,
                                       0, 0, 380, 420, nullptr, nullptr, instance_, this);
        if (!main_.hwnd || !flyout_.hwnd) return false;

        // Dark title bar that matches the sidebar, and rounded corners on the flyout.
        BOOL dark = TRUE;
        DwmSetWindowAttribute(main_.hwnd, 20, &dark, sizeof dark);
        DwmSetWindowAttribute(main_.hwnd, 35, &kChrome, sizeof kChrome);
        DwmSetWindowAttribute(flyout_.hwnd, 20, &dark, sizeof dark);
        int round = 2;
        DwmSetWindowAttribute(flyout_.hwnd, 33, &round, sizeof round);

        for (View* v : {&main_, &flyout_}) {
            v->scale = static_cast<float>(GetDpiForWindow(v->hwnd)) / 96.0f;
            v->canvas.set_scale(v->scale);
            v->canvas.attach_window(v->hwnd);
        }
        int width = static_cast<int>(1060 * main_.scale), height = static_cast<int>(740 * main_.scale);
        SetWindowPos(main_.hwnd, nullptr, 0, 0, width, height, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
        return true;
    }

    View* view_of(HWND hwnd) { return hwnd == main_.hwnd ? &main_ : hwnd == flyout_.hwnd ? &flyout_ : nullptr; }

    void show_main() {
        if (IsIconic(main_.hwnd)) ShowWindow(main_.hwnd, SW_RESTORE);
        ShowWindow(main_.hwnd, SW_SHOW);
        SetForegroundWindow(main_.hwnd);
        update_activity();
    }

    void hide_flyout() {
        if (!IsWindowVisible(flyout_.hwnd)) return;
        ShowWindow(flyout_.hwnd, SW_HIDE);
        flyout_hidden_at_ = now_ms();
        update_activity();
    }

    /// Bottom right of the screen the pointer is on, above the taskbar.
    void place_flyout(float content_height) {
        POINT cursor{};
        GetCursorPos(&cursor);
        MONITORINFO monitor{};
        monitor.cbSize = sizeof monitor;
        GetMonitorInfoW(MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST), &monitor);
        const RECT& area = monitor.rcWork;
        int margin = static_cast<int>(12 * flyout_.scale);
        int width = static_cast<int>(kFlyoutWidth * flyout_.scale);
        int most = static_cast<int>(area.bottom - area.top) - 2 * margin;
        int height = std::clamp(static_cast<int>(std::ceil(content_height * flyout_.scale)), 120, std::max(120, most));
        SetWindowPos(flyout_.hwnd, HWND_TOPMOST, area.right - width - margin, area.bottom - height - margin, width,
                     height, SWP_NOACTIVATE);
    }

    void toggle_flyout() {
        if (IsWindowVisible(flyout_.hwnd)) {
            hide_flyout();
            return;
        }
        // The click that dismissed the flyout is the same click that reaches the tray icon.
        if (now_ms() - flyout_hidden_at_ < 300) return;
        place_flyout(flyout_height_);
        ShowWindow(flyout_.hwnd, SW_SHOW);
        SetForegroundWindow(flyout_.hwnd);
        update_activity();
    }

    /// Decides what has to keep running: nothing at all when no window is showing.
    void update_activity() {
        bool main_visible = IsWindowVisible(main_.hwnd) && !IsIconic(main_.hwnd);
        bool flyout_visible = IsWindowVisible(flyout_.hwnd) != FALSE;
        bool shots = !options_.shots_dir.empty();
        hub_.set_ui_demand(shots || flyout_visible || (main_visible && pages_.page == Page::Mixer),
                           shots || (main_visible && pages_.page == Page::System));
        UINT main_timer = !main_visible                                           ? 0
                          : pages_.page == Page::Mixer                            ? 33
                          : (pages_.page == Page::Link && pages_.pairing_open()) ? 250
                                                                                  : 0;
        set_timer(main_, main_timer);
        set_timer(flyout_, flyout_visible ? 33 : 0);
        shown_page_ = pages_.page;
        shown_pairing_ = pages_.pairing_open();
    }

    static void set_timer(View& v, UINT interval) {
        if (v.timer == interval) return;
        if (interval) SetTimer(v.hwnd, kFrameTimer, interval, nullptr);
        else KillTimer(v.hwnd, kFrameTimer);
        v.timer = interval;
    }

    // ------------------------------------------------------------ drawing

    void frame(View& v) {
        RECT client{};
        GetClientRect(v.hwnd, &client);
        float width = static_cast<float>(client.right) / v.scale, height = static_cast<float>(client.bottom) / v.scale;
        uint64_t now = now_ms();
        pages_.refresh(now);
        v.ui.begin_frame(now);
        v.canvas.begin(theme::background);
        bool is_flyout = &v == &flyout_;
        if (is_flyout) {
            float wanted = pages_.draw_flyout(v.ui, width, height);
            if (std::fabs(wanted - flyout_height_) > 0.5f) {
                flyout_height_ = wanted;
                place_flyout(wanted);
            }
        } else {
            pages_.draw_main(v.ui, width, height);
        }
        bool again = v.ui.again;
        v.ui.end_frame();
        if (!v.canvas.end()) {
            v.canvas.attach_window(v.hwnd);
            again = true;
        }
        if (again) InvalidateRect(v.hwnd, nullptr, FALSE);

        if (pages_.wants_main_window) {
            pages_.wants_main_window = false;
            hide_flyout();
            show_main();
        }
        if (pages_.wants_quit) {
            pages_.wants_quit = false;
            DestroyWindow(main_.hwnd);
            return;
        }
        if (pages_.page != shown_page_ || pages_.pairing_open() != shown_pairing_) update_activity();
    }

    void take_shots() {
        struct Shot {
            const wchar_t* name;
            Page page;
            bool flyout;
        };
        const Shot shots[] = {{L"mixer", Page::Mixer, false},   {L"system", Page::System, false},
                              {L"link", Page::Link, false},     {L"settings", Page::Settings, false},
                              {L"flyout", Page::Mixer, true}};
        CreateDirectoryW(options_.shots_dir.c_str(), nullptr);
        const float scale = 2;
        for (const Shot& shot : shots) {
            float width = shot.flyout ? kFlyoutWidth : 1060, height = shot.flyout ? flyout_height_ : 700;
            // The flyout is measured first, then drawn at the height it asked for.
            for (int pass = 0; pass < (shot.flyout ? 2 : 1); pass++) {
                Canvas canvas;
                if (!canvas.attach_bitmap(static_cast<unsigned>(width * scale), static_cast<unsigned>(height * scale),
                                          scale))
                    return;
                Ui ui(canvas);
                pages_.page = shot.page;
                uint64_t now = now_ms();
                pages_.refresh(now);
                ui.begin_frame(now);
                canvas.begin(theme::background);
                if (shot.flyout) height = pages_.draw_flyout(ui, width, height);
                else pages_.draw_main(ui, width, height);
                ui.end_frame();
                canvas.end();
                if (pass == (shot.flyout ? 1 : 0))
                    canvas.save_png(options_.shots_dir + L"\\" + shot.name + L".png");
            }
        }
    }

    // ------------------------------------------------------------ tray

    void add_tray_icon() {
        tray_ = {};
        tray_.cbSize = sizeof tray_;
        tray_.hWnd = main_.hwnd;
        tray_.uID = 1;
        tray_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
        tray_.uCallbackMessage = kMsgTray;
        tray_.hIcon = small_icon_;
        wcsncpy_s(tray_.szTip, ARRAYSIZE(tray_.szTip), L"Halcyon Link", _TRUNCATE);
        tray_.uVersion = NOTIFYICON_VERSION_4;
        Shell_NotifyIconW(NIM_ADD, &tray_);
        Shell_NotifyIconW(NIM_SETVERSION, &tray_);
        tray_added_ = true;
        update_tray_tip();
    }

    void remove_tray_icon() {
        if (tray_added_) Shell_NotifyIconW(NIM_DELETE, &tray_);
        tray_added_ = false;
    }

    void update_tray_tip() {
        if (!tray_added_) return;
        std::wstring tip = L"Halcyon Link\n" + pages_.status_line();
        if (tip == tray_tip_) return;
        tray_tip_ = tip;
        wcsncpy_s(tray_.szTip, ARRAYSIZE(tray_.szTip), tip.c_str(), _TRUNCATE);
        Shell_NotifyIconW(NIM_MODIFY, &tray_);
    }

    void tray_menu(int x, int y) {
        HMENU menu = CreatePopupMenu();
        AppendMenuW(menu, MF_STRING, MenuOpen, L"Open Halcyon Link");
        AppendMenuW(menu, MF_STRING, MenuMixer, L"Mixer");
        AppendMenuW(menu, MF_STRING, MenuSystem, L"System");
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu, MF_STRING, MenuPair, L"Pair a Mac\x2026");
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu, MF_STRING, MenuQuit, L"Quit");
        SetMenuDefaultItem(menu, MenuOpen, FALSE);
        SetForegroundWindow(main_.hwnd);  // so the menu closes when the person clicks elsewhere
        int chosen = TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_RETURNCMD | TPM_NONOTIFY, x, y, 0, main_.hwnd, nullptr);
        DestroyMenu(menu);
        switch (chosen) {
        case MenuOpen: show_main(); break;
        case MenuMixer:
            pages_.page = Page::Mixer;
            show_main();
            break;
        case MenuSystem:
            pages_.page = Page::System;
            show_main();
            break;
        case MenuPair:
            pages_.start_pairing();
            show_main();
            break;
        case MenuQuit: DestroyWindow(main_.hwnd); break;
        default: break;
        }
    }

    /// Context menus follow the app's dark look on Windows 10 1903 and later.
    static void dark_menus() {
        HMODULE theme = LoadLibraryExW(L"uxtheme.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (!theme) return;
        using SetMode = int(WINAPI*)(int);
        using Flush = void(WINAPI*)();
        auto set_mode = reinterpret_cast<SetMode>(reinterpret_cast<void*>(GetProcAddress(theme, MAKEINTRESOURCEA(135))));
        auto flush = reinterpret_cast<Flush>(reinterpret_cast<void*>(GetProcAddress(theme, MAKEINTRESOURCEA(136))));
        if (set_mode) set_mode(2);  // always dark
        if (flush) flush();
    }

    // ------------------------------------------------------------ messages

    static LRESULT CALLBACK proc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
        if (message == WM_NCCREATE) {
            auto* create = reinterpret_cast<CREATESTRUCTW*>(lparam);
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
        }
        auto* app = reinterpret_cast<App*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        if (!app) return DefWindowProcW(hwnd, message, wparam, lparam);
        return app->handle(hwnd, message, wparam, lparam);
    }

    LRESULT handle(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
        View* v = view_of(hwnd);
        if (!v) return DefWindowProcW(hwnd, message, wparam, lparam);
        bool is_main = v == &main_;
        Input& in = v->ui.in;
        auto redraw = [&] { InvalidateRect(hwnd, nullptr, FALSE); };

        if (message == taskbar_created_ && is_main && tray_added_) {
            Shell_NotifyIconW(NIM_ADD, &tray_);  // Explorer restarted
            Shell_NotifyIconW(NIM_SETVERSION, &tray_);
            return 0;
        }

        switch (message) {
        case WM_PAINT: {
            PAINTSTRUCT paint;
            BeginPaint(hwnd, &paint);
            EndPaint(hwnd, &paint);
            frame(*v);
            return 0;
        }
        case WM_ERASEBKGND: return 1;
        case WM_SIZE:
            v->canvas.resize(LOWORD(lparam), HIWORD(lparam));
            if (is_main) update_activity();
            redraw();
            return 0;
        case WM_DPICHANGED: {
            v->scale = static_cast<float>(HIWORD(wparam)) / 96.0f;
            v->canvas.set_scale(v->scale);
            const RECT* suggested = reinterpret_cast<const RECT*>(lparam);
            SetWindowPos(hwnd, nullptr, suggested->left, suggested->top, suggested->right - suggested->left,
                         suggested->bottom - suggested->top, SWP_NOZORDER | SWP_NOACTIVATE);
            redraw();
            return 0;
        }
        case WM_GETMINMAXINFO:
            if (is_main) {
                auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
                info->ptMinTrackSize.x = static_cast<LONG>(820 * v->scale);
                info->ptMinTrackSize.y = static_cast<LONG>(520 * v->scale);
                return 0;
            }
            break;
        case WM_MOUSEMOVE:
            in.x = static_cast<float>(GET_X_LPARAM(lparam)) / v->scale;
            in.y = static_cast<float>(GET_Y_LPARAM(lparam)) / v->scale;
            if (!v->tracking) {
                TRACKMOUSEEVENT track{sizeof track, TME_LEAVE, hwnd, 0};
                TrackMouseEvent(&track);
                v->tracking = true;
            }
            redraw();
            return 0;
        case WM_MOUSELEAVE:
            v->tracking = false;
            if (!in.down) in.x = in.y = -1;
            redraw();
            return 0;
        case WM_LBUTTONDOWN:
        case WM_LBUTTONDBLCLK:
            in.x = static_cast<float>(GET_X_LPARAM(lparam)) / v->scale;
            in.y = static_cast<float>(GET_Y_LPARAM(lparam)) / v->scale;
            in.down = in.pressed = true;
            SetCapture(hwnd);
            redraw();
            return 0;
        case WM_LBUTTONUP:
            in.x = static_cast<float>(GET_X_LPARAM(lparam)) / v->scale;
            in.y = static_cast<float>(GET_Y_LPARAM(lparam)) / v->scale;
            if (in.down) in.released = true;
            in.down = false;
            ReleaseCapture();
            redraw();
            return 0;
        case WM_CAPTURECHANGED:
            if (in.down) {
                in.down = false;
                in.released = true;
                redraw();
            }
            return 0;
        case WM_MOUSEWHEEL:
            in.wheel += static_cast<float>(GET_WHEEL_DELTA_WPARAM(wparam)) / static_cast<float>(WHEEL_DELTA);
            redraw();
            return 0;
        case WM_CHAR:
            if (in.typed.size() < 64) in.typed.push_back(static_cast<wchar_t>(wparam));
            redraw();
            return 0;
        case WM_KEYDOWN:
            if (wparam == VK_ESCAPE && !is_main) hide_flyout();
            return 0;
        case WM_TIMER:
            if (wparam == kFrameTimer) {
                redraw();
            } else if (wparam == kShotTimer) {
                KillTimer(hwnd, kShotTimer);
                take_shots();
                DestroyWindow(main_.hwnd);
            }
            return 0;
        case WM_ACTIVATE:
            if (!is_main && LOWORD(wparam) == WA_INACTIVE) hide_flyout();
            break;
        case WM_SHOWWINDOW: update_activity(); break;
        case WM_CLOSE:
            if (is_main) {
                if (hub_.settings().close_to_tray && tray_added_) {
                    ShowWindow(hwnd, SW_HIDE);
                    update_activity();
                } else {
                    DestroyWindow(hwnd);
                }
            } else {
                hide_flyout();
            }
            return 0;
        case WM_DESTROY:
            if (is_main) PostQuitMessage(0);
            return 0;
        case kMsgData:
            if (static_cast<int>(wparam) & Hub::Link) {
                pages_.refresh(now_ms());
                update_tray_tip();
                if (pages_.pairing_open() != shown_pairing_) update_activity();
            }
            if (IsWindowVisible(main_.hwnd) && !IsIconic(main_.hwnd)) InvalidateRect(main_.hwnd, nullptr, FALSE);
            if (IsWindowVisible(flyout_.hwnd)) InvalidateRect(flyout_.hwnd, nullptr, FALSE);
            return 0;
        case kMsgShow: show_main(); return 0;
        case kMsgTray:
            switch (LOWORD(lparam)) {
            case NIN_SELECT:
            case NIN_KEYSELECT: toggle_flyout(); break;
            case WM_LBUTTONDBLCLK: show_main(); break;
            case WM_CONTEXTMENU: tray_menu(GET_X_LPARAM(wparam), GET_Y_LPARAM(wparam)); break;
            default: break;
            }
            return 0;
        default: break;
        }
        return DefWindowProcW(hwnd, message, wparam, lparam);
    }

    Options options_;
    HINSTANCE instance_ = nullptr;
    Hub hub_;
    Pages pages_;
    View main_, flyout_;
    HICON small_icon_ = nullptr;
    NOTIFYICONDATAW tray_{};
    bool tray_added_ = false;
    std::wstring tray_tip_;
    UINT taskbar_created_ = 0;
    uint64_t flyout_hidden_at_ = 0;
    float flyout_height_ = 420;
    Page shown_page_ = Page::Mixer;
    bool shown_pairing_ = false;
};

Options parse_options() {
    Options o;
    int count = 0;
    LPWSTR* args = CommandLineToArgvW(GetCommandLineW(), &count);
    if (!args) return o;
    for (int i = 1; i < count; i++) {
        std::wstring a = args[i];
        auto next = [&]() -> std::wstring { return i + 1 < count ? args[++i] : L""; };
        if (a == L"--tray") o.tray = true;
        else if (a == L"--pair") o.pair = true;
        else if (a == L"--loopback") o.server.loopback_only = true;
        else if (a == L"--port") o.server.port = static_cast<uint16_t>(std::wcstoul(next().c_str(), nullptr, 10));
        else if (a == L"--data-dir") o.data_dir = next();
        else if (a == L"--shots") o.shots_dir = next();
        else if (a == L"--shot-delay") o.shot_delay = static_cast<unsigned>(std::wcstoul(next().c_str(), nullptr, 10));
        else if (a == L"--page") {
            std::wstring page = next();
            o.page = page == L"system" ? Page::System : page == L"link" ? Page::Link : page == L"settings" ? Page::Settings : Page::Mixer;
        }
    }
    LocalFree(args);
    return o;
}

}  // namespace

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int) {
    Options options = parse_options();
    // A copy started with its own data folder (tests, screenshots) runs beside the real one.
    HANDLE only_one = nullptr;
    if (options.data_dir.empty()) {
        only_one = CreateMutexW(nullptr, TRUE, L"HalcyonLink.SingleInstance");
        if (only_one && GetLastError() == ERROR_ALREADY_EXISTS) {
            if (HWND other = FindWindowW(kMainClass, nullptr)) PostMessageW(other, kMsgShow, 0, 0);
            return 0;
        }
    } else {
        hl::set_data_dir(options.data_dir);
    }
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    int result;
    {
        App app(options);
        result = app.run(instance);
    }
    CoUninitialize();
    if (only_one) CloseHandle(only_one);
    return result;
}
