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
        fill = theme::accent.alpha(held ? 0.80f : over ? 0.92f : 1.0f);
        ink = {0.03f, 0.07f, 0.13f, 1};
        break;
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
        g.fill(pill, theme::accent.alpha(over ? 0.9f : 1.0f), 11);
        g.dot(pill.right() - 11, pill.y + 11, 7, {0.03f, 0.07f, 0.13f, 1});
    } else {
        g.fill(pill, {1, 1, 1, over ? 0.14f : 0.10f}, 11);
        g.stroke(pill, {1, 1, 1, 0.22f}, 11);
        g.dot(pill.x + 11, pill.y + 11, 6, theme::text_dim);
    }
    return clicked;
}

bool Ui::slider(std::string_view id, const Rect& r, float& value, float meter, Color tint, float lo, float hi) {
    uint64_t h = hash(id);
    const float x0 = r.x + 9, x1 = r.right() - 9, cy = r.y + r.h / 2;
    bool over = hovered(r);
    if (over) hot_next_ = h;
    if (active_ == 0 && over && in.pressed) active_ = h;

    bool changed = false;
    float shown = std::clamp(value, lo, hi);
    auto hold = held_.find(h);
    if (active_ == h) {
        float t = x1 > x0 ? std::clamp((in.x - x0) / (x1 - x0), 0.0f, 1.0f) : 0.0f;
        float chosen = lo + t * (hi - lo);
        // Snap to the middle of a two-sided slider.
        if (lo < 0 && std::fabs(chosen) < 0.04f * (hi - lo)) chosen = 0;
        changed = hold == held_.end() || std::fabs(chosen - hold->second.value) > 0.0005f;
        held_[h] = {chosen, now + kHoldFor};
        shown = chosen;
        if (in.released) active_ = 0;
        again = true;
    } else if (hold != held_.end()) {
        if (now < hold->second.until) shown = hold->second.value;
        else held_.erase(hold);
    }
    value = shown;

    float t = (shown - lo) / (hi - lo);
    float x = x0 + (x1 - x0) * t;
    bool live = over || active_ == h;
    float thick = live ? 5.0f : 4.0f;
    g.fill({x0, cy - thick / 2, x1 - x0, thick}, theme::track, thick / 2);
    if (lo < 0) {
        float mid = (x0 + x1) / 2;
        g.fill({std::min(mid, x), cy - thick / 2, std::fabs(x - mid), thick}, tint, thick / 2);
        g.fill({mid - 1, cy - 5, 2, 10}, theme::text_faint, 1);
    } else {
        g.fill({x0, cy - thick / 2, x - x0, thick}, tint.alpha(meter >= 0 ? 0.42f : 1.0f), thick / 2);
        if (meter > 0.002f)
            g.fill({x0, cy - thick / 2, (x - x0) * std::min(1.0f, meter), thick}, tint, thick / 2);
    }
    g.dot(x, cy, live ? 9.0f : 8.0f, {0, 0, 0, 0.28f});
    g.dot(x, cy, live ? 7.5f : 6.5f, {1, 1, 1, 1});
    return changed;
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
}

void Ui::tile(const Rect& r, const wchar_t* icon, Color tint) {
    g.fill(r, tint.alpha(0.16f), 8);
    g.text(icon, r, tint, Font::Icon, Align::Center);
}

}  // namespace hl::ui
