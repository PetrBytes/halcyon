// A small immediate-mode toolkit: every frame the page says what is on screen, and the
// controls both draw themselves and report what the mouse did to them.
#pragma once

#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

#include "canvas.h"

namespace hl::ui {

namespace theme {
constexpr Color background{0.051f, 0.059f, 0.090f, 1};
constexpr Color sidebar{0.039f, 0.045f, 0.071f, 1};
/// Laid over the system backdrop (Mica, acrylic) when the window has one.
constexpr Color glass{0.039f, 0.051f, 0.106f, 0.70f};
constexpr Color glass_flyout{0.039f, 0.051f, 0.106f, 0.56f};
constexpr Color card{1, 1, 1, 0.05f};
constexpr Color card_edge{1, 1, 1, 0.08f};
constexpr Color divider{1, 1, 1, 0.06f};
constexpr Color text{1, 1, 1, 0.93f};
constexpr Color text_dim{1, 1, 1, 0.60f};
constexpr Color text_faint{1, 1, 1, 0.38f};
constexpr Color accent{0.37f, 0.72f, 1.0f, 1};
constexpr Color accent_deep{0.20f, 0.49f, 0.98f, 1};
constexpr Color green{0.30f, 0.84f, 0.56f, 1};
constexpr Color orange{1.0f, 0.64f, 0.26f, 1};
constexpr Color red{1.0f, 0.40f, 0.40f, 1};
constexpr Color purple{0.70f, 0.56f, 1.0f, 1};
constexpr Color track{1, 1, 1, 0.10f};
constexpr float radius = 12;
}  // namespace theme

namespace glyph {
inline constexpr wchar_t volume0[] = L"\xE992";
inline constexpr wchar_t volume1[] = L"\xE993";
inline constexpr wchar_t volume2[] = L"\xE994";
inline constexpr wchar_t volume3[] = L"\xE995";
inline constexpr wchar_t mute[] = L"\xE74F";
inline constexpr wchar_t speakers[] = L"\xE7F5";
inline constexpr wchar_t headphones[] = L"\xE7F6";
inline constexpr wchar_t display[] = L"\xE7F4";
inline constexpr wchar_t microphone[] = L"\xE720";
inline constexpr wchar_t game[] = L"\xE7FC";
inline constexpr wchar_t chat[] = L"\xE8BD";
inline constexpr wchar_t music[] = L"\xE8D6";
inline constexpr wchar_t equalizer[] = L"\xE9E9";
inline constexpr wchar_t settings[] = L"\xE713";
inline constexpr wchar_t link[] = L"\xE71B";
inline constexpr wchar_t chart[] = L"\xE9D9";
inline constexpr wchar_t check[] = L"\xE73E";
inline constexpr wchar_t cancel[] = L"\xE711";
inline constexpr wchar_t lock[] = L"\xE72E";
inline constexpr wchar_t shield[] = L"\xEA18";
inline constexpr wchar_t chevron_down[] = L"\xE70D";
inline constexpr wchar_t chevron_up[] = L"\xE70E";
inline constexpr wchar_t laptop[] = L"\xE7F8";
inline constexpr wchar_t pc[] = L"\xE977";
inline constexpr wchar_t info[] = L"\xE946";
inline constexpr wchar_t app[] = L"\xECAA";
inline constexpr wchar_t bell[] = L"\xEA8F";
}  // namespace glyph

struct Input {
    float x = -1, y = -1;
    bool down = false;      // left button is held
    bool pressed = false;   // went down since the last frame
    bool released = false;  // came up since the last frame
    float wheel = 0;        // notches since the last frame, up is positive
    std::wstring typed;     // characters since the last frame
    struct Key {
        unsigned vk;    // virtual-key code
        unsigned mods;  // MOD_ flags held with it: Alt 1, Ctrl 2, Shift 4, Windows key 8
    };
    std::vector<Key> keys;  // keys pressed since the last frame
};

enum class ButtonKind { Plain, Primary, Danger, Quiet };

class Ui {
public:
    explicit Ui(Canvas& canvas) : g(canvas) {}

    Canvas& g;
    Input in;
    uint64_t now = 0;
    /// A control changed something: the window should draw again straight away.
    bool again = false;
    /// The window has a system backdrop behind it, so large surfaces stay see-through.
    bool glass = false;

    /// Seconds since the frame before, for animation. Never more than a twentieth.
    float dt = 0;

    /// Tests: when set, every control drawn in a frame is listed here, so a script can find
    /// what to click without knowing the layout.
    struct Spot {
        std::string id;
        Rect rect;
        bool reachable;  // false when its middle is scrolled out of view
    };
    std::vector<Spot>* map = nullptr;

    void begin_frame(uint64_t now_ms);
    /// Forgets the one-shot parts of the input.
    void end_frame();

    bool hovered(const Rect& r) const;
    /// A value that glides toward `target` instead of jumping: hover fades, a knob that grows.
    /// Returns where it is now, and keeps the window drawing until it arrives. `rate` is how
    /// fast, per second; the first time an id is seen it starts at the target.
    float ease(std::string_view id, float target, float rate = 16);
    float ease(uint64_t key, float target, float rate = 16);
    /// Puts an eased value somewhere at once.
    void jump(std::string_view id, float value);
    /// A clickable area. True on the frame the click completes.
    bool click(std::string_view id, const Rect& r);
    bool is_hot(std::string_view id) const { return hot_ == hash(id); }
    bool is_active(std::string_view id) const { return active_ == hash(id); }
    bool dragging() const { return active_ != 0; }

    bool button(std::string_view id, const Rect& r, std::wstring_view label, ButtonKind kind = ButtonKind::Plain,
                bool enabled = true);
    bool icon_button(std::string_view id, const Rect& r, const wchar_t* icon, Color color);
    bool toggle(std::string_view id, const Rect& r, bool& on);
    /// `value` in lo...hi. `meter` (0...1, or negative for none) is the live sound level, drawn
    /// as a glow inside the filled part. True on every frame the person moved it. While it was
    /// touched recently the slider shows what the person chose rather than `value`, so a late
    /// update can't yank it back. Double-click puts it back to `home` when that is in range.
    /// The mouse wheel moves it two hundredths a notch while the pointer rests on it, or
    /// anywhere in `reach` when one is given (a whole row of the tray mixer).
    bool slider(std::string_view id, const Rect& r, float& value, float meter, bool muted = false, float lo = 0,
                float hi = 1, float home = -100, const Rect* reach = nullptr);
    /// The round speaker button at the end of a mixer row.
    bool mute_button(std::string_view id, const Rect& r, float volume, bool muted);
    /// Three small bars that dance with the sound level.
    void level_bars(float x, float cy, float level);

    /// A scrolling column. Returns the offset to subtract from y positions.
    float begin_scroll(std::string_view id, const Rect& view);
    void end_scroll(float content_height);

    void card(const Rect& r);
    void tile(const Rect& r, const wchar_t* icon, Color tint);

private:
    static uint64_t hash(std::string_view id);
    void note(std::string_view id, const Rect& r);

    struct Held {
        float value = 0;
        uint64_t until = 0;
    };
    struct Scroll {
        float offset = 0, target = 0, most = 0;
    };

    uint64_t hot_ = 0, active_ = 0, hot_next_ = 0;
    // The slider the pointer rested on in the frame before: the wheel is its, not the page's.
    uint64_t wheel_hot_ = 0, wheel_next_ = 0;
    uint64_t scroll_latch_ = 0;  // until then the wheel keeps scrolling, whatever passes under it
    uint64_t last_press_id_ = 0, last_press_at_ = 0;
    double last_frame_ = 0;
    std::unordered_map<uint64_t, float> eased_;
    std::unordered_map<uint64_t, Held> held_;
    std::unordered_map<uint64_t, Scroll> scrolls_;
    uint64_t scroll_id_ = 0;
    Rect scroll_view_;
    bool clipped_ = false;
};

}  // namespace hl::ui
