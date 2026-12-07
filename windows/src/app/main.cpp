// Halcyon Link for Windows: the main window, the tray icon and its flyout mixer.
#include <windows.h>

#include <dwmapi.h>
#include <objbase.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cwchar>
#include <string>
#include <vector>

#include "../ui/pages.h"
#include "../win/util.h"
#include "hub.h"

extern "C" NTSYSAPI LONG NTAPI RtlGetVersion(OSVERSIONINFOW* info);

namespace {

using namespace hl;
using namespace hl::ui;

constexpr UINT kMsgData = WM_APP + 1;  // wParam: Hub::Changed bits
constexpr UINT kMsgTray = WM_APP + 2;
constexpr UINT kMsgShow = WM_APP + 3;  // a second copy was started: come to the front
constexpr UINT kMsgQuit = WM_APP + 4;  // `HalcyonLink.exe --quit`: leave, for an update or a test
constexpr wchar_t kMainClass[] = L"HalcyonLinkMain";
constexpr wchar_t kFlyoutClass[] = L"HalcyonLinkFlyout";
constexpr UINT_PTR kFrameTimer = 1, kShotTimer = 2, kRestTimer = 3, kPaceTimer = 4;
constexpr UINT kWatch = 100;  // ms between looks at the sound levels while the mixer sits still
constexpr UINT kRestAfter = 20000;  // ms with no window showing before the graphics device is let go
constexpr int kIconId = 101;
constexpr float kFlyoutWidth = 360;
constexpr float kFlyoutTallest = 820;
constexpr COLORREF kChrome = RGB(10, 11, 18);  // theme::sidebar

enum MenuItem { MenuOpen = 1, MenuMixer, MenuSystem, MenuPair, MenuSound, MenuQuit };
constexpr int kHotkeyId = 1;

/// Puts the Windows 11 backdrop behind a window: 2 is Mica, 3 is acrylic. False on a Windows
/// that has none (before 11 22H2), where the window paints a solid background instead.
bool system_backdrop(HWND hwnd, int kind) {
    OSVERSIONINFOW version{};
    version.dwOSVersionInfoSize = sizeof version;
    if (RtlGetVersion(&version) != 0 || version.dwBuildNumber < 22621) return false;
    BOOL composited = FALSE;
    if (FAILED(DwmIsCompositionEnabled(&composited)) || !composited) return false;
    if (FAILED(DwmSetWindowAttribute(hwnd, 38, &kind, sizeof kind))) return false;
    MARGINS whole{-1, -1, -1, -1};
    return SUCCEEDED(DwmExtendFrameIntoClientArea(hwnd, &whole));
}

struct Options {
    bool tray = false;
    bool pair = false;
    bool quit = false;  // ask the running copy to leave, then leave too
    bool solid = false;  // no system backdrop behind the windows
    bool flyout = false;  // open the tray mixer straight away
    bool bench = false;   // draw flat out for a few seconds and write the frame rate to bench.txt
    bool ui_map = false;  // write where every control is to ui-main.txt and ui-flyout.txt
    bool dry_run = false; // controls move but change nothing on the PC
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
    bool glass = false;  // has a system backdrop behind it
    double last_frame = 0;  // when the frame before this one was asked for
    bool tracking = false;
    UINT timer = 0;
    std::vector<Ui::Spot> map;  // `--ui-map`
    std::string map_written;
};

class App {
public:
    explicit App(const Options& options) : options_(options), pages_(hub_) { pages_.page = options.page; }

    int run(HINSTANCE instance) {
        instance_ = instance;
        Hub::set_dry_run(options_.dry_run);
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
            if (options_.flyout) toggle_flyout();
            else if (!options_.tray) show_main();
        }
        if (options_.pair) pages_.start_pairing();
        {
            Settings settings = hub_.settings();
            apply_hotkey(settings.hotkey, settings.hotkey_mods, settings.hotkey_key);
        }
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
        c.hbrBackground = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
        c.hIcon = large;
        c.hIconSm = small;
        c.lpszClassName = kMainClass;
        if (!RegisterClassExW(&c)) return false;
        c.lpszClassName = kFlyoutClass;
        c.style = CS_DROPSHADOW;
        if (!RegisterClassExW(&c)) return false;

        taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
        // Both windows are drawn through DirectComposition, so they have no surface of their own.
        main_.hwnd = CreateWindowExW(WS_EX_NOREDIRECTIONBITMAP, kMainClass, L"Halcyon Link", WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT,
                                     1060, 740, nullptr, nullptr, instance_, this);
        flyout_.hwnd = CreateWindowExW(WS_EX_NOREDIRECTIONBITMAP | WS_EX_TOOLWINDOW | WS_EX_TOPMOST, kFlyoutClass, L"Halcyon Link mixer", WS_POPUP,
                                       0, 0, static_cast<int>(kFlyoutWidth), 420, nullptr, nullptr, instance_, this);
        if (!main_.hwnd || !flyout_.hwnd) return false;

        // Dark chrome, rounded corners on the flyout, and the Windows 11 backdrops: Mica behind
        // the main window and acrylic behind the flyout. Pictures of the pages are drawn solid.
        BOOL dark = TRUE;
        DwmSetWindowAttribute(main_.hwnd, 20, &dark, sizeof dark);
        DwmSetWindowAttribute(flyout_.hwnd, 20, &dark, sizeof dark);
        int round = 2;
        DwmSetWindowAttribute(flyout_.hwnd, 33, &round, sizeof round);
        if (options_.shots_dir.empty() && !options_.solid) {
            main_.glass = system_backdrop(main_.hwnd, 2);
            flyout_.glass = system_backdrop(flyout_.hwnd, 3);
        }
        if (!main_.glass) DwmSetWindowAttribute(main_.hwnd, 35, &kChrome, sizeof kChrome);

        for (View* v : {&main_, &flyout_}) {
            v->scale = static_cast<float>(GetDpiForWindow(v->hwnd)) / 96.0f;
            v->ui.glass = v->glass;
            if (options_.ui_map) v->ui.map = &v->map;
            v->canvas.set_scale(v->scale);
            v->canvas.attach_window(v->hwnd, v->glass);
        }
        int width = static_cast<int>(1060 * main_.scale), height = static_cast<int>(740 * main_.scale);
        SetWindowPos(main_.hwnd, nullptr, 0, 0, width, height, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
        if (options_.shots_dir.empty()) restore_window();
        return true;
    }

    /// Puts the main window back where it was closed, when that place is still on a screen.
    void restore_window() {
        Settings saved = hub_.settings();
        if (saved.window[2] <= 0 || saved.window[3] <= 0) return;
        WINDOWPLACEMENT place{};
        place.length = sizeof place;
        place.showCmd = SW_HIDE;
        place.rcNormalPosition = {saved.window[0], saved.window[1], saved.window[0] + saved.window[2],
                                  saved.window[1] + saved.window[3]};
        MONITORINFO monitor{};
        monitor.cbSize = sizeof monitor;
        HMONITOR screen = MonitorFromRect(&place.rcNormalPosition, MONITOR_DEFAULTTONULL);
        RECT seen{};
        if (!screen || !GetMonitorInfoW(screen, &monitor) ||
            !IntersectRect(&seen, &monitor.rcWork, &place.rcNormalPosition) || seen.right - seen.left < 120 ||
            seen.bottom - seen.top < 60)
            return;
        // Twice: moving to a screen with another scale resizes the window on the way there.
        SetWindowPlacement(main_.hwnd, &place);
        SetWindowPlacement(main_.hwnd, &place);
        open_maximized_ = saved.window_max;
    }

    /// Notes where the main window is, for the next start.
    void remember_window() {
        if (!options_.shots_dir.empty() || !IsWindowVisible(main_.hwnd)) return;
        WINDOWPLACEMENT place{};
        place.length = sizeof place;
        if (!GetWindowPlacement(main_.hwnd, &place)) return;
        const RECT& r = place.rcNormalPosition;
        const int rect[4] = {static_cast<int>(r.left), static_cast<int>(r.top), static_cast<int>(r.right - r.left),
                             static_cast<int>(r.bottom - r.top)};
        bool maximized = place.showCmd == SW_SHOWMAXIMIZED ||
                         (place.showCmd == SW_SHOWMINIMIZED && (place.flags & WPF_RESTORETOMAXIMIZED) != 0);
        hub_.save_window(rect, maximized);
    }

    /// The mixer's shortcut from anywhere, while the setting is on. Costs nothing: Windows
    /// calls back. Registered again only when the setting or the keys change.
    void apply_hotkey(bool wanted, unsigned mods, unsigned key) {
        if (options_.dry_run || !options_.shots_dir.empty()) return;
        wanted = wanted && valid_shortcut(mods, key);
        if (!wanted) mods = key = 0;
        if (wanted == hotkey_on_ && mods == hotkey_mods_ && key == hotkey_key_) return;
        if (hotkey_on_) UnregisterHotKey(main_.hwnd, kHotkeyId);
        hotkey_on_ = wanted;
        hotkey_mods_ = mods;
        hotkey_key_ = key;
        pages_.hotkey_taken = wanted && !RegisterHotKey(main_.hwnd, kHotkeyId, mods | MOD_NOREPEAT, key);
    }
    void apply_hotkey() {
        // While Settings records new keys the old shortcut lets go, so pressing it again is seen.
        apply_hotkey(pages_.hotkey_wanted() && !pages_.recording_shortcut(), pages_.hotkey_mods(), pages_.hotkey_key());
    }

    void quit() {
        remember_window();
        DestroyWindow(main_.hwnd);
    }

    View* view_of(HWND hwnd) { return hwnd == main_.hwnd ? &main_ : hwnd == flyout_.hwnd ? &flyout_ : nullptr; }

    void show_main() {
        if (IsIconic(main_.hwnd)) ShowWindow(main_.hwnd, SW_RESTORE);
        ShowWindow(main_.hwnd, open_maximized_ ? SW_SHOWMAXIMIZED : SW_SHOW);
        open_maximized_ = false;
        SetForegroundWindow(main_.hwnd);
        update_activity();
    }

    void hide_flyout() {
        if (!IsWindowVisible(flyout_.hwnd)) return;
        ShowWindow(flyout_.hwnd, SW_HIDE);
        flyout_hidden_at_ = now_ms();
        pages_.flyout_closed();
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
        most = std::min(most, static_cast<int>(kFlyoutTallest * flyout_.scale));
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
        // Frames are paced by the display while something moves (see `frame`). These timers only
        // notice when something starts to: a sound on the still mixer, or the pairing countdown.
        UINT main_timer = !main_visible                                           ? 0
                          : pages_.page == Page::Mixer                            ? kWatch
                          : (pages_.page == Page::Link && pages_.pairing_open()) ? 250
                                                                                  : 0;
        set_timer(main_, main_timer);
        set_timer(flyout_, flyout_visible ? kWatch : 0);
        // With nothing on screen for a while, let go of the graphics device: it is most of the
        // memory the app uses, and the tray icon doesn't need it.
        if (main_visible || flyout_visible || shots) {
            KillTimer(main_.hwnd, kRestTimer);
            rested_ = false;
        } else if (!rested_) {
            SetTimer(main_.hwnd, kRestTimer, kRestAfter, nullptr);
        }
        shown_page_ = pages_.page;
        shown_pairing_ = pages_.pairing_open();
    }

    /// Nothing is on screen: give back what only drawing needs.
    void rest() {
        rested_ = true;
        main_.canvas.release();
        flyout_.canvas.release();
        SetProcessWorkingSetSize(GetCurrentProcess(), static_cast<SIZE_T>(-1), static_cast<SIZE_T>(-1));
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
        bool is_flyout = &v == &flyout_;
        v.canvas.begin(!v.glass ? theme::background : is_flyout ? theme::glass_flyout : theme::glass);
        float wanted = flyout_height_;
        if (is_flyout) wanted = pages_.draw_flyout(v.ui, width, height);
        else pages_.draw_main(v.ui, width, height);
        bool again = v.ui.again;
        v.ui.end_frame();
        // Meters move for as long as something is sounding. With nothing else in motion they are
        // drawn about sixty times a second; a drag, a fade or a scroll takes every refresh.
        bool meters = (is_flyout || pages_.page == Page::Mixer) && pages_.lively();
        bool calm = meters && !again && !options_.bench;
        if (!v.canvas.end(calm)) again = true;  // the device was lost: the next frame makes a new one
        // The flyout is as tall as its content. It is resized after the frame is finished: the
        // drawing surface can't change size while it is being drawn to.
        if (is_flyout && std::fabs(wanted - flyout_height_) > 0.5f) {
            flyout_height_ = wanted;
            place_flyout(wanted);
            again = true;
        }
        if (meters) again = true;
        if (options_.bench && bench(v)) again = true;
        if (again) next_frame(v);
        if (options_.ui_map) write_map(v, is_flyout);

        if (pages_.wants_main_window) {
            pages_.wants_main_window = false;
            hide_flyout();
            show_main();
        }
        if (pages_.wants_quit) {
            pages_.wants_quit = false;
            quit();
            return;
        }
        if (pages_.page != shown_page_ || pages_.pairing_open() != shown_pairing_) update_activity();
        apply_hotkey();
    }

    /// `--ui-map`: one line for each control in the frame, with its place in the window in
    /// pixels, for scripts that drive the app. Written only when something moved.
    void write_map(View& v, bool is_flyout) {
        std::string text;
        char line[160];
        for (const Ui::Spot& spot : v.map) {
            std::snprintf(line, sizeof line, " %.0f %.0f %.0f %.0f %d\n", spot.rect.x * v.scale, spot.rect.y * v.scale,
                          spot.rect.w * v.scale, spot.rect.h * v.scale, spot.reachable ? 1 : 0);
            text += spot.id + line;
        }
        if (text == v.map_written) return;
        v.map_written = text;
        write_file_atomic(data_dir() + (is_flyout ? L"\\ui-flyout.txt" : L"\\ui-main.txt"), text);
    }

    /// Asks for another frame while something is moving. Showing a frame waits for the display's
    /// next refresh, so this loop runs at the monitor's own rate, 60 or 240 times a second
    /// alike. Should a frame ever come back without that wait (a hidden or remote display),
    /// a timer paces the next one instead, so the loop can never spin.
    void next_frame(View& v) {
        double now = now_seconds();
        bool paced = now - v.last_frame > 0.0015;
        v.last_frame = now;
        if (paced) InvalidateRect(v.hwnd, nullptr, FALSE);
        else SetTimer(v.hwnd, kPaceTimer, 10, nullptr);
    }

    static double cpu_seconds() {
        FILETIME made, ended, kernel, user;
        if (!GetProcessTimes(GetCurrentProcess(), &made, &ended, &kernel, &user)) return 0;
        auto seconds = [](const FILETIME& t) {
            return static_cast<double>(static_cast<uint64_t>(t.dwHighDateTime) << 32 | t.dwLowDateTime) / 1e7;
        };
        return seconds(kernel) + seconds(user);
    }

    /// `--bench`: draws every frame for four seconds, then writes how many reached the screen
    /// next to the display's refresh rate. True while it wants another frame.
    bool bench(View& v) {
        if (bench_done_) return false;
        double now = now_seconds();
        if (bench_frames_ == 0) {
            bench_start_ = now;
            bench_cpu_ = cpu_seconds();
        }
        bench_frames_++;
        double elapsed = now - bench_start_;
        if (elapsed < 4) return true;
        bench_done_ = true;
        MONITORINFOEXW monitor{};
        monitor.cbSize = sizeof monitor;
        DEVMODEW mode{};
        mode.dmSize = sizeof mode;
        GetMonitorInfoW(MonitorFromWindow(v.hwnd, MONITOR_DEFAULTTONEAREST), &monitor);
        EnumDisplaySettingsW(monitor.szDevice, ENUM_CURRENT_SETTINGS, &mode);
        char line[200];
        std::snprintf(line, sizeof line, "display %lu Hz, drew %.1f frames a second, using %.1f%% of one core\n",
                      static_cast<unsigned long>(mode.dmDisplayFrequency), (bench_frames_ - 1) / elapsed,
                      100 * (cpu_seconds() - bench_cpu_) / elapsed);
        write_file_atomic(data_dir() + L"\\bench.txt", line);
        return false;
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
        // Each page at the smallest size the window allows, the usual size and a wide screen.
        struct Size {
            const wchar_t* suffix;
            float width, height;
        };
        const Size sizes[] = {{L"", 1060, 700}, {L"-small", 820, 520}, {L"-wide", 1680, 900}};
        CreateDirectoryW(options_.shots_dir.c_str(), nullptr);
        const float scale = 2;
        for (const Shot& shot : shots)
        for (const Size& size : sizes) {
            if (shot.flyout && size.suffix[0]) continue;  // the tray mixer has one width
            float width = shot.flyout ? kFlyoutWidth : size.width, height = shot.flyout ? flyout_height_ : size.height;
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
                    canvas.save_png(options_.shots_dir + L"\\" + shot.name + size.suffix + L".png");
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
        AppendMenuW(menu, MF_STRING, MenuSound, L"Windows sound settings");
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
        case MenuSound:
            if (!options_.dry_run) ShellExecuteW(nullptr, L"open", L"ms-settings:sound", nullptr, nullptr, SW_SHOWNORMAL);
            break;
        case MenuQuit: quit(); break;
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
            // A script's pointer is never really over the window: let it stay where it was put.
            if (!in.down && !options_.ui_map) in.x = in.y = -1;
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
        case WM_SYSKEYDOWN: {
            if (message == WM_KEYDOWN && wparam == VK_ESCAPE && !is_main) {
                hide_flyout();
                return 0;
            }
            bool recording = is_main && pages_.recording_shortcut();
            if (recording && in.keys.size() < 16) {
                unsigned mods = (GetKeyState(VK_MENU) < 0 ? MOD_ALT : 0) | (GetKeyState(VK_CONTROL) < 0 ? MOD_CONTROL : 0) |
                                (GetKeyState(VK_SHIFT) < 0 ? MOD_SHIFT : 0) |
                                (GetKeyState(VK_LWIN) < 0 || GetKeyState(VK_RWIN) < 0 ? MOD_WIN : 0);
                in.keys.push_back({static_cast<unsigned>(wparam), mods});
                redraw();
            }
            // Alt combinations (and F10) go to Windows as usual, unless they are being recorded.
            if (message == WM_SYSKEYDOWN && !recording) break;
            return 0;
        }
        case WM_SYSCHAR:  // no beep for an Alt combination that is being recorded
            if (is_main && pages_.recording_shortcut()) return 0;
            break;
        case WM_KEYUP:
        case WM_SYSKEYUP:
            if (is_main && pages_.recording_shortcut()) {
                redraw();  // a modifier let go: the button shows what is still held
                return 0;
            }
            break;
        case WM_HOTKEY:
            if (wparam == kHotkeyId) toggle_flyout();
            return 0;
        case WM_TIMER:
            if (wparam == kFrameTimer) {
                // On the mixer only the level meters move by themselves: in silence nothing is drawn.
                if (v->timer == kWatch) pages_.refresh(now_ms());
                if (v->timer != kWatch || pages_.lively()) redraw();
            } else if (wparam == kPaceTimer) {
                KillTimer(hwnd, kPaceTimer);
                redraw();
            } else if (wparam == kRestTimer) {
                KillTimer(hwnd, kRestTimer);
                bool main_showing = IsWindowVisible(main_.hwnd) && !IsIconic(main_.hwnd);
                if (!main_showing && !IsWindowVisible(flyout_.hwnd)) rest();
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
        case WM_ENDSESSION:
            if (is_main && wparam) remember_window();
            return 0;
        case WM_CLOSE:
            if (is_main) {
                remember_window();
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
                pages_.link_changed();
                pages_.refresh(now_ms());
                update_tray_tip();
                if (pages_.pairing_open() != shown_pairing_) update_activity();
            }
            if (IsWindowVisible(main_.hwnd) && !IsIconic(main_.hwnd)) InvalidateRect(main_.hwnd, nullptr, FALSE);
            if (IsWindowVisible(flyout_.hwnd)) InvalidateRect(flyout_.hwnd, nullptr, FALSE);
            return 0;
        case kMsgShow: show_main(); return 0;
        case kMsgQuit:
            quit();
            return 0;
        case kMsgTray:
            switch (LOWORD(lparam)) {
            case NIN_SELECT:
            case NIN_KEYSELECT: toggle_flyout(); break;
            case WM_LBUTTONDBLCLK: show_main(); break;
            case WM_MBUTTONUP: hub_.toggle_mute(); break;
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
    bool bench_done_ = false, rested_ = false;
    bool hotkey_on_ = false;
    unsigned hotkey_mods_ = 0, hotkey_key_ = 0;
    bool open_maximized_ = false;  // the main window was closed maximized, and hasn't been shown yet
    int bench_frames_ = 0;
    double bench_start_ = 0, bench_cpu_ = 0;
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
        else if (a == L"--quit") o.quit = true;
        else if (a == L"--loopback") o.server.loopback_only = true;
        else if (a == L"--solid") o.solid = true;
        else if (a == L"--flyout") o.flyout = true;
        else if (a == L"--bench") o.bench = true;
        else if (a == L"--ui-map") o.ui_map = true;
        else if (a == L"--dry-run") o.dry_run = true;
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
    if (options.quit) {
        if (HWND other = FindWindowW(kMainClass, nullptr)) PostMessageW(other, kMsgQuit, 0, 0);
        return 0;
    }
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
