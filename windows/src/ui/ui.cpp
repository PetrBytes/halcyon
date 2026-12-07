#include "ui.h"

#include <algorithm>
#include <cmath>

#include "../win/util.h"

namespace hl::ui {

namespace {
constexpr uint64_t kHoldFor = 700;  // ms a slider keeps the person's value after they let go
constexpr float kWheelStep = 72;
constexpr uint64_t kScrollLatch = 450;  // ms the wheel stays with a page that it has just scrolled
constexpr float kWheelNudge = 0.02f;    // of a slider's range, for each notch
constexpr float kFast = 22, kGentle = 14;  // easing rates, per second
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
    wheel_next_ = 0;
    if (map) map->clear();
    // Animation runs on a precise clock: the frames of a 240 Hz display are 4 ms apart, and
    // the millisecond tick count moves in steps of 10 to 16.
    double precise = now_seconds();
    dt = static_cast<float>(std::clamp(precise - last_frame_, 0.0, 0.05));
    last_frame_ = precise;
}

void Ui::end_frame() {
    hot_ = hot_next_;
    wheel_hot_ = wheel_next_;
    // A control that vanished mid-click must not stay active for ever.
    if (in.released || !in.down) active_ = 0;
    in.pressed = in.released = false;
    in.wheel = 0;
    in.typed.clear();
    in.keys.clear();
    if (eased_.size() > 4000) eased_.clear();
}

bool Ui::hovered(const Rect& r) const {
    if (clipped_ && !scroll_view_.contains(in.x, in.y)) return false;
    return r.contains(in.x, in.y);
}

float Ui::ease(uint64_t key, float target, float rate) {
    auto found = eased_.find(key);
    if (found == eased_.end()) {
        eased_.emplace(key, target);
        return target;
    }
    float& value = found->second;
    if (value == target) return value;
    value += (target - value) * (1 - std::exp(-rate * dt));
    // Close enough to stop: too small a step to see, for a fade or for a position.
    if (std::fabs(target - value) < std::max(0.004f, 0.002f * std::max(std::fabs(target), std::fabs(value)))) value = target;
    else again = true;
    return value;
}

float Ui::ease(std::string_view id, float target, float rate) { return ease(hash(id), target, rate); }

void Ui::jump(std::string_view id, float value) { eased_[hash(id)] = value; }

void Ui::note(std::string_view id, const Rect& r) {
    float x = r.x + r.w / 2, y = r.y + r.h / 2;
    map->push_back({std::string(id), r, !clipped_ || scroll_view_.contains(x, y)});
}

bool Ui::click(std::string_view id, const Rect& r) {
    uint64_t h = hash(id);
    if (map) note(id, r);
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
    uint64_t h = hash(id);
    float over = ease(h ^ 0x51, enabled && hovered(r) ? 1.0f : 0.0f, kFast);
    float held = ease(h ^ 0x52, is_active(id) ? 1.0f : 0.0f, 40);
    float faded = enabled ? 1.0f : 0.4f;
    Color ink = theme::text;
    switch (kind) {
    case ButtonKind::Primary:
        g.gradient(r, theme::accent_deep, theme::accent, 8, false, faded);
        g.fill(r, {1, 1, 1, 0.10f * over}, 8);
        g.fill(r, {0, 0, 0, 0.16f * held}, 8);
        ink = {1, 1, 1, 1};
        break;
    case ButtonKind::Danger:
        g.fill(r, theme::red.alpha((0.16f + 0.08f * over + 0.06f * held) * faded), 8);
        ink = theme::red;
        break;
    case ButtonKind::Quiet:
        g.fill(r, {1, 1, 1, (0.06f * over + 0.04f * held) * faded}, 8);
        ink = theme::text_dim;
        break;
    default: g.fill(r, {1, 1, 1, (0.08f + 0.04f * over + 0.04f * held) * faded}, 8); break;
    }
    g.text(label, r, ink.alpha(faded), Font::Strong, Align::Center);
    return clicked;
}

bool Ui::icon_button(std::string_view id, const Rect& r, const wchar_t* icon, Color color) {
    bool clicked = click(id, r);
    uint64_t h = hash(id);
    float over = ease(h ^ 0x51, hovered(r) ? 1.0f : 0.0f, kFast);
    float held = ease(h ^ 0x52, is_active(id) ? 1.0f : 0.0f, 40);
    g.fill(r, {1, 1, 1, 0.07f * over + 0.05f * held}, 8);
    g.text(icon, r, color, Font::Icon, Align::Center);
    return clicked;
}

bool Ui::toggle(std::string_view id, const Rect& r, bool& on) {
    Rect pill{r.right() - 40, r.y + (r.h - 22) / 2, 40, 22};
    bool clicked = click(id, pill);
    if (clicked) on = !on;
    uint64_t h = hash(id);
    float over = ease(h ^ 0x51, hovered(pill) ? 1.0f : 0.0f, kFast);
    float t = ease(h ^ 0x53, on ? 1.0f : 0.0f, kFast);  // the knob slides across
    g.fill(pill, {1, 1, 1, (0.10f + 0.04f * over) * (1 - t)}, 11);
    g.stroke(pill, {1, 1, 1, 0.22f * (1 - t)}, 11);
    g.gradient(pill, theme::accent_deep, theme::accent, 11, false, t * (1 - 0.1f * over));
    float x = pill.x + 11 + 18 * t, radius = 6 + t;
    g.dot(x, pill.y + 12, radius + 1, {0, 0, 0, 0.18f * t});
    g.dot(x, pill.y + 11, radius, {1, 1, 1, 0.60f + 0.40f * t});
    return clicked;
}

bool Ui::slider(std::string_view id, const Rect& r, float& value, float meter, bool muted, float lo, float hi,
                float home, const Rect* reach) {
    uint64_t h = hash(id);
    if (map) note(id, r);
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
    bool dragging = active_ == h;
    // The track thickens under the pointer and the knob grows while it is held, as on the Mac.
    float lively = ease(h ^ 0x51, over || dragging ? 1.0f : 0.0f, kFast);
    float gripped = ease(h ^ 0x52, dragging ? 1.0f : 0.0f, kFast);
    const float knob = 7 + gripped;
    const float x0 = r.x + 8, x1 = r.right() - 8, cy = r.y + r.h / 2;

    bool changed = false;
    float shown = std::clamp(value, lo, hi);
    auto hold = held_.find(h);
    // A list that scrolls keeps the wheel for itself everywhere but on the slider.
    if (reach && clipped_ && scrolls_[scroll_id_].most > 0) reach = nullptr;
    bool wheel_here = active_ == 0 && (over || (reach && hovered(*reach)));
    if (wheel_here) wheel_next_ = h;
    if (wheel_here && in.wheel != 0 && wheel_hot_ == h && now >= scroll_latch_) {
        float from = hold != held_.end() && now < hold->second.until ? hold->second.value : shown;
        float chosen = std::clamp(from + in.wheel * kWheelNudge * (hi - lo), lo, hi);
        chosen = std::round(chosen * 100) / 100;  // whole percents
        changed = std::fabs(chosen - from) > 0.0005f;
        held_[h] = {chosen, now + kHoldFor};
        hold = held_.find(h);
        in.wheel = 0;
        again = true;
    }
    if (dragging) {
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
    // Under the finger the knob is exactly where the pointer is. A change from anywhere else
    // (the Mac, another app, a double-click) glides there.
    if (dragging && !reset) eased_[h ^ 0x54] = shown;
    else shown = ease(h ^ 0x54, shown, 26);

    float t = (shown - lo) / (hi - lo);
    float x = x0 + (x1 - x0) * t;
    float thick = 6 + 2 * lively;
    Rect track{r.x, cy - thick / 2, r.w, thick};
    g.fill(track, theme::track, thick / 2);
    if (lo < 0) {
        float mid = (x0 + x1) / 2;
        g.gradient({std::min(mid, x), track.y, std::fabs(x - mid), thick}, theme::accent_deep, theme::accent, thick / 2);
        g.fill({mid - 1, cy - 6, 2, 12}, theme::text_faint, 1);
    } else {
        Rect filled{r.x, track.y, std::max(thick, x - r.x + 4), thick};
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
    g.dot(x, cy, knob, {1, 1, 1, 0.94f + 0.06f * lively});
    g.ring(x, cy, knob - 0.25f, {0, 0, 0, 0.16f}, 0.5f);
    return changed;
}

bool Ui::mute_button(std::string_view id, const Rect& r, float volume, bool muted) {
    bool clicked = click(id, r);
    uint64_t h = hash(id);
    float over = ease(h ^ 0x51, hovered(r) ? 1.0f : 0.0f, kFast);
    float held = ease(h ^ 0x52, is_active(id) ? 1.0f : 0.0f, 40);
    float cx = r.x + r.w / 2, cy = r.y + r.h / 2, radius = std::min(r.w, r.h) / 2;
    if (muted) g.dot(cx, cy, radius, theme::red.alpha(0.13f + 0.07f * over + 0.06f * held));
    else g.dot(cx, cy, radius, {1, 1, 1, 0.09f * over + 0.05f * held});
    const wchar_t* speaker = muted            ? glyph::mute
                             : volume < 0.005f ? glyph::volume0
                             : volume < 0.34f  ? glyph::volume1
                             : volume < 0.67f  ? glyph::volume2
                                               : glyph::volume3;
    Color ink = muted ? theme::red : Color{1, 1, 1, 0.60f + 0.33f * over};
    g.text(speaker, r, ink, Font::Icon, Align::Center);
    return clicked;
}

void Ui::level_bars(float x, float cy, float level) {
    if (level <= 0.01f) return;
    float beat = static_cast<float>(std::fmod(last_frame_, 600.0));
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
    // A slider under a resting pointer takes the wheel. A page that is being scrolled keeps
    // it, so the sliders passing under the pointer are left alone.
    bool for_slider = wheel_hot_ != 0 && now >= scroll_latch_;
    if (in.wheel != 0 && view.contains(in.x, in.y) && !for_slider) {
        s.target = std::clamp(s.target - in.wheel * kWheelStep, 0.0f, s.most);
        if (s.most > 0) scroll_latch_ = now + kScrollLatch;
    }
    // The page glides to where the wheel sent it instead of jumping a notch at a time.
    if (s.offset != s.target) {
        s.offset += (s.target - s.offset) * (1 - std::exp(-kGentle * dt));
        if (std::fabs(s.target - s.offset) < 0.4f) s.offset = s.target;
        else again = true;
    }
    g.clip(view);
    clipped_ = true;
    return std::round(s.offset * g.scale()) / g.scale();  // on whole pixels, so text stays sharp
}

void Ui::end_scroll(float content_height) {
    Scroll& s = scrolls_[scroll_id_];
    s.most = std::max(0.0f, content_height - scroll_view_.h);
    if (s.target > s.most) s.target = s.most;
    if (s.offset > s.most) {
        s.offset = s.most;
        again = true;
    }
    if (s.most > 0) {
        float bar = std::max(28.0f, scroll_view_.h * scroll_view_.h / content_height);
        float y = scroll_view_.y + (scroll_view_.h - bar) * (s.offset / s.most);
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
