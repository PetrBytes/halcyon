// Drawing: a thin layer over Direct2D and DirectWrite. Everything is measured in
// device-independent pixels; the canvas applies the monitor's scale.
#pragma once

#include <windows.h>

#include <memory>
#include <string>
#include <string_view>
#include <unordered_map>

#include "../core/bytes.h"

struct ID2D1RenderTarget;
struct ID2D1HwndRenderTarget;
struct ID2D1SolidColorBrush;
struct ID2D1Bitmap;
struct IDWriteTextFormat;
struct IWICBitmap;

namespace hl::ui {

struct Color {
    float r = 0, g = 0, b = 0, a = 1;
    constexpr Color alpha(float factor) const { return {r, g, b, a * factor}; }
};

struct Rect {
    float x = 0, y = 0, w = 0, h = 0;
    constexpr float right() const { return x + w; }
    constexpr float bottom() const { return y + h; }
    constexpr bool contains(float px, float py) const { return px >= x && px < x + w && py >= y && py < y + h; }
    constexpr Rect inset(float dx, float dy) const { return {x + dx, y + dy, w - 2 * dx, h - 2 * dy}; }
};

enum class Font { Small, Caption, Body, Strong, Title, Header, Number, Digits, Icon, IconSmall, IconLarge, Count };
enum class Align { Left, Center, Right };

class Canvas {
public:
    Canvas();
    ~Canvas();
    Canvas(const Canvas&) = delete;
    Canvas& operator=(const Canvas&) = delete;

    bool attach_window(HWND window);
    /// An off-screen surface, for saving a picture of a page.
    bool attach_bitmap(unsigned width, unsigned height, float scale);
    bool save_png(const std::wstring& path);

    void resize(unsigned width_px, unsigned height_px);
    void set_scale(float scale);
    float scale() const { return scale_; }

    void begin(Color clear);
    /// False when the graphics device was lost; attach again and redraw.
    bool end();

    void fill(const Rect& r, Color c, float radius = 0);
    void stroke(const Rect& r, Color c, float radius = 0, float width = 1);
    void line(float x1, float y1, float x2, float y2, Color c, float width = 1);
    void dot(float cx, float cy, float radius, Color c);
    /// Single line, vertically centred and cut with an ellipsis; or wrapped from the top.
    void text(std::wstring_view s, const Rect& r, Color c, Font font = Font::Body, Align align = Align::Left,
              bool wrap = false);
    float text_width(std::wstring_view s, Font font);
    float text_height(std::wstring_view s, Font font, float width);
    void image(const std::shared_ptr<const Bytes>& png, const Rect& r, float opacity = 1);
    /// A filled line chart of `count` values between 0 and `top`, oldest first.
    void chart(const Rect& r, const float* values, int count, float top, Color c);
    void clip(const Rect& r);
    void unclip();

private:
    struct Image;
    IDWriteTextFormat* format(Font font, Align align, bool wrap);
    void drop_device();
    bool create_brush();

    HWND window_ = nullptr;
    ID2D1RenderTarget* target_ = nullptr;
    ID2D1HwndRenderTarget* window_target_ = nullptr;
    ID2D1SolidColorBrush* brush_ = nullptr;
    IWICBitmap* surface_ = nullptr;
    float scale_ = 1;
    IDWriteTextFormat* formats_[static_cast<int>(Font::Count)][3][2] = {};
    std::unordered_map<const Bytes*, Image> images_;
};

}  // namespace hl::ui
