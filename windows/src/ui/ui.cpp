#include "ui.h"

#include <algorithm>
#include <cmath>

namespace hl::ui {

namespace {
constexpr uint64_t kHoldFor = 700;      // ms a slider keeps the person's value after they let go
constexpr float kWheelStep = 64;
}  // namespace

uint64_t Ui::hash(std::string_view id) {
    uint64_t h = 1469598103934665603ULL;
    for (char c : id) {
        h ^= static_cast<uint8_t>(c);
        h *= 1099511628211ULL;
    }
    return h ? h : 1;
}

void Ui::begin_frame(uint64_t now_ms) {
    now = now_ms;
    again = false;
    hot_next_ = 0;
}

void Ui::end_frame() {
    hot_ = hot_next_;
    // A control that vanished mid-click must not stay active for ever.
    if (in.released || !in.down) active_ = 0;
    in.pressed = in.released = false;
    in.wheel = 0;
    in.typed.clear();
}

bool Ui::hovered(const Rect& r) const {
    if (clipped_ && !scroll_view_.contains(in.x, in.y)) return false;
    return r.contains(in.x, in.y);
}

bool Ui::click(std::string_view id, const Rect& r) {
    uint64_t h = hash(id);
    bool over = hovered(r);
    if (over) hot_next_ = h;
    if (active_ == 0 && over && in.pressed) {
        active_ = h;
        again = true;
    }
    if (active_ == h && in.released) {
        active_ = 0;
        again = true;
        return over;
    }
    return false;
}

bool Ui::button(std::string_view id, const Rect& r, std::wstring_view label, ButtonKind kind, bool enabled) {
    bool clicked = enabled && click(id, r);
    bool over = enabled && hovered(r);
    bool held = is_active(id);
    Color fill, ink = theme::text;
    switch (kind) {
    case ButtonKind::Primary:
    {
        float strength = !enabled ? 0.4f : held ? 0.80f : over ? 0.92f : 1.0f;
        g.gradient(r, theme::accent_deep.alpha(strength), theme::accent.alpha(strength), 8);
        g.text(label, r, Color{1, 1, 1, enabled ? 1.0f : 0.5f}, Font::Strong, Align::Center);
        return clicked;
    }
    case ButtonKind::Danger:
        fill = theme::red.alpha(held ? 0.30f : over ? 0.24f : 0.16f);
        ink = theme::red;
        break;
    case ButtonKind::Quiet:
        fill = Color{1, 1, 1, held ? 0.10f : over ? 0.06f : 0.0f};
        ink = theme::text_dim;
        break;
    default: fill = Color{1, 1, 1, held ? 0.16f : over ? 0.12f : 0.08f}; break;
    }
    if (!enabled) {
        fill = fill.alpha(0.4f);
        ink = ink.alpha(0.4f);
    }
    g.fill(r, fill, 8);
    g.text(label, r, ink, Font::Strong, Align::Center);
    return clicked;
}

bool Ui::icon_button(std::string_view id, const Rect& r, const wchar_t* icon, Color color) {
    bool clicked = click(id, r);
    if (is_active(id)) g.fill(r, {1, 1, 1, 0.12f}, 8);
    else if (hovered(r)) g.fill(r, {1, 1, 1, 0.07f}, 8);
    g.text(icon, r, color, Font::Icon, Align::Center);
    return clicked;
}

bool Ui::toggle(std::string_view id, const Rect& r, bool& on) {
    Rect pill{r.right() - 40, r.y + (r.h - 22) / 2, 40, 22};
    bool clicked = click(id, pill);
    if (clicked) on = !on;
    bool over = hovered(pill);
    if (on) {
        g.gradient(pill, theme::accent_deep.alpha(over ? 0.9f : 1.0f), theme::accent.alpha(over ? 0.9f : 1.0f), 11);
        g.dot(pill.right() - 11, pill.y + 12, 8, {0, 0, 0, 0.18f});
        g.dot(pill.right() - 11, pill.y + 11, 7, {1, 1, 1, 1});
    } else {
        g.fill(pill, {1, 1, 1, over ? 0.14f : 0.10f}, 11);
        g.stroke(pill, {1, 1, 1, 0.22f}, 11);
        g.dot(pill.x + 11, pill.y + 11, 6, theme::text_dim);
    }
    return clicked;
}

bool Ui::slider(std::string_view id, const Rect& r, float& value, float meter, bool muted, float lo, float hi,
                float home) {
    uint64_t h = hash(id);
    bool over = hovered(r);
    if (over) hot_next_ = h;
    bool reset = false;
    if (active_ == 0 && over && in.pressed) {
        // A second press on the same slider within a moment is a double-click.
        reset = home >= lo && home <= hi && last_press_id_ == h && now - last_press_at_ < 400;
        last_press_id_ = reset ? 0 : h;
        last_press_at_ = now;
        active_ = h;
    }
    bool live = over || active_ == h;
    const float knob = active_ == h ? 8.0f : 7.0f;
    const float x0 = r.x + knob, x1 = r.right() - knob, cy = r.y + r.h / 2;

    bool changed = false;
    float shown = std::clamp(value, lo, hi);
    auto hold = held_.find(h);
    if (active_ == h) {
        float t = x1 > x0 ? std::clamp((in.x - x0) / (x1 - x0), 0.0f, 1.0f) : 0.0f;
        float chosen = reset ? home : lo + t * (hi - lo);
        // Snap to the middle of a two-sided slider.
        if (lo < 0 && std::fabs(chosen) < 0.04f * (hi - lo)) chosen = 0;
        changed = hold == held_.end() || std::fabs(chosen - hold->second.value) > 0.0005f;
        held_[h] = {chosen, now + kHoldFor};
        shown = chosen;
        if (in.released || reset) active_ = 0;
        again = true;
    } else if (hold != held_.end()) {
        if (now < hold->second.until) shown = hold->second.value;
        else held_.erase(hold);
    }
    value = shown;

    // A slim track that thickens under the pointer, as in the Mac app.
    float t = (shown - lo) / (hi - lo);
    float x = x0 + (x1 - x0) * t;
    float thick = live ? 8.0f : 6.0f;
    Rect track{r.x, cy - thick / 2, r.w, thick};
    g.fill(track, theme::track, thick / 2);
    if (lo < 0) {
        float mid = (x0 + x1) / 2;
        g.fill({std::min(mid, x), track.y, std::fabs(x - mid), thick}, theme::accent, thick / 2);
        g.fill({mid - 1, cy - 6, 2, 12}, theme::text_faint, 1);
    } else {
        Rect filled{r.x, track.y, std::max(thick, x - r.x + knob * 0.5f), thick};
        if (muted) {
            g.fill(filled, {1, 1, 1, 0.26f}, thick / 2);
        } else {
            g.gradient(filled, theme::accent_deep, theme::accent, thick / 2);
            if (meter > 0.004f) {
                float inner = std::max(2.0f, thick - 4);
                g.fill({filled.x + 2, cy - inner / 2, (filled.w - 4) * std::min(1.0f, meter), inner},
                       {1, 1, 1, 0.55f}, inner / 2);
            }
        }
    }
    g.dot(x, cy + 1, knob + 1.5f, {0, 0, 0, 0.22f});
    g.dot(x, cy, knob, {1, 1, 1, live ? 1.0f : 0.94f});
    g.ring(x, cy, knob - 0.25f, {0, 0, 0, 0.16f}, 0.5f);
    return changed;
}

bool Ui::mute_button(std::string_view id, const Rect& r, float volume, bool muted) {
    bool clicked = click(id, r);
    float cx = r.x + r.w / 2, cy = r.y + r.h / 2, radius = std::min(r.w, r.h) / 2;
    if (is_active(id)) g.dot(cx, cy, radius, muted ? theme::red.alpha(0.26f) : Color{1, 1, 1, 0.14f});
    else if (hovered(r)) g.dot(cx, cy, radius, muted ? theme::red.alpha(0.20f) : Color{1, 1, 1, 0.09f});
    else if (muted) g.dot(cx, cy, radius, theme::red.alpha(0.13f));
    const wchar_t* speaker = muted            ? glyph::mute
                             : volume < 0.005f ? glyph::volume0
                             : volume < 0.34f  ? glyph::volume1
                             : volume < 0.67f  ? glyph::volume2
                                               : glyph::volume3;
    g.text(speaker, r, muted ? theme::red : hovered(r) ? theme::text : theme::text_dim, Font::Icon, Align::Center);
    return clicked;
}

void Ui::level_bars(float x, float cy, float level) {
    if (level <= 0.01f) return;
    float beat = static_cast<float>(now % 100000) / 1000.0f;
    for (int i = 0; i < 3; i++) {
        float sway = 0.55f + 0.45f * std::sin(beat * (7.0f + 1.7f * static_cast<float>(i)) + static_cast<float>(i) * 2.1f);
        float tall = 3 + 9 * std::min(1.0f, level * 1.6f) * sway;
        g.fill({x + static_cast<float>(i) * 4, cy - tall / 2, 2.5f, tall}, theme::accent, 1.25f);
    }
}

float Ui::begin_scroll(std::string_view id, const Rect& view) {
    scroll_id_ = hash(id);
    scroll_view_ = view;
    Scroll& s = scrolls_[scroll_id_];
    if (in.wheel != 0 && view.contains(in.x, in.y)) {
        s.offset -= in.wheel * kWheelStep;
        again = true;
    }
    s.offset = std::max(0.0f, s.offset);
    g.clip(view);
    clipped_ = true;
    return s.offset;
}

void Ui::end_scroll(float content_height) {
    Scroll& s = scrolls_[scroll_id_];
    float most = std::max(0.0f, content_height - scroll_view_.h);
    if (s.offset > most) {
        s.offset = most;
        again = true;
    }
    if (most > 0) {
        float bar = std::max(28.0f, scroll_view_.h * scroll_view_.h / content_height);
        float y = scroll_view_.y + (scroll_view_.h - bar) * (s.offset / most);
        g.fill({scroll_view_.right() - 5, y, 3, bar}, {1, 1, 1, 0.16f}, 1.5f);
    }
    g.unclip();
    clipped_ = false;
}

void Ui::card(const Rect& r) {
    g.fill(r, theme::card, theme::radius);
    g.stroke(r, theme::card_edge, theme::radius);
    // A faint highlight along the top edge, where light would catch it.
    g.fill({r.x + theme::radius, r.y + 0.5f, r.w - 2 * theme::radius, 1}, {1, 1, 1, 0.05f});
}

void Ui::tile(const Rect& r, const wchar_t* icon, Color tint) {
    g.fill(r, tint.alpha(0.16f), 8);
    g.text(icon, r, tint, Font::Icon, Align::Center);
}

}  // namespace hl::ui
