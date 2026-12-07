#include "pages.h"

#include <windows.h>

#include <algorithm>
#include <cmath>
#include <cstdarg>
#include <cstring>
#include <ctime>
#include <cwchar>
#include <cwctype>

#include "../core/proto.h"
#include "../win/util.h"

#ifndef HL_VERSION
#define HL_VERSION "dev"
#endif

namespace hl::ui {

namespace {

using Pair = LinkStatus::Pair;

/// "Ctrl + Alt + M": modifiers in the order Windows writes them, then the key's own name.
std::wstring shortcut_text(unsigned mods, unsigned vk) {
    std::wstring out;
    if (mods & MOD_WIN) out += L"Win + ";
    if (mods & MOD_CONTROL) out += L"Ctrl + ";
    if (mods & MOD_ALT) out += L"Alt + ";
    if (mods & MOD_SHIFT) out += L"Shift + ";
    if (vk == 0) return out + L"…";
    if ((vk >= '0' && vk <= '9') || (vk >= 'A' && vk <= 'Z')) return out + static_cast<wchar_t>(vk);
    if (vk >= VK_F1 && vk <= VK_F24) return out + L"F" + std::to_wstring(vk - VK_F1 + 1);
    switch (vk) {
    case VK_SPACE: return out + L"Space";
    case VK_PRIOR: return out + L"Page Up";
    case VK_NEXT: return out + L"Page Down";
    case VK_END: return out + L"End";
    case VK_HOME: return out + L"Home";
    case VK_LEFT: return out + L"Left";
    case VK_UP: return out + L"Up";
    case VK_RIGHT: return out + L"Right";
    case VK_DOWN: return out + L"Down";
    case VK_INSERT: return out + L"Insert";
    case VK_DELETE: return out + L"Delete";
    case VK_PAUSE: return out + L"Pause";
    case VK_SNAPSHOT: return out + L"Print Screen";
    case VK_VOLUME_MUTE: return out + L"Mute";
    case VK_VOLUME_DOWN: return out + L"Volume Down";
    case VK_VOLUME_UP: return out + L"Volume Up";
    case VK_MEDIA_PLAY_PAUSE: return out + L"Play/Pause";
    default: break;
    }
    // Everything else as this keyboard's layout names it (punctuation, the number pad).
    if (UINT scan = MapVirtualKeyW(vk, MAPVK_VK_TO_VSC)) {
        wchar_t name[64];
        if (GetKeyNameTextW(static_cast<LONG>(scan << 16), name, 64) > 0) return out + name;
    }
    return out + L"Key " + std::to_wstring(vk);
}

std::wstring fmt(const wchar_t* format, ...) {
    wchar_t buffer[200];
    va_list args;
    va_start(args, format);
    std::vswprintf(buffer, 200, format, args);
    va_end(args);
    return buffer;
}

std::wstring percent(double fraction) { return fmt(L"%d%%", static_cast<int>(std::lround(fraction * 100))); }

std::wstring bytes_text(double bytes) {
    const double gb = 1024.0 * 1024 * 1024, mb = 1024.0 * 1024;
    if (bytes >= 100 * gb) return fmt(L"%.0f GB", bytes / gb);
    if (bytes >= gb) return fmt(L"%.1f GB", bytes / gb);
    if (bytes >= mb) return fmt(L"%.0f MB", bytes / mb);
    return fmt(L"%.0f KB", bytes / 1024);
}

std::wstring rate_text(double per_second) {
    const double mb = 1024.0 * 1024;
    if (per_second >= 10 * mb) return fmt(L"%.0f MB/s", per_second / mb);
    if (per_second >= mb) return fmt(L"%.1f MB/s", per_second / mb);
    if (per_second >= 1024) return fmt(L"%.0f KB/s", per_second / 1024);
    return fmt(L"%.0f B/s", std::max(0.0, per_second));
}

std::wstring date_text(int64_t unix_seconds) {
    time_t t = static_cast<time_t>(unix_seconds);
    struct tm local {};
    if (localtime_s(&local, &t) != 0) return {};
    wchar_t buffer[64];
    std::wcsftime(buffer, 64, L"%#d %b %Y", &local);
    return buffer;
}

/// "Speakers (Realtek Audio)" -> "Speakers" and "Realtek Audio".
void split_device(const std::string& full, std::wstring& name, std::wstring& detail) {
    name = widen(full);
    detail.clear();
    size_t open = name.rfind(L" (");
    if (open != std::wstring::npos && open > 0 && name.back() == L')') {
        detail = name.substr(open + 2, name.size() - open - 3);
        name.resize(open);
    }
}

const wchar_t* device_icon(const std::string& full) {
    std::string lower = full;
    for (char& c : lower) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    auto has = [&](const char* word) { return lower.find(word) != std::string::npos; };
    if (has("headphone") || has("headset") || has("iem") || has("earphone") || has("airpods") || has("buds"))
        return glyph::headphones;
    if (has("sonar")) return glyph::equalizer;
    if (has("nvidia") || has("hdmi") || has("display") || has("monitor")) return glyph::display;
    return glyph::speakers;
}

struct SonarLook {
    const wchar_t* label;
    const wchar_t* icon;
};

SonarLook sonar_look(const std::string& id) {
    if (id == "master") return {L"Master", glyph::volume3};
    if (id == "game") return {L"Game", glyph::game};
    if (id == "chatRender") return {L"Chat", glyph::chat};
    if (id == "media") return {L"Media", glyph::music};
    if (id == "aux") return {L"Aux", glyph::equalizer};
    if (id == "chatCapture") return {L"Microphone", glyph::microphone};
    return {L"Channel", glyph::equalizer};
}

std::string clipboard_digits() {
    std::string digits;
    if (!OpenClipboard(nullptr)) return digits;
    if (HANDLE data = GetClipboardData(CF_UNICODETEXT)) {
        if (const auto* text = static_cast<const wchar_t*>(GlobalLock(data))) {
            for (size_t i = 0; text[i] && i < 64; i++) {
                if (text[i] >= L'0' && text[i] <= L'9') digits.push_back(static_cast<char>(text[i]));
            }
            GlobalUnlock(data);
        }
    }
    CloseClipboard();
    return digits;
}

}  // namespace

struct Pages::Row {
    std::string id;
    const wchar_t* icon = glyph::app;
    std::shared_ptr<const Bytes> image;
    std::wstring name, detail;
    const wchar_t* action = nullptr;
    float volume = 0;
    bool muted = false;
    float meter = -1;
    // What happened this frame.
    bool volume_changed = false, mute_clicked = false, action_clicked = false;
};

void Pages::History::push(float v) {
    std::memmove(values, values + 1, sizeof(float) * (kSize - 1));
    values[kSize - 1] = v;
    if (filled < kSize) filled++;
}

// ---------------------------------------------------------------- data

void Pages::refresh(uint64_t now) {
    // Called for every frame, which on a fast display is hundreds of times a second: only the
    // cheap things happen each time, on a precise clock so the meters move evenly.
    double precise = now_seconds();
    float dt = last_precise_ > 0 ? static_cast<float>(std::clamp(precise - last_precise_, 0.0, 0.25)) : 0.0f;
    last_precise_ = precise;
    now_ = now;

    audio_ = hub_.audio.snapshot();
    sonar_ = hub_.sonar.snapshot();
    stats_ = hub_.stats.stats();
    procs_ = hub_.stats.procs();
    if (link_stale_ || slow_refresh_ == 0 || now - slow_refresh_ >= 500) {
        link_stale_ = false;
        slow_refresh_ = now;
        link_ = hub_.server.status();
        macs_ = hub_.keys.macs();
        mac_names_.clear();
        for (const PairedMac& mac : macs_) mac_names_.emplace_back(proto::fingerprint(mac.key), mac.name);
        settings_ = hub_.settings();
        if (page == Page::Settings) {
            autostart_ = Hub::autostart();
            claude_hook_ = ClaudeEngine::hook_installed();
        }
    }

    // Levels arrive about 25 times a second. Each meter chases the newest peak quickly and
    // falls back slowly, which reads as smooth at any frame rate.
    if (now - levels_at_ >= 20) {
        levels_at_ = now;
        AudioLevels levels = hub_.audio.levels();
        for (const auto& [id, peak] : levels.devices) meters_[id].peak = std::max(meters_[id].peak, peak);
        for (const auto& [id, peak] : levels.sessions) meters_[id].peak = std::max(meters_[id].peak, peak);
    }
    if (meters_.size() > 512) meters_.clear();
    float fall = std::exp(-dt / 0.24f), rise = 1 - std::exp(-dt / 0.03f);
    for (auto& [id, m] : meters_) {
        m.peak *= fall;
        m.shown += (m.peak - m.shown) * (m.peak > m.shown ? rise : 1.0f);
        if (m.shown < 0.002f) m.shown = 0;
    }
    // Only what the mixer shows counts: sound on an output that is folded away moves nothing.
    bool sounding = false;
    for (const AudioSession& s : audio_->sessions) sounding = sounding || meter(s.id) > 0.004f;
    for (const AudioDevice& d : audio_->devices)
        sounding = sounding || ((d.is_default || !settings_.compact_others) && meter(d.id) > 0.004f);
    // One more frame after the last sound, so the meters are drawn at rest.
    lively_ = sounding || was_sounding_;
    was_sounding_ = sounding;

    if (!stats_) {
        stats_seen_ = 0;
    } else if (stats_->revision != stats_seen_) {
        stats_seen_ = stats_->revision;
        cpu_.push(static_cast<float>(stats_->cpu));
        gpu_.push(static_cast<float>(std::max(0.0, stats_->gpu)));
        ram_.push(stats_->ram_total ? static_cast<float>(double(stats_->ram_used) / double(stats_->ram_total)) : 0.0f);
        rx_.push(static_cast<float>(stats_->net_rx));
        tx_.push(static_cast<float>(stats_->net_tx));
    }
    // A code that was refused is taken away, ready for the next try.
    if (link_.pair != Pair::EnterCode || link_.code_tries_left < code_tries_) code_.clear();
    code_tries_ = link_.code_tries_left;
    if (now >= removing_until_) removing_.clear();
}

float Pages::meter(const std::string& id) const {
    auto found = meters_.find(id);
    return found == meters_.end() ? 0.0f : found->second.shown;
}

std::wstring Pages::mac_name(const std::string& fingerprint) const {
    for (const auto& [id, name] : mac_names_) {
        if (id == fingerprint) return widen(name);
    }
    return L"Mac";
}

void Pages::start_pairing() {
    page = Page::Link;
    hub_.server.open_pairing();
}

bool Pages::pairing_open() const {
    return link_.pair == Pair::Waiting || link_.pair == Pair::EnterCode || link_.pair == Pair::Checking;
}

std::wstring Pages::status_line() const {
    if (!link_.sessions.empty()) return L"Linked with " + mac_name(link_.sessions.front().fingerprint);
    return macs_.empty() ? L"No Mac paired" : L"Waiting for your Mac";
}

// ---------------------------------------------------------------- shared pieces

void Pages::section(Ui& ui, float x, float& y, float w, std::wstring_view title, std::wstring_view note) {
    ui.g.text(title, {x + 2, y, w * 0.6f, 22}, theme::text_dim, Font::Strong);
    if (!note.empty())
        ui.g.text(note, {x + w * 0.4f, y, w * 0.6f - 2, 22}, theme::text_faint, Font::Caption, Align::Right);
    y += 30;
}

void Pages::row(Ui& ui, const Rect& r, Row& row, bool compact) {
    Canvas& g = ui.g;
    float cy = r.y + r.h / 2;
    g.fill(r.inset(5, 3), {1, 1, 1, 0.04f * ui.ease(row.id + ":over", ui.hovered(r) ? 1.0f : 0.0f, 20)}, 9);
    std::wstring amount = row.muted ? std::wstring(L"Muted") : percent(row.volume);
    Color amount_ink = row.muted ? theme::red.alpha(0.85f) : theme::text_dim;
    Rect slide, mute;
    if (!compact) {
        Rect icon{r.x + 16, cy - 16, 32, 32};
        if (row.image) g.image(row.image, icon, row.muted ? 0.45f : 1.0f);
        else ui.tile(icon, row.icon, row.muted ? theme::text_dim : theme::accent);
        float name_w = std::clamp(r.w * 0.30f, 150.0f, 250.0f);
        Rect text{r.x + 62, r.y, name_w, r.h};
        float name_end = text.x + std::min(text.w - 18, g.text_width(row.name, Font::Strong));
        if (row.detail.empty()) {
            g.text(row.name, {text.x, text.y, text.w - 18, text.h}, theme::text, Font::Strong);
            ui.level_bars(name_end + 8, cy, row.muted ? 0.0f : row.meter);
        } else {
            g.text(row.name, {text.x, cy - 19, text.w - 18, 20}, theme::text, Font::Strong);
            g.text(row.detail, {text.x, cy + 1, text.w, 18}, theme::text_dim, Font::Caption);
            ui.level_bars(name_end + 8, cy - 9, row.muted ? 0.0f : row.meter);
        }
        float left = text.right() + 14;
        if (row.action) {
            Rect b{left, cy - 14, 110, 28};
            row.action_clicked = ui.button(row.id + ":action", b, row.action);
            left = b.right() + 14;
        }
        mute = {r.right() - 14 - 32, cy - 16, 32, 32};
        Rect pct{mute.x - 58, r.y, 52, r.h};
        slide = {left, cy - 12, pct.x - 6 - left, 24};
        g.text(amount, pct, amount_ink, Font::Body, Align::Right);
    } else {
        // Icon, then the name and amount over the slider, then the speaker: the Mac mixer's row.
        Rect icon{r.x + 12, cy - 15, 30, 30};
        if (row.image) g.image(row.image, icon, row.muted ? 0.45f : 1.0f);
        else ui.tile(icon, row.icon, row.muted ? theme::text_dim : theme::accent);
        mute = {r.right() - 8 - 30, cy - 15, 30, 30};
        float left = icon.right() + 10, right = mute.x - 6;
        Rect pct{right - 52, r.y + 7, 52, 20};
        Rect name{left, r.y + 7, pct.x - left - 16, 20};
        g.text(row.name, name, theme::text, Font::Strong);
        ui.level_bars(name.x + std::min(name.w, g.text_width(row.name, Font::Strong)) + 7, name.y + 10,
                      row.muted ? 0.0f : row.meter);
        g.text(amount, pct, amount_ink, Font::Caption, Align::Right);
        slide = {left, r.y + 28, right - left, 20};
    }
    row.volume_changed = ui.slider(row.id + ":vol", slide, row.volume, row.meter, row.muted, 0, 1, 1,
                                   compact ? &r : nullptr);
    row.mute_clicked = ui.mute_button(row.id + ":mute", mute, row.volume, row.muted);
}

// ---------------------------------------------------------------- mixer

void Pages::mixer(Ui& ui, float x, float& y, float w, bool compact) {
    Canvas& g = ui.g;
    const AudioSnapshot& a = *audio_;
    const float row_h = compact ? 56.0f : 56.0f;
    const float gap = compact ? 10.0f : 22.0f;
    auto divider = [&](float at) { g.fill({x + (compact ? 12.0f : 62.0f), at, w - (compact ? 24.0f : 78.0f), 1}, theme::divider); };

    if (a.devices.empty()) {
        Rect c{x, y, w, 64};
        ui.card(c);
        g.text(a.revision == 0 ? L"Looking for sound devices\x2026" : L"No sound output is connected.",
               c.inset(18, 0), theme::text_dim);
        y += c.h + gap;
    } else {
        // ---- Output
        const AudioDevice* primary = &a.devices.front();
        for (const AudioDevice& d : a.devices) {
            if (d.is_default) primary = &d;
        }
        size_t others = a.devices.size() - 1;
        bool open = !compact && others > 0 && !settings_.compact_others;
        if (!compact) section(ui, x, y, w, L"Output", others ? fmt(L"%zu devices", a.devices.size()) : std::wstring());
        // The window lists the other outputs in full. The tray mixer only offers to switch to one.
        const float pick_h = 40;
        bool switching = compact && others > 0 && switch_open_;
        float fold_h = others == 0 ? 0.0f : compact ? 30.0f : 42.0f;
        float list_h = open ? row_h * static_cast<float>(others) : switching ? pick_h * static_cast<float>(others) + 6 : 0.0f;
        Rect c{x, y, w, row_h + fold_h + list_h};
        ui.card(c);
        float at = c.y;
        auto device_row = [&](const AudioDevice& d, bool is_main) {
            Row r;
            r.id = "dev:" + d.id;
            r.icon = device_icon(d.name);
            split_device(d.name, r.name, r.detail);
            if (!is_main) r.action = L"Make default";
            r.volume = d.volume;
            r.muted = d.muted;
            r.meter = meter(d.id);
            row(ui, {x, at, w, row_h}, r, compact);
            if (r.volume_changed) hub_.set_device(d.id, r.volume, std::nullopt);
            if (r.mute_clicked) hub_.set_device(d.id, std::nullopt, !d.muted);
            if (r.action_clicked) hub_.set_device(d.id, std::nullopt, std::nullopt, true);
            at += row_h;
        };
        device_row(*primary, true);
        if (fold_h > 0 && compact) {
            divider(at);
            Rect fold{x, at, w, fold_h};
            if (ui.click("fly:outputs", fold)) {
                switch_open_ = !switch_open_;
                ui.again = true;
            }
            float lit = ui.ease("fly:outputs:over", ui.hovered(fold) ? 1.0f : 0.0f, 20);
            g.fill({fold.x + 5, fold.y + 3, fold.w - 10, fold.h - 6}, {1, 1, 1, 0.05f * lit}, 7);
            g.text(L"Switch output", {x + 14, at, w - 60, fold_h}, theme::text_dim, Font::Caption);
            g.text(switching ? glyph::chevron_up : glyph::chevron_down, {x + w - 40, at, 28, fold_h}, theme::text_dim,
                   Font::IconSmall, Align::Center);
            at += fold_h;
            if (switching) {
                for (const AudioDevice& d : a.devices) {
                    if (&d == primary) continue;
                    Rect pick{x, at, w, pick_h};
                    std::string id = "out:" + d.id;
                    if (ui.click(id, pick)) {
                        hub_.set_device(d.id, std::nullopt, std::nullopt, true);
                        switch_open_ = false;
                        ui.again = true;
                    }
                    float over = ui.ease(id + ":over", ui.hovered(pick) ? 1.0f : 0.0f, 20);
                    g.fill({pick.x + 5, pick.y + 2, pick.w - 10, pick.h - 4}, {1, 1, 1, 0.06f * over}, 8);
                    ui.tile({x + 14, at + 7, 26, 26}, device_icon(d.name), theme::text_dim);
                    std::wstring name, detail;
                    split_device(d.name, name, detail);
                    if (detail.empty()) {
                        g.text(name, {x + 50, at, w - 64, pick_h}, theme::text, Font::Body);
                    } else {
                        g.text(name, {x + 50, at + 3, w - 64, 18}, theme::text, Font::Body);
                        g.text(detail, {x + 50, at + 20, w - 64, 16}, theme::text_faint, Font::Caption);
                    }
                    at += pick_h;
                }
            }
        } else if (fold_h > 0) {
            divider(at);
            Rect fold{x, at, w, fold_h};
            if (ui.click("mixer:others", fold)) {
                settings_.compact_others = !settings_.compact_others;
                hub_.save_settings(settings_);
                ui.again = true;
            }
            if (ui.hovered(fold)) g.fill({fold.x + 6, fold.y + 4, fold.w - 12, fold.h - 8}, {1, 1, 1, 0.04f}, 8);
            g.text(open ? L"Hide other outputs" : fmt(L"Show %zu other outputs", others), {x + 62, at, w - 120, fold_h},
                   theme::text_dim, Font::Body);
            g.text(open ? glyph::chevron_up : glyph::chevron_down, {x + w - 48, at, 32, fold_h}, theme::text_dim,
                   Font::IconSmall, Align::Center);
            at += fold_h;
            if (open) {
                for (const AudioDevice& d : a.devices) {
                    if (&d == primary) continue;
                    divider(at);
                    device_row(d, false);
                }
            }
        }
        y += c.h + gap;

        // ---- Apps
        size_t playing = 0;
        for (const AudioSession& s : a.sessions) playing += s.active ? 1 : 0;
        if (!compact) section(ui, x, y, w, L"Apps", playing ? fmt(L"%zu playing", playing) : std::wstring());
        if (a.sessions.empty()) {
            Rect empty{x, y, w, 60};
            ui.card(empty);
            g.text(L"No app is using sound right now.", empty.inset(18, 0), theme::text_dim);
            y += empty.h + gap;
        } else {
            Rect apps{x, y, w, row_h * static_cast<float>(a.sessions.size())};
            ui.card(apps);
            at = apps.y;
            for (const AudioSession& s : a.sessions) {
                if (at > apps.y) divider(at);
                Row r;
                r.id = "app:" + s.id;
                r.icon = s.system_sounds ? glyph::bell : glyph::app;
                r.image = s.icon;
                r.name = widen(s.name);
                if (s.dev != primary->id) {
                    if (const AudioDevice* other = a.device(s.dev)) {
                        std::wstring name, detail;
                        split_device(other->name, name, detail);
                        r.detail = L"On " + name;
                    }
                }
                r.volume = s.volume;
                r.muted = s.muted;
                r.meter = meter(s.id);
                row(ui, {x, at, w, row_h}, r, compact);
                if (r.volume_changed) hub_.set_session(s.id, r.volume, std::nullopt);
                if (r.mute_clicked) hub_.set_session(s.id, std::nullopt, !s.muted);
                at += row_h;
            }
            y += apps.h + gap;
        }
    }

    // ---- Sonar
    const SonarSnapshot& sonar = *sonar_;
    if (!sonar.running) return;
    if (compact) {
        g.text(L"SteelSeries Sonar", {x + 6, y - 2, w * 0.6f, 20}, theme::text_dim, Font::Caption);
        g.text(sonar.mode == "stream" ? L"Streamer mode" : L"Classic mode", {x + w * 0.5f, y - 2, w * 0.5f - 6, 20},
               theme::text_faint, Font::Caption, Align::Right);
        y += 24;
    } else {
        section(ui, x, y, w, L"SteelSeries Sonar", sonar.mode == "stream" ? L"Streamer mode" : L"Classic mode");
    }
    float mix_h = sonar.chat_mix ? row_h : 0.0f;
    Rect c{x, y, w, row_h * static_cast<float>(sonar.channels.size()) + mix_h};
    ui.card(c);
    float at = c.y;
    for (const SonarChannel& channel : sonar.channels) {
        if (at > c.y) divider(at);
        SonarLook look = sonar_look(channel.id);
        Row r;
        r.id = "sonar:" + channel.id;
        r.icon = look.icon;
        r.name = look.label;
        r.volume = channel.volume;
        r.muted = channel.muted;
        row(ui, {x, at, w, row_h}, r, compact);
        if (r.volume_changed) hub_.set_sonar(channel.id, r.volume, std::nullopt);
        if (r.mute_clicked) hub_.set_sonar(channel.id, std::nullopt, !channel.muted);
        at += row_h;
    }
    if (sonar.chat_mix) {
        divider(at);
        float cy = at + row_h / 2;
        float value = *sonar.chat_mix;
        if (compact) {
            g.text(L"ChatMix", {x + 14, at + 6, 120, 22}, theme::text, Font::Strong);
            g.text(L"Game", {x + 14, at + 30, 44, 22}, theme::text_dim, Font::Caption);
            g.text(L"Chat", {x + w - 58, at + 30, 44, 22}, theme::text_dim, Font::Caption, Align::Right);
            if (ui.slider("sonar:chatmix", {x + 58, at + 30, w - 116, 22}, value, -1, false, -1, 1, 0))
                hub_.set_chat_mix(value);
        } else {
            ui.tile({x + 16, cy - 16, 32, 32}, glyph::chat, theme::accent);
            g.text(L"ChatMix", {x + 62, cy - 19, 200, 20}, theme::text, Font::Strong);
            g.text(L"Balance between game and chat", {x + 62, cy + 1, 240, 18}, theme::text_dim, Font::Caption);
            float left = x + 62 + std::clamp(w * 0.30f, 150.0f, 250.0f) + 14;
            g.text(L"Game", {left, at, 44, row_h}, theme::text_dim, Font::Caption);
            g.text(L"Chat", {x + w - 16 - 44, at, 44, row_h}, theme::text_dim, Font::Caption, Align::Right);
            if (ui.slider("sonar:chatmix", {left + 48, cy - 12, x + w - 16 - 48 - (left + 48), 24}, value, -1, false,
                          -1, 1, 0))
                hub_.set_chat_mix(value);
        }
    }
    y += c.h + gap;
}

// ---------------------------------------------------------------- system

void Pages::metric(Ui& ui, const Rect& r, std::wstring_view title, std::wstring_view model, std::wstring_view big,
                   std::wstring_view line1, std::wstring_view line2, const History& history, float top,
                   Color color) {
    Canvas& g = ui.g;
    ui.card(r);
    g.text(title, {r.x + 18, r.y + 14, 110, 20}, theme::text, Font::Strong);
    g.text(model, {r.x + 130, r.y + 14, r.w - 148, 20}, theme::text_faint, Font::Caption, Align::Right);
    g.text(big, {r.x + 18, r.y + 40, r.w * 0.55f, 42}, theme::text, Font::Number);
    g.text(line1, {r.x + r.w * 0.45f, r.y + 45, r.w * 0.55f - 18, 18}, theme::text_dim, Font::Caption, Align::Right);
    g.text(line2, {r.x + r.w * 0.45f, r.y + 63, r.w * 0.55f - 18, 18}, theme::text_dim, Font::Caption, Align::Right);
    Rect plot{r.x + 18, r.bottom() - 76, r.w - 36, 58};
    g.fill({plot.x, plot.y, plot.w, 1}, theme::divider);
    g.fill({plot.x, plot.y + plot.h / 2, plot.w, 1}, theme::divider);
    g.fill({plot.x, plot.bottom(), plot.w, 1}, theme::divider);
    g.chart(plot, history.values, History::kSize, top, color, history.first());
}

void Pages::system(Ui& ui, float x, float& y, float w) {
    Canvas& g = ui.g;
    const SystemInfo& info = hub_.stats.info();
    if (!stats_) {
        Rect c{x, y, w, 64};
        ui.card(c);
        g.text(L"Taking the first readings\x2026", c.inset(18, 0), theme::text_dim);
        y += c.h + 24;
        return;
    }
    const StatsSnapshot& s = *stats_;
    bool two = w >= 620;
    float gap = 16, cw = two ? (w - gap) / 2 : w;
    auto next = [&](int column, float h) {
        Rect r{x + (two ? static_cast<float>(column) * (cw + gap) : 0.0f), y, cw, h};
        if (!two || column == 1) y += h + gap;
        return r;
    };

    // ---- Processor
    Rect cpu = next(0, 246);
    metric(ui, cpu, L"Processor", widen(info.cpu), percent(s.cpu),
           s.cpu_mhz > 0 ? fmt(L"%.2f GHz", s.cpu_mhz / 1000.0) : std::wstring(), fmt(L"%d threads", info.cores),
           cpu_, 1, theme::accent);
    if (!s.cores.empty()) {
        float bx = cpu.x + 18, bw = cpu.w - 36, by = cpu.y + 96, bh = 30;
        float each = (bw - 3 * static_cast<float>(s.cores.size() - 1)) / static_cast<float>(s.cores.size());
        for (size_t i = 0; i < s.cores.size(); i++) {
            float left = bx + static_cast<float>(i) * (each + 3);
            g.fill({left, by, each, bh}, theme::track, 2);
            float h = std::max(2.0f, bh * s.cores[i]);
            g.fill({left, by + bh - h, each, h}, theme::accent.alpha(0.55f + 0.45f * s.cores[i]), 2);
        }
    }

    // ---- Graphics
    Rect gpu = next(1, 246);
    std::wstring heat = s.gpu_temp >= 0 ? fmt(L"%.0f \xB0" L"C", s.gpu_temp) : std::wstring();
    if (s.gpu_power >= 0) heat += (heat.empty() ? L"" : L"  \xB7  ") + fmt(L"%.0f W", s.gpu_power);
    std::wstring spin = s.gpu_fan >= 0 ? L"Fan " + percent(s.gpu_fan) : std::wstring();
    if (s.gpu_mhz > 0) spin += (spin.empty() ? L"" : L"  \xB7  ") + fmt(L"%.0f MHz", s.gpu_mhz);
    metric(ui, gpu, L"Graphics", widen(info.gpu), s.gpu >= 0 ? percent(s.gpu) : L"\x2013", heat, spin, gpu_, 1,
           theme::green);
    if (s.vram_total > 0) {
        float bx = gpu.x + 18, bw = gpu.w - 36, by = gpu.y + 96;
        g.text(L"Video memory", {bx, by, 140, 16}, theme::text_dim, Font::Caption);
        g.text(bytes_text(double(s.vram_used)) + L" of " + bytes_text(double(s.vram_total)), {bx + 140, by, bw - 140, 16},
               theme::text_dim, Font::Caption, Align::Right);
        g.fill({bx, by + 21, bw, 6}, theme::track, 3);
        g.fill({bx, by + 21, bw * static_cast<float>(double(s.vram_used) / double(s.vram_total)), 6}, theme::green, 3);
    }

    // ---- Memory and network
    Rect ram = next(0, 180);
    double ram_part = s.ram_total ? double(s.ram_used) / double(s.ram_total) : 0;
    metric(ui, ram, L"Memory", bytes_text(double(s.ram_total)) + L" installed", percent(ram_part),
           bytes_text(double(s.ram_used)) + L" in use",
           bytes_text(double(s.ram_total - std::min(s.ram_total, s.ram_used))) + L" free", ram_, 1, theme::purple);

    Rect net = next(1, 180);
    float busiest = 16 * 1024;
    for (int i = 0; i < History::kSize; i++) busiest = std::max({busiest, rx_.values[i], tx_.values[i]});
    metric(ui, net, L"Network", L"", L"", L"", L"", rx_, busiest * 1.15f, theme::accent);
    g.chart({net.x + 18, net.bottom() - 76, net.w - 36, 58}, tx_.values, History::kSize, busiest * 1.15f, theme::orange,
            tx_.first());
    float half = (net.w - 36) / 2;
    g.text(L"\x2193  " + rate_text(s.net_rx), {net.x + 18, net.y + 44, half, 30}, theme::accent, Font::Title);
    g.text(L"\x2191  " + rate_text(s.net_tx), {net.x + 18 + half, net.y + 44, half, 30}, theme::orange, Font::Title);
    g.text(L"Download", {net.x + 18, net.y + 72, half, 16}, theme::text_faint, Font::Caption);
    g.text(L"Upload", {net.x + 18 + half, net.y + 72, half, 16}, theme::text_faint, Font::Caption);

    // ---- Storage
    {
        Rect c{x, y, w, 54 + 36 * static_cast<float>(s.drives.size()) + 8};
        ui.card(c);
        g.text(L"Storage", {c.x + 18, c.y + 14, 120, 20}, theme::text, Font::Strong);
        if (s.disk_read >= 0)
            g.text(L"Reading " + rate_text(s.disk_read) + L"  \xB7  Writing " + rate_text(s.disk_write),
                   {c.x + 140, c.y + 14, c.w - 158, 20}, theme::text_dim, Font::Caption, Align::Right);
        float at = c.y + 50;
        for (const auto& drive : s.drives) {
            double part = drive.total ? double(drive.used) / double(drive.total) : 0;
            g.text(widen(drive.name), {c.x + 18, at, 40, 24}, theme::text, Font::Strong);
            g.text(bytes_text(double(drive.used)) + L" of " + bytes_text(double(drive.total)),
                   {c.right() - 18 - 170, at, 170, 24}, theme::text_dim, Font::Caption, Align::Right);
            Rect bar{c.x + 62, at + 9, c.w - 62 - 18 - 180, 6};
            g.fill(bar, theme::track, 3);
            g.fill({bar.x, bar.y, bar.w * static_cast<float>(part), bar.h}, part > 0.9 ? theme::orange : theme::accent, 3);
            at += 36;
        }
        y += c.h + gap;
    }

    // ---- Programs
    {
        std::vector<ProcRow> rows = procs_ ? procs_->rows : std::vector<ProcRow>();
        std::sort(rows.begin(), rows.end(), [&](const ProcRow& p, const ProcRow& q) {
            if (proc_sort_ == 1) return p.mem > q.mem;
            if (proc_sort_ == 2 && p.gpu != q.gpu) return p.gpu > q.gpu;
            return p.cpu != q.cpu ? p.cpu > q.cpu : p.mem > q.mem;
        });
        size_t shown = std::min<size_t>(rows.size(), 12);
        Rect c{x, y, w, 52 + 30 * static_cast<float>(std::max<size_t>(shown, 1)) + 10};
        ui.card(c);
        g.text(L"Programs", {c.x + 18, c.y + 14, 160, 20}, theme::text, Font::Strong);
        const wchar_t* heads[] = {L"CPU", L"Memory", L"GPU"};
        const float widths[] = {76, 96, 70};
        float right = c.right() - 18;
        Rect columns[3];
        for (int i = 2; i >= 0; i--) {
            columns[i] = {right - widths[i], c.y + 12, widths[i], 24};
            right -= widths[i];
        }
        for (int i = 0; i < 3; i++) {
            if (ui.click(std::string("procs:sort") + char('0' + i), columns[i])) {
                proc_sort_ = i;
                ui.again = true;
            }
            g.text(heads[i], columns[i], proc_sort_ == i ? theme::accent : theme::text_dim,
                   proc_sort_ == i ? Font::Strong : Font::Caption, Align::Right);
        }
        float at = c.y + 46;
        if (rows.empty()) g.text(L"Reading\x2026", {c.x + 18, at, 200, 30}, theme::text_dim);
        for (size_t i = 0; i < shown; i++) {
            const ProcRow& p = rows[i];
            if (i > 0) g.fill({c.x + 18, at, c.w - 36, 1}, theme::divider);
            std::wstring name = widen(p.name);
            if (name.size() > 4 && _wcsicmp(name.c_str() + name.size() - 4, L".exe") == 0) name.resize(name.size() - 4);
            float name_w = columns[0].x - c.x - 30;
            float used = std::min(name_w, g.text_width(name, Font::Body));
            g.text(name, {c.x + 18, at, name_w, 30}, theme::text);
            if (p.count > 1)
                g.text(fmt(L"%d", p.count), {c.x + 18 + used + 8, at, 40, 30}, theme::text_faint, Font::Caption);
            g.text(fmt(L"%.1f%%", p.cpu * 100), {columns[0].x, at, columns[0].w, 30},
                   p.cpu > 0.05 ? theme::text : theme::text_dim, Font::Body, Align::Right);
            g.text(bytes_text(double(p.mem)), {columns[1].x, at, columns[1].w, 30}, theme::text_dim, Font::Body,
                   Align::Right);
            g.text(p.gpu >= 0 ? fmt(L"%.0f%%", p.gpu * 100) : std::wstring(L"\x2013"),
                   {columns[2].x, at, columns[2].w, 30}, p.gpu > 0.05 ? theme::text : theme::text_dim, Font::Body,
                   Align::Right);
            at += 30;
        }
        y += c.h + gap;
    }
}

// ---------------------------------------------------------------- link

void Pages::code_entry(Ui& ui, float x, float y) {
    Canvas& g = ui.g;
    for (wchar_t c : ui.in.typed) {
        if (c >= L'0' && c <= L'9') {
            if (code_.size() < 12) code_.push_back(static_cast<char>(c));
        } else if (c == L'\b') {
            if (!code_.empty()) code_.pop_back();
        } else if (c == 0x16) {  // Ctrl+V
            std::string pasted = clipboard_digits();
            if (pasted.size() == 12) code_ = pasted;
        } else if (c == L'\r' && code_.size() == 12) {
            hub_.server.submit_code(code_);
        }
    }
    const float cell = 30, box_w = cell * 4 + 20, box_h = 56;
    for (int group = 0; group < 3; group++) {
        Rect box{x + static_cast<float>(group) * (box_w + 12), y, box_w, box_h};
        size_t first = static_cast<size_t>(group) * 4;
        bool current = code_.size() >= first && code_.size() < first + 4;
        g.fill(box, {1, 1, 1, 0.06f}, 10);
        g.stroke(box, current ? theme::accent : theme::card_edge, 10, current ? 1.5f : 1.0f);
        for (size_t i = 0; i < 4; i++) {
            Rect slot{box.x + 10 + cell * static_cast<float>(i), box.y, cell, box_h};
            if (first + i < code_.size()) {
                wchar_t digit[2] = {static_cast<wchar_t>(code_[first + i]), 0};
                g.text(digit, slot, theme::text, Font::Digits, Align::Center);
            } else if (first + i == code_.size() && (now_ / 530) % 2 == 0) {
                g.fill({slot.x + cell / 2 - 1, slot.y + 15, 2, box_h - 30}, theme::accent, 1);
            } else {
                g.dot(slot.x + cell / 2, slot.y + box_h / 2, 2.5f, theme::text_faint);
            }
        }
    }
}

void Pages::link(Ui& ui, float x, float& y, float w) {
    Canvas& g = ui.g;
    const float gap = 24;

    // ---- This PC
    {
        Rect c{x, y, w, 76};
        ui.card(c);
        ui.tile({c.x + 18, c.y + 20, 36, 36}, glyph::pc, theme::accent);
        g.text(widen(hub_.stats.info().host), {c.x + 68, c.y + 17, c.w - 240, 22}, theme::text, Font::Strong);
        std::wstring state;
        if (link_.listening) {
            state = fmt(L"Ready on port %u. Only devices on your own network can reach it.", link_.port);
        } else {
            state = L"Not listening. Nothing can connect until a Mac is paired.";
        }
        g.text(state, {c.x + 68, c.y + 39, c.w - 86, 20}, theme::text_dim, Font::Caption);
        g.text(L"ID " + widen(hub_.keys.fingerprint()), {c.right() - 170, c.y + 17, 152, 22}, theme::text_faint,
               Font::Caption, Align::Right);
        y += c.h + gap;
    }

    // ---- Paired Macs
    section(ui, x, y, w, L"Paired Macs", macs_.empty() ? std::wstring() : fmt(L"%zu of %zu", macs_.size(), KeyStore::kMaxMacs));
    if (macs_.empty()) {
        Rect c{x, y, w, 60};
        ui.card(c);
        g.text(L"No Mac is paired with this PC yet.", c.inset(18, 0), theme::text_dim);
        y += c.h + gap;
    } else {
        Rect c{x, y, w, 64 * static_cast<float>(macs_.size())};
        ui.card(c);
        float at = c.y;
        for (size_t i = 0; i < macs_.size(); i++) {
            const PairedMac& mac = macs_[i];
            const std::string& print = mac_names_[i].first;
            const LinkStatus::Session* session = nullptr;
            for (const auto& s : link_.sessions) {
                if (s.fingerprint == print) session = &s;
            }
            if (i > 0) g.fill({x + 68, at, w - 86, 1}, theme::divider);
            ui.tile({x + 18, at + 14, 36, 36}, glyph::laptop, session ? theme::green : theme::text_dim);
            g.text(widen(mac.name), {x + 68, at + 12, w - 260, 22}, theme::text, Font::Strong);
            std::wstring detail;
            if (session) {
                detail = L"Connected from " + widen(session->address);
                g.dot(x + 73, at + 43, 3.5f, theme::green);
            } else {
                detail = mac.last_seen ? L"Last connected " + date_text(mac.last_seen) : L"Hasn't connected yet";
            }
            g.text(detail, {x + (session ? 84.0f : 68.0f), at + 33, w - 280, 20}, theme::text_dim, Font::Caption);
            bool confirming = !removing_.empty() && removing_ == mac.key;
            Rect b{c.right() - 18 - 110, at + 17, 110, 30};
            if (ui.button("mac:remove:" + print, b, confirming ? L"Really remove" : L"Remove",
                          confirming ? ButtonKind::Danger : ButtonKind::Plain)) {
                if (confirming) {
                    hub_.server.revoke(mac.key);
                    removing_.clear();
                } else {
                    removing_ = mac.key;
                    removing_until_ = now_ + 4000;
                }
            }
            at += 64;
        }
        y += c.h + gap;
    }

    // ---- Pairing
    section(ui, x, y, w, L"Pair a Mac");
    switch (link_.pair) {
    case Pair::Waiting: {
        Rect c{x, y, w, 176};
        ui.card(c);
        const wchar_t* steps[] = {L"On the Mac, open Halcyon, go to PC Link and click Pair a PC.",
                                  L"Choose this PC from the list and click Pair.",
                                  L"Type the 12-digit code the Mac shows into this window."};
        for (int i = 0; i < 3; i++) {
            float at = c.y + 18 + 30 * static_cast<float>(i);
            g.dot(c.x + 30, at + 11, 11, theme::accent.alpha(0.18f));
            g.text(fmt(L"%d", i + 1), {c.x + 19, at, 22, 22}, theme::accent, Font::Strong, Align::Center);
            g.text(steps[i], {c.x + 52, at, c.w - 70, 22}, theme::text);
        }
        uint64_t left = link_.pair_closes_at > now_ ? (link_.pair_closes_at - now_) / 1000 : 0;
        std::wstring waiting = fmt(L"Waiting for the Mac\x2026  Closes in %llu:%02llu", left / 60, left % 60);
        g.text(link_.pair_note.empty() ? waiting : widen(link_.pair_note), {c.x + 18, c.bottom() - 52, c.w - 150, 34},
               link_.pair_note.empty() ? theme::text_dim : theme::orange, Font::Body);
        if (ui.button("pair:cancel", {c.right() - 18 - 96, c.bottom() - 50, 96, 32}, L"Cancel")) hub_.server.close_pairing();
        y += c.h + gap;
        break;
    }
    case Pair::EnterCode: {
        Rect c{x, y, w, 196};
        ui.card(c);
        g.text(widen(link_.pair_mac) + L" wants to pair", {c.x + 18, c.y + 16, c.w - 36, 22}, theme::text, Font::Strong);
        g.text(L"Type the code shown on the Mac. Only pair a Mac you are looking at right now.",
               {c.x + 18, c.y + 38, c.w - 36, 20}, theme::text_dim, Font::Caption);
        code_entry(ui, c.x + 18, c.y + 70);
        std::wstring note = widen(link_.pair_note);
        if (!note.empty() && link_.code_tries_left > 0)
            note += fmt(link_.code_tries_left == 1 ? L" %d try left." : L" %d tries left.", link_.code_tries_left);
        g.text(note, {c.x + 18, c.bottom() - 52, c.w - 270, 34}, theme::orange, Font::Caption);
        if (ui.button("pair:cancel", {c.right() - 18 - 96, c.bottom() - 50, 96, 32}, L"Cancel")) hub_.server.close_pairing();
        if (ui.button("pair:go", {c.right() - 18 - 96 - 12 - 110, c.bottom() - 50, 110, 32}, L"Pair", ButtonKind::Primary,
                      code_.size() == 12))
            hub_.server.submit_code(code_);
        y += c.h + gap;
        break;
    }
    case Pair::Checking: {
        Rect c{x, y, w, 64};
        ui.card(c);
        g.text(L"Checking the code with the Mac\x2026", c.inset(18, 0), theme::text_dim);
        y += c.h + gap;
        break;
    }
    default: {
        bool done = link_.pair == Pair::Done, failed = link_.pair == Pair::Failed;
        std::wstring title = L"Add a Mac", detail = L"Takes a minute and only has to be done once for each Mac.";
        Color tint = theme::accent;
        const wchar_t* icon = glyph::link;
        if (done) {
            title = L"Paired with " + widen(link_.pair_mac);
            detail = L"It connects by itself whenever both are on the same network.";
            tint = theme::green;
            icon = glyph::check;
        } else if (failed) {
            title = L"Pairing didn't finish";
            detail = widen(link_.pair_note);
            tint = theme::orange;
            icon = glyph::info;
        }
        // The detail wraps in a narrow window (a failure note can be long), and the card grows.
        const float text_w = w - 68 - 16 - 140 - 18;
        const float detail_h = g.text_height(detail, Font::Caption, text_w);
        Rect c{x, y, w, std::max(76.0f, 39 + detail_h + 17)};
        ui.card(c);
        ui.tile({c.x + 18, c.y + (c.h - 36) / 2, 36, 36}, icon, tint);
        g.text(title, {c.x + 68, c.y + 17, text_w, 22}, theme::text, Font::Strong);
        g.text(detail, {c.x + 68, c.y + 39, text_w, detail_h + 4}, theme::text_dim, Font::Caption, Align::Left, true);
        if (ui.button("pair:open", {c.right() - 18 - 140, c.y + (c.h - 34) / 2, 140, 34}, done ? L"Pair another" : L"Pair a Mac",
                      ButtonKind::Primary))
            hub_.server.open_pairing();
        y += c.h + gap;
        break;
    }
    }

    // ---- What a Mac can do
    {
        const wchar_t* text =
            L"Everything between this PC and your Mac is encrypted, and only devices on your own network can "
            L"connect. A paired Mac can read the figures on the System page and change volumes. It can't run "
            L"programs, open files or control anything else.";
        float text_h = g.text_height(text, Font::Caption, w - 86);
        Rect c{x, y, w, std::max(68.0f, text_h + 34)};
        ui.card(c);
        ui.tile({c.x + 18, c.y + 16, 36, 36}, glyph::shield, theme::green);
        g.text(text, {c.x + 68, c.y + 17, c.w - 86, text_h + 4}, theme::text_dim, Font::Caption, Align::Left, true);
        y += c.h + gap;
    }
}

// ---------------------------------------------------------------- settings

void Pages::settings(Ui& ui, float x, float& y, float w) {
    Canvas& g = ui.g;
    auto setting = [&](const Rect& r, const char* id, const wchar_t* title, const wchar_t* detail, bool& value) {
        g.text(title, {r.x + 18, r.y + 12, r.w - 100, 22}, theme::text, Font::Strong);
        g.text(detail, {r.x + 18, r.y + 34, r.w - 100, 20}, theme::text_dim, Font::Caption);
        return ui.toggle(id, {r.x, r.y, r.w - 18, r.h}, value);
    };

    // Keys pressed while the shortcut button waits for new ones.
    for (const Input::Key& k : ui.in.keys) {
        if (!recording_) break;
        ui.again = true;
        if (k.vk == VK_ESCAPE && k.mods == 0) {
            recording_ = shortcut_refused_ = false;
        } else if (k.vk == VK_SHIFT || k.vk == VK_CONTROL || k.vk == VK_MENU || k.vk == VK_LWIN || k.vk == VK_RWIN ||
                   (k.vk >= VK_LSHIFT && k.vk <= VK_RMENU)) {
            // A modifier on its own: keep waiting for the rest.
        } else if (valid_shortcut(k.mods, k.vk)) {
            settings_.hotkey_mods = k.mods;
            settings_.hotkey_key = k.vk;
            settings_.hotkey = true;
            hub_.save_settings(settings_);
            recording_ = shortcut_refused_ = false;
        } else {
            shortcut_refused_ = true;
        }
    }
    const std::wstring keys_name = shortcut_text(settings_.hotkey_mods, settings_.hotkey_key);
    const bool taken = settings_.hotkey && hotkey_taken && !recording_;
    std::wstring keys_detail;
    if (recording_)
        keys_detail = shortcut_refused_ ? L"Use Ctrl, Alt or the Windows key with one other key. Esc cancels."
                                        : L"Press the keys you want to use, or Esc to cancel.";
    else if (taken)
        keys_detail = L"Another program is using " + keys_name + L". Click it to choose different keys.";
    else
        keys_detail = L"Shows the tray mixer from any app or game. Press it again, or Esc, to put it away.";
    const float keys_w = 156;
    const float keys_text_w = w - 18 - 40 - 16 - keys_w - 16 - 18;
    const float keys_detail_h = g.text_height(keys_detail, Font::Caption, keys_text_w);
    const float keys_row_h = std::max(66.0f, 34 + keys_detail_h + 14);

    section(ui, x, y, w, L"General");
    Rect c{x, y, w, 132 + keys_row_h};
    ui.card(c);
    bool start = autostart_;
    if (setting({x, y, w, 66}, "set:autostart", L"Start with Windows",
                L"Opens quietly in the tray when you sign in, so your Mac can always connect.", start)) {
        Hub::set_autostart(start);
        autostart_ = Hub::autostart();
    }
    g.fill({x + 18, y + 66, w - 36, 1}, theme::divider);
    bool keep = settings_.close_to_tray;
    if (setting({x, y + 66, w, 66}, "set:tray", L"Keep running when the window is closed",
                L"Closing the window leaves Halcyon Link in the tray. Turn off to quit instead.", keep)) {
        settings_.close_to_tray = keep;
        hub_.save_settings(settings_);
    }
    g.fill({x + 18, y + 132, w - 36, 1}, theme::divider);
    {
        // The mixer's shortcut: a switch, and a button showing the keys that records new ones.
        Rect r{x, y + 132, w, keys_row_h};
        g.text(L"Open the mixer with a shortcut", {r.x + 18, r.y + 12, keys_text_w, 22}, theme::text, Font::Strong);
        g.text(keys_detail, {r.x + 18, r.y + 34, keys_text_w, keys_detail_h + 4},
               taken ? theme::orange : theme::text_dim, Font::Caption, Align::Left, true);
        std::wstring label = keys_name;
        if (recording_) {
            // The modifiers show as they are held, so the person can see what is being read.
            unsigned held = (GetKeyState(VK_MENU) < 0 ? MOD_ALT : 0) | (GetKeyState(VK_CONTROL) < 0 ? MOD_CONTROL : 0) |
                            (GetKeyState(VK_SHIFT) < 0 ? MOD_SHIFT : 0) |
                            (GetKeyState(VK_LWIN) < 0 || GetKeyState(VK_RWIN) < 0 ? MOD_WIN : 0);
            label = held ? shortcut_text(held, 0) : L"Press keys…";
        }
        Rect keys{r.right() - 18 - 40 - 16 - keys_w, r.y + (r.h - 32) / 2, keys_w, 32};
        if (ui.button("set:hotkey-keys", keys, label, recording_ ? ButtonKind::Primary : ButtonKind::Plain)) {
            recording_ = !recording_;
            shortcut_refused_ = false;
        }
        bool shortcut = settings_.hotkey;
        if (ui.toggle("set:hotkey", {r.x, r.y, r.w - 18, r.h}, shortcut)) {
            settings_.hotkey = shortcut;
            recording_ = shortcut_refused_ = false;
            hub_.save_settings(settings_);
        }
    }
    y += c.h + 24;

    section(ui, x, y, w, L"Claude Code", L"For your Mac's Claude widget");
    {
        // Sharing: off until the owner turns it on. Then the plan limits, which need the
        // status line connected.
        std::wstring hook_detail = claude_error_.empty()
            ? (claude_hook_ ? L"Connected. Your 5-hour and weekly limits update after each reply."
                            : L"Adds a small script to Claude Code's status line. Your own status line keeps working.")
            : widen(claude_error_);
        const float text_w = w - 18 - 140 - 16 - 18;
        const float hook_h = std::max(66.0f, 34 + g.text_height(hook_detail, Font::Caption, text_w) + 14);
        Rect card{x, y, w, 66 + hook_h};
        ui.card(card);
        bool share = settings_.share_claude;
        if (setting({x, y, w, 66}, "set:claude-share", L"Count this PC's Claude usage on your Mac",
                    L"Sends token counts and plan limits only: never prompts, code or your Claude login.", share)) {
            settings_.share_claude = share;
            hub_.save_settings(settings_);
        }
        g.fill({x + 18, y + 66, w - 36, 1}, theme::divider);
        Rect r{x, y + 66, w, hook_h};
        g.text(L"Plan limits", {r.x + 18, r.y + 12, text_w, 22}, theme::text, Font::Strong);
        g.text(hook_detail, {r.x + 18, r.y + 34, text_w, hook_h - 40},
               claude_error_.empty() ? theme::text_dim : theme::orange, Font::Caption, Align::Left, true);
        Rect b{r.right() - 18 - 140, r.y + (r.h - 32) / 2, 140, 32};
        if (ui.button("set:claude-hook", b, claude_hook_ ? L"Disconnect" : L"Connect",
                      claude_hook_ ? ButtonKind::Plain : ButtonKind::Primary)) {
            claude_error_.clear();
            bool ok = claude_hook_ ? ClaudeEngine::uninstall_hook(claude_error_) : ClaudeEngine::install_hook(claude_error_);
            if (ok) claude_error_.clear();
            claude_hook_ = ClaudeEngine::hook_installed();
        }
        y += card.h + 24;
    }

    section(ui, x, y, w, L"Shortcuts");
    {
        struct Tip {
            const wchar_t* what;
            const wchar_t* does;
        };
        static const Tip tips[] = {{L"Click the tray icon", L"Opens the mixer"},
                                   {L"Double-click the tray icon", L"Opens this window"},
                                   {L"Middle-click the tray icon", L"Mutes or unmutes the sound"},
                                   {L"Right-click the tray icon", L"A menu, with Windows sound settings"},
                                   {L"Scroll over a slider", L"Changes its volume a little at a time"},
                                   {L"Double-click a slider", L"Puts it back to 100%"}};
        const float line = 32;
        Rect tip_card{x, y, w, line * static_cast<float>(std::size(tips)) + 16};
        ui.card(tip_card);
        float at = tip_card.y + 8;
        for (size_t i = 0; i < std::size(tips); i++) {
            if (i > 0) g.fill({x + 18, at, w - 36, 1}, theme::divider);
            g.text(tips[i].what, {x + 18, at, w * 0.45f, line}, theme::text);
            g.text(tips[i].does, {x + w * 0.45f, at, w * 0.55f - 18, line}, theme::text_dim, Font::Body, Align::Right);
            at += line;
        }
        y += tip_card.h + 24;
    }

    section(ui, x, y, w, L"About");
    Rect about{x, y, w, 76};
    ui.card(about);
    ui.tile({about.x + 18, about.y + 20, 36, 36}, glyph::info, theme::accent);
    g.text(L"Halcyon Link " + widen(HL_VERSION), {about.x + 68, about.y + 17, about.w - 240, 22}, theme::text,
           Font::Strong);
    g.text(L"The Windows side of Halcyon: a mixer, system figures and a private link to your Mac.",
           {about.x + 68, about.y + 39, about.w - 230, 20}, theme::text_dim, Font::Caption);
    if (ui.button("set:quit", {about.right() - 18 - 130, about.y + 22, 130, 32}, L"Quit Halcyon Link")) wants_quit = true;
    y += about.h + 24;
}

// ---------------------------------------------------------------- windows

void Pages::draw_main(Ui& ui, float width, float height) {
    Canvas& g = ui.g;
    const float side = 216;
    // Over a system backdrop the sidebar is only a shade darker; without one it is a solid colour.
    g.fill({0, 0, side, height}, ui.glass ? Color{0, 0, 0, 0.16f} : theme::sidebar);
    g.fill({side - 1, 0, 1, height}, theme::divider);
    g.text(L"Halcyon Link", {22, 20, side - 44, 26}, theme::text, Font::Title);
    g.text(widen(hub_.stats.info().host), {22, 44, side - 44, 18}, theme::text_faint, Font::Caption);

    struct Item {
        Page page;
        const wchar_t* icon;
        const wchar_t* label;
        const char* id;
    };
    static const Item items[] = {{Page::Mixer, glyph::equalizer, L"Mixer", "nav:mixer"},
                                 {Page::System, glyph::chart, L"System", "nav:system"},
                                 {Page::Link, glyph::link, L"Link", "nav:link"},
                                 {Page::Settings, glyph::settings, L"Settings", "nav:settings"}};
    float at = 88, chosen_y = at;
    for (const Item& item : items) {
        Rect r{12, at, side - 24, 38};
        bool selected = page == item.page;
        if (ui.click(item.id, r) && !selected) {
            page = item.page;
            recording_ = false;  // a shortcut half-recorded is dropped
            slow_refresh_ = 0;
            ui.jump("page:rise", 14);  // the new page settles into place
            ui.again = true;
            selected = true;
        }
        if (selected) chosen_y = at;
        float lit = ui.ease(std::string(item.id) + ":on", selected ? 1.0f : 0.0f, 20);
        float over = ui.ease(std::string(item.id) + ":over", ui.hovered(r) ? 1.0f : 0.0f, 20);
        g.fill(r, {1, 1, 1, 0.09f * lit + 0.05f * over * (1 - lit)}, 8);
        g.text(item.icon, {r.x + 10, r.y, 28, r.h}, selected ? theme::accent : theme::text_dim, Font::Icon, Align::Center);
        g.text(item.label, {r.x + 46, r.y, r.w - 52, r.h}, selected ? theme::text : theme::text_dim,
               selected ? Font::Strong : Font::Body);
        at += 42;
    }
    // The accent mark slides from the old page to the new one.
    g.fill({12, ui.ease("nav:mark", chosen_y, 20) + 11, 3, 16}, theme::accent, 1.5f);

    Rect foot{12, height - 66, side - 24, 54};
    bool is_linked = linked();
    if (ui.click("nav:foot", foot)) {
        page = Page::Link;
        ui.again = true;
    }
    g.fill(foot, {1, 1, 1, 0.04f + 0.03f * ui.ease("nav:foot:over", ui.hovered(foot) ? 1.0f : 0.0f, 20)}, 10);
    g.dot(foot.x + 17, foot.y + 27, 4, is_linked ? theme::green : theme::text_faint);
    g.text(is_linked ? L"Linked" : L"Not linked", {foot.x + 32, foot.y + 8, foot.w - 40, 20}, theme::text, Font::Strong);
    g.text(is_linked ? mac_name(link_.sessions.front().fingerprint)
                     : macs_.empty() ? std::wstring(L"No Mac paired") : std::wstring(L"Waiting for your Mac"),
           {foot.x + 32, foot.y + 27, foot.w - 40, 18}, theme::text_dim, Font::Caption);

    // One column up to 960 wide; on a wide screen it sits in the middle of the space.
    const float w = std::min(width - side - 64, 960.0f);
    const float x = side + 32 + std::max(0.0f, (width - side - 64 - w) / 2);
    const wchar_t* title = L"";
    std::wstring subtitle;
    switch (page) {
    case Page::Mixer:
        title = L"Mixer";
        subtitle = is_linked ? L"Mirrored live on " + mac_name(link_.sessions.front().fingerprint) +
                                   L". Changes made on either side show up on both."
                             : std::wstring(L"The volume of every output and app on this PC.");
        break;
    case Page::System:
        title = L"System";
        subtitle = widen(hub_.stats.info().os);
        if (stats_) {
            uint64_t up = stats_->uptime;
            subtitle += fmt(L"  \xB7  up %llu d %llu h", up / 86400, (up % 86400) / 3600);
        }
        break;
    case Page::Link:
        title = L"Link";
        subtitle = L"The private connection between this PC and Halcyon on your Mac.";
        break;
    case Page::Settings: title = L"Settings"; break;
    }
    g.text(title, {x, 22, w, 38}, theme::text, Font::Header);
    if (page == Page::Mixer && is_linked) g.dot(x + 5, 73, 4, theme::green);
    g.text(subtitle, {x + (page == Page::Mixer && is_linked ? 16.0f : 0.0f), 62, w - 16, 22}, theme::text_dim,
           Font::Body);

    Rect view{side, 98, width - side, height - 98};
    const char* scroll_ids[] = {"scroll:mixer", "scroll:system", "scroll:link", "scroll:settings"};
    float offset = ui.begin_scroll(scroll_ids[static_cast<int>(page)], view);
    float top = view.y + 8 - offset + ui.ease("page:rise", 0, 14), y = top;
    switch (page) {
    case Page::Mixer: mixer(ui, x, y, w, false); break;
    case Page::System: system(ui, x, y, w); break;
    case Page::Link: link(ui, x, y, w); break;
    case Page::Settings: settings(ui, x, y, w); break;
    }
    ui.end_scroll(y - top + 16);
}

float Pages::draw_flyout(Ui& ui, float width, float height) {
    Canvas& g = ui.g;
    const float head = 46;
    g.text(L"Mixer", {16, 8, 120, 30}, theme::text, Font::Title);
    // Where the link stands, as a small pill.
    std::wstring status = status_line();
    bool is_linked = linked();
    float pill_w = std::min(width - 150, g.text_width(status, Font::Caption) + 30);
    Rect pill{width - 50 - pill_w, 12, pill_w, 22};
    g.fill(pill, is_linked ? theme::green.alpha(0.14f) : Color{1, 1, 1, 0.06f}, 11);
    g.dot(pill.x + 11, pill.y + 11, 3, is_linked ? theme::green : theme::text_faint);
    g.text(status, {pill.x + 20, pill.y, pill.w - 26, pill.h}, is_linked ? theme::green : theme::text_dim, Font::Caption);
    if (ui.icon_button("fly:open", {width - 42, 7, 32, 32}, L"\xE8A7", theme::text_dim)) wants_main_window = true;
    Rect view{0, head, width, height - head};
    float offset = ui.begin_scroll("scroll:flyout", view);
    float top = view.y - offset, y = top;
    mixer(ui, 10, y, width - 20, true);
    ui.end_scroll(y - top);
    return head + (y - top);
}

}  // namespace hl::ui
