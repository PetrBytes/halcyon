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
struct ID2D1SolidColorBrush;
struct ID2D1LinearGradientBrush;
struct ID2D1Bitmap;
struct ID2D1Bitmap1;
struct ID2D1DeviceContext;
struct IDWriteTextFormat;
struct IDWriteTextLayout;
struct IWICBitmap;
struct IDXGISwapChain1;
struct IDCompositionTarget;
struct IDCompositionVisual;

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

    /// Draws into `window` from now on, through DirectComposition: the window must have been
    /// created with WS_EX_NOREDIRECTIONBITMAP. The graphics device is made the first time
    /// something is drawn, and `release` lets go of it again (it is by far the largest thing
    /// the app holds). `translucent` keeps the alpha of what is drawn, for a window with a
    /// system backdrop behind it.
    void attach_window(HWND window, bool translucent);
    void release();
    bool has_device() const { return target_ != nullptr; }
    /// An off-screen surface, for saving a picture of a page.
    bool attach_bitmap(unsigned width, unsigned height, float scale);
    bool save_png(const std::wstring& path);

    void set_scale(float scale);
    float scale() const { return scale_; }

    /// Starts a frame. In a window this first waits until the display can take one, which is
    /// what paces an animation: a loop of frames runs at the monitor's own rate.
    void begin(Color clear);
    /// Shows the frame. False when nothing was shown (the graphics device was lost, say): draw
    /// again and a new device is made. A `calm` frame is one of a slow animation (level meters
    /// with nothing else moving): it stays up for a few refreshes of a fast display, so that
    /// about sixty a second are drawn instead of hundreds.
    bool end(bool calm = false);

    void fill(const Rect& r, Color c, float radius = 0);
    /// Filled with a colour that changes from the left edge to the right one (or top to bottom).
    void gradient(const Rect& r, Color from, Color to, float radius = 0, bool downwards = false,
                  float opacity = 1);
    void stroke(const Rect& r, Color c, float radius = 0, float width = 1);
    void line(float x1, float y1, float x2, float y2, Color c, float width = 1);
    void dot(float cx, float cy, float radius, Color c);
    void ring(float cx, float cy, float radius, Color c, float width = 1);
    /// Single line, vertically centred and cut with an ellipsis; or wrapped from the top.
    void text(std::wstring_view s, const Rect& r, Color c, Font font = Font::Body, Align align = Align::Left,
              bool wrap = false);
    float text_width(std::wstring_view s, Font font);
    float text_height(std::wstring_view s, Font font, float width);
    void image(const std::shared_ptr<const Bytes>& png, const Rect& r, float opacity = 1);
    /// A filled line chart of `count` values between 0 and `top`, oldest first. Values before `first`
    /// have not been measured yet and are left out.
    void chart(const Rect& r, const float* values, int count, float top, Color c, int first = 0);
    void clip(const Rect& r);
    void unclip();

private:
    struct Image;
    IDWriteTextFormat* format(Font font, Align align, bool wrap);
    void drop_device();
    bool create_device();
    bool bind_back_buffer();
    bool create_brush();
    IDWriteTextLayout* layout(std::wstring_view s, Font font, Align align, bool wrap, float width, float height);

    HWND window_ = nullptr;
    ID2D1RenderTarget* target_ = nullptr;
    ID2D1SolidColorBrush* brush_ = nullptr;
    std::unordered_map<uint64_t, ID2D1LinearGradientBrush*> gradients_;
    bool translucent_ = false, holding_ = false;
    uint64_t generation_ = 0;  // of the shared device this canvas was made with
    IDXGISwapChain1* chain_ = nullptr;
    ID2D1DeviceContext* context_ = nullptr;
    ID2D1Bitmap1* back_ = nullptr;
    IDCompositionTarget* comp_target_ = nullptr;
    IDCompositionVisual* visual_ = nullptr;
    unsigned width_px_ = 0, height_px_ = 0;  // of the swap chain
    HANDLE ready_ = nullptr;                 // signalled when the display can take another frame
    int calm_interval();
    double rate_at_ = -10;  // when the display's rate was last asked for
    int calm_ = 1;          // refreshes that a calm frame stays up
    struct Layout;
    std::unordered_map<uint64_t, Layout> layouts_;
    std::unordered_map<uint64_t, float> widths_;
    IWICBitmap* surface_ = nullptr;
    float scale_ = 1;
    IDWriteTextFormat* formats_[static_cast<int>(Font::Count)][3][2] = {};
    std::unordered_map<const Bytes*, Image> images_;
};

}  // namespace hl::ui
