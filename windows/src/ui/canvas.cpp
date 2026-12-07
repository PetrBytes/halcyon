#include "canvas.h"

#include <objbase.h>

#include <d2d1.h>
#include <d2d1helper.h>
#include <dwrite.h>
#include <wincodec.h>

#include <algorithm>

#include "../win/util.h"

namespace hl::ui {

namespace {

const GUID kWicFactory = {0xcacaf262, 0x9370, 0x4615, {0xa1, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a}};
const GUID kPngContainer = {0x1b7cfaf4, 0x713f, 0x473c, {0xbb, 0xcd, 0x61, 0x37, 0x42, 0x5f, 0xae, 0xaf}};
const GUID kPbgra32 = {0x6fddc324, 0x4e03, 0x4bfe, {0xb1, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x10}};

struct Shared {
    ID2D1Factory* d2d = nullptr;
    IDWriteFactory* dwrite = nullptr;
    IWICImagingFactory* wic = nullptr;
    std::wstring text_family = L"Segoe UI", display_family = L"Segoe UI", icon_family = L"Segoe MDL2 Assets";

    Shared() {
        D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, __uuidof(ID2D1Factory), nullptr,
                          reinterpret_cast<void**>(&d2d));
        DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                            reinterpret_cast<IUnknown**>(&dwrite));
        CoCreateInstance(kWicFactory, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IWICImagingFactory),
                         reinterpret_cast<void**>(&wic));
        // Windows 11 has the newer text and icon fonts; Windows 10 falls back to the older ones.
        if (has_family(L"Segoe UI Variable Text")) text_family = L"Segoe UI Variable Text";
        if (has_family(L"Segoe UI Variable Display")) display_family = L"Segoe UI Variable Display";
        if (has_family(L"Segoe Fluent Icons")) icon_family = L"Segoe Fluent Icons";
    }

    bool has_family(const wchar_t* name) {
        if (!dwrite) return false;
        Com<IDWriteFontCollection> fonts;
        UINT32 index = 0;
        BOOL exists = FALSE;
        return SUCCEEDED(dwrite->GetSystemFontCollection(fonts.put(), FALSE)) &&
               SUCCEEDED(fonts->FindFamilyName(name, &index, &exists)) && exists;
    }
};

Shared& shared() {
    static Shared instance;
    return instance;
}

D2D1_COLOR_F color(Color c) { return {c.r, c.g, c.b, c.a}; }
D2D1_RECT_F rect(const Rect& r) { return {r.x, r.y, r.x + r.w, r.y + r.h}; }

struct FontSpec {
    int family;  // 0 text, 1 display, 2 icons
    float size;
    DWRITE_FONT_WEIGHT weight;
};

FontSpec spec(Font font) {
    switch (font) {
    case Font::Small: return {0, 11, DWRITE_FONT_WEIGHT_NORMAL};
    case Font::Caption: return {0, 12, DWRITE_FONT_WEIGHT_NORMAL};
    case Font::Body: return {0, 14, DWRITE_FONT_WEIGHT_NORMAL};
    case Font::Strong: return {0, 14, DWRITE_FONT_WEIGHT_SEMI_BOLD};
    case Font::Title: return {1, 17, DWRITE_FONT_WEIGHT_SEMI_BOLD};
    case Font::Header: return {1, 26, DWRITE_FONT_WEIGHT_SEMI_BOLD};
    case Font::Number: return {1, 30, DWRITE_FONT_WEIGHT_SEMI_BOLD};
    case Font::Digits: return {1, 26, DWRITE_FONT_WEIGHT_SEMI_BOLD};
    case Font::Icon: return {2, 16, DWRITE_FONT_WEIGHT_NORMAL};
    case Font::IconSmall: return {2, 12, DWRITE_FONT_WEIGHT_NORMAL};
    case Font::IconLarge: return {2, 20, DWRITE_FONT_WEIGHT_NORMAL};
    default: return {0, 14, DWRITE_FONT_WEIGHT_NORMAL};
    }
}

}  // namespace

struct Canvas::Image {
    std::shared_ptr<const Bytes> source;  // keeps the key's address from being reused
    ID2D1Bitmap* bitmap = nullptr;
};

Canvas::Canvas() { shared(); }

Canvas::~Canvas() {
    drop_device();
    for (auto& by_align : formats_) {
        for (auto& by_wrap : by_align) {
            for (IDWriteTextFormat* f : by_wrap) {
                if (f) f->Release();
            }
        }
    }
}

void Canvas::drop_device() {
    for (auto& [key, image] : images_) {
        if (image.bitmap) image.bitmap->Release();
    }
    images_.clear();
    for (auto& [key, brush] : gradients_) brush->Release();
    gradients_.clear();
    if (brush_) brush_->Release();
    if (target_) target_->Release();
    if (surface_) surface_->Release();
    brush_ = nullptr;
    target_ = nullptr;
    window_target_ = nullptr;
    surface_ = nullptr;
}

bool Canvas::create_brush() {
    D2D1_COLOR_F white = {1, 1, 1, 1};
    if (FAILED(target_->CreateSolidColorBrush(&white, nullptr, &brush_))) return false;
    target_->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    target_->SetDpi(96 * scale_, 96 * scale_);
    return true;
}

void Canvas::attach_window(HWND window, bool translucent) {
    drop_device();
    window_ = window;
    translucent_ = translucent;
}

void Canvas::release() { drop_device(); }

bool Canvas::create_device() {
    if (!window_ || !shared().d2d) return false;
    RECT client{};
    GetClientRect(window_, &client);
    D2D1_RENDER_TARGET_PROPERTIES properties = D2D1::RenderTargetProperties(
        D2D1_RENDER_TARGET_TYPE_DEFAULT,
        D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,
                          translucent_ ? D2D1_ALPHA_MODE_PREMULTIPLIED : D2D1_ALPHA_MODE_IGNORE));
    D2D1_HWND_RENDER_TARGET_PROPERTIES for_window = D2D1::HwndRenderTargetProperties(
        window_, D2D1::SizeU(static_cast<UINT32>(std::max<LONG>(1, client.right)),
                             static_cast<UINT32>(std::max<LONG>(1, client.bottom))));
    if (FAILED(shared().d2d->CreateHwndRenderTarget(&properties, &for_window, &window_target_))) return false;
    target_ = window_target_;
    return create_brush();
}

bool Canvas::attach_bitmap(unsigned width, unsigned height, float scale) {
    drop_device();
    window_ = nullptr;
    scale_ = scale;
    if (!shared().d2d || !shared().wic) return false;
    if (FAILED(shared().wic->CreateBitmap(width, height, kPbgra32, WICBitmapCacheOnLoad, &surface_))) return false;
    D2D1_RENDER_TARGET_PROPERTIES properties = D2D1::RenderTargetProperties(
        D2D1_RENDER_TARGET_TYPE_SOFTWARE, D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED));
    if (FAILED(shared().d2d->CreateWicBitmapRenderTarget(surface_, &properties, &target_))) return false;
    return create_brush();
}

bool Canvas::save_png(const std::wstring& path) {
    if (!surface_ || !shared().wic) return false;
    Com<IWICStream> stream;
    Com<IWICBitmapEncoder> encoder;
    Com<IWICBitmapFrameEncode> frame;
    UINT width = 0, height = 0;
    WICPixelFormatGUID format = kPbgra32;
    return SUCCEEDED(shared().wic->CreateStream(stream.put())) &&
           SUCCEEDED(stream->InitializeFromFilename(path.c_str(), GENERIC_WRITE)) &&
           SUCCEEDED(shared().wic->CreateEncoder(kPngContainer, nullptr, encoder.put())) &&
           SUCCEEDED(encoder->Initialize(stream.get(), WICBitmapEncoderNoCache)) &&
           SUCCEEDED(encoder->CreateNewFrame(frame.put(), nullptr)) && SUCCEEDED(frame->Initialize(nullptr)) &&
           SUCCEEDED(surface_->GetSize(&width, &height)) && SUCCEEDED(frame->SetSize(width, height)) &&
           SUCCEEDED(frame->SetPixelFormat(&format)) && SUCCEEDED(frame->WriteSource(surface_, nullptr)) &&
           SUCCEEDED(frame->Commit()) && SUCCEEDED(encoder->Commit());
}

void Canvas::resize(unsigned width_px, unsigned height_px) {
    if (!window_target_) return;
    D2D1_SIZE_U size = {std::max(1u, width_px), std::max(1u, height_px)};
    window_target_->Resize(&size);
}

void Canvas::set_scale(float scale) {
    scale_ = scale;
    if (target_) target_->SetDpi(96 * scale, 96 * scale);
}

void Canvas::begin(Color clear) {
    if (!target_ && window_ && !create_device()) drop_device();
    if (!target_) return;
    target_->BeginDraw();
    D2D1_MATRIX_3X2_F identity = D2D1::Matrix3x2F::Identity();
    target_->SetTransform(&identity);
    D2D1_COLOR_F c = color(clear);
    target_->Clear(&c);
}

bool Canvas::end() {
    if (!target_) return false;
    HRESULT result = target_->EndDraw(nullptr, nullptr);
    if (result == static_cast<HRESULT>(D2DERR_RECREATE_TARGET)) {
        drop_device();
        return false;
    }
    return SUCCEEDED(result);
}

void Canvas::fill(const Rect& r, Color c, float radius) {
    if (!target_ || r.w <= 0 || r.h <= 0 || c.a <= 0) return;
    D2D1_COLOR_F d = color(c);
    brush_->SetColor(&d);
    if (radius > 0) {
        float rr = std::min({radius, r.w / 2, r.h / 2});
        D2D1_ROUNDED_RECT rounded = {rect(r), rr, rr};
        target_->FillRoundedRectangle(&rounded, brush_);
    } else {
        D2D1_RECT_F plain = rect(r);
        target_->FillRectangle(&plain, brush_);
    }
}

void Canvas::gradient(const Rect& r, Color from, Color to, float radius, bool downwards) {
    if (!target_ || r.w <= 0 || r.h <= 0) return;
    auto pack = [](Color c) {
        auto part = [](float v) { return static_cast<uint64_t>(std::clamp(v, 0.0f, 1.0f) * 255.0f + 0.5f); };
        return part(c.r) << 24 | part(c.g) << 16 | part(c.b) << 8 | part(c.a);
    };
    uint64_t key = pack(from) << 32 | pack(to);
    auto found = gradients_.find(key);
    if (found == gradients_.end()) {
        D2D1_GRADIENT_STOP stops[2] = {{0, color(from)}, {1, color(to)}};
        D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES ends = {D2D1::Point2F(0, 0), D2D1::Point2F(1, 0)};
        Com<ID2D1GradientStopCollection> collection;
        ID2D1LinearGradientBrush* made = nullptr;
        if (gradients_.size() > 64 ||
            FAILED(target_->CreateGradientStopCollection(stops, 2, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP,
                                                         collection.put())) ||
            FAILED(target_->CreateLinearGradientBrush(&ends, nullptr, collection.get(), &made))) {
            fill(r, to, radius);
            return;
        }
        found = gradients_.emplace(key, made).first;
    }
    ID2D1LinearGradientBrush* brush = found->second;
    brush->SetStartPoint(D2D1::Point2F(r.x, r.y));
    brush->SetEndPoint(downwards ? D2D1::Point2F(r.x, r.y + r.h) : D2D1::Point2F(r.x + r.w, r.y));
    if (radius > 0) {
        float rr = std::min({radius, r.w / 2, r.h / 2});
        D2D1_ROUNDED_RECT rounded = {rect(r), rr, rr};
        target_->FillRoundedRectangle(&rounded, brush);
    } else {
        D2D1_RECT_F plain = rect(r);
        target_->FillRectangle(&plain, brush);
    }
}

void Canvas::stroke(const Rect& r, Color c, float radius, float width) {
    if (!target_ || r.w <= 0 || r.h <= 0 || c.a <= 0) return;
    D2D1_COLOR_F d = color(c);
    brush_->SetColor(&d);
    // Half a pixel in, so a 1px line lands on whole pixels.
    Rect in = r.inset(width / 2, width / 2);
    if (radius > 0) {
        float rr = std::min({radius, in.w / 2, in.h / 2});
        D2D1_ROUNDED_RECT rounded = {rect(in), rr, rr};
        target_->DrawRoundedRectangle(&rounded, brush_, width, nullptr);
    } else {
        D2D1_RECT_F plain = rect(in);
        target_->DrawRectangle(&plain, brush_, width, nullptr);
    }
}

void Canvas::line(float x1, float y1, float x2, float y2, Color c, float width) {
    if (!target_) return;
    D2D1_COLOR_F d = color(c);
    brush_->SetColor(&d);
    target_->DrawLine(D2D1::Point2F(x1, y1), D2D1::Point2F(x2, y2), brush_, width, nullptr);
}

void Canvas::dot(float cx, float cy, float radius, Color c) {
    if (!target_) return;
    D2D1_COLOR_F d = color(c);
    brush_->SetColor(&d);
    D2D1_ELLIPSE ellipse = {D2D1::Point2F(cx, cy), radius, radius};
    target_->FillEllipse(&ellipse, brush_);
}

void Canvas::ring(float cx, float cy, float radius, Color c, float width) {
    if (!target_) return;
    D2D1_COLOR_F d = color(c);
    brush_->SetColor(&d);
    D2D1_ELLIPSE ellipse = {D2D1::Point2F(cx, cy), radius, radius};
    target_->DrawEllipse(&ellipse, brush_, width, nullptr);
}

IDWriteTextFormat* Canvas::format(Font font, Align align, bool wrap) {
    IDWriteTextFormat*& slot = formats_[static_cast<int>(font)][static_cast<int>(align)][wrap ? 1 : 0];
    if (slot || !shared().dwrite) return slot;
    FontSpec s = spec(font);
    const std::wstring& family =
        s.family == 2 ? shared().icon_family : s.family == 1 ? shared().display_family : shared().text_family;
    if (FAILED(shared().dwrite->CreateTextFormat(family.c_str(), nullptr, s.weight, DWRITE_FONT_STYLE_NORMAL,
                                                 DWRITE_FONT_STRETCH_NORMAL, s.size, L"", &slot)))
        return nullptr;
    slot->SetTextAlignment(align == Align::Center  ? DWRITE_TEXT_ALIGNMENT_CENTER
                           : align == Align::Right ? DWRITE_TEXT_ALIGNMENT_TRAILING
                                                   : DWRITE_TEXT_ALIGNMENT_LEADING);
    if (wrap) {
        slot->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_NEAR);
        slot->SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP);
    } else {
        slot->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        slot->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        if (s.family != 2) {
            DWRITE_TRIMMING trimming = {DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0};
            Com<IDWriteInlineObject> ellipsis;
            shared().dwrite->CreateEllipsisTrimmingSign(slot, ellipsis.put());
            slot->SetTrimming(&trimming, ellipsis.get());
        }
    }
    return slot;
}

void Canvas::text(std::wstring_view s, const Rect& r, Color c, Font font, Align align, bool wrap) {
    if (!target_ || s.empty() || r.w <= 0 || c.a <= 0) return;
    IDWriteTextFormat* f = format(font, align, wrap);
    if (!f) return;
    D2D1_COLOR_F d = color(c);
    brush_->SetColor(&d);
    D2D1_RECT_F box = rect(r);
    target_->DrawText(s.data(), static_cast<UINT32>(s.size()), f, &box, brush_, D2D1_DRAW_TEXT_OPTIONS_NONE,
                      DWRITE_MEASURING_MODE_NATURAL);
}

float Canvas::text_width(std::wstring_view s, Font font) {
    IDWriteTextFormat* f = format(font, Align::Left, false);
    if (!f || s.empty()) return 0;
    Com<IDWriteTextLayout> layout;
    DWRITE_TEXT_METRICS metrics{};
    if (FAILED(shared().dwrite->CreateTextLayout(s.data(), static_cast<UINT32>(s.size()), f, 10000, 100,
                                                 layout.put())) ||
        FAILED(layout->GetMetrics(&metrics)))
        return 0;
    return metrics.widthIncludingTrailingWhitespace;
}

float Canvas::text_height(std::wstring_view s, Font font, float width) {
    IDWriteTextFormat* f = format(font, Align::Left, true);
    if (!f || s.empty()) return 0;
    Com<IDWriteTextLayout> layout;
    DWRITE_TEXT_METRICS metrics{};
    if (FAILED(shared().dwrite->CreateTextLayout(s.data(), static_cast<UINT32>(s.size()), f, std::max(1.0f, width),
                                                 10000, layout.put())) ||
        FAILED(layout->GetMetrics(&metrics)))
        return 0;
    return metrics.height;
}

void Canvas::image(const std::shared_ptr<const Bytes>& png, const Rect& r, float opacity) {
    if (!target_ || !png || png->empty() || !shared().wic) return;
    auto found = images_.find(png.get());
    if (found == images_.end()) {
        if (images_.size() > 256) {
            for (auto& [key, image] : images_) {
                if (image.bitmap) image.bitmap->Release();
            }
            images_.clear();
        }
        Image image;
        image.source = png;
        Com<IWICStream> stream;
        Com<IWICBitmapDecoder> decoder;
        Com<IWICBitmapFrameDecode> frame;
        Com<IWICFormatConverter> converter;
        if (SUCCEEDED(shared().wic->CreateStream(stream.put())) &&
            SUCCEEDED(stream->InitializeFromMemory(const_cast<BYTE*>(png->data()), static_cast<DWORD>(png->size()))) &&
            SUCCEEDED(shared().wic->CreateDecoderFromStream(stream.get(), nullptr, WICDecodeMetadataCacheOnLoad,
                                                            decoder.put())) &&
            SUCCEEDED(decoder->GetFrame(0, frame.put())) &&
            SUCCEEDED(shared().wic->CreateFormatConverter(converter.put())) &&
            SUCCEEDED(converter->Initialize(frame.get(), kPbgra32, WICBitmapDitherTypeNone, nullptr, 0,
                                            WICBitmapPaletteTypeMedianCut))) {
            target_->CreateBitmapFromWicBitmap(converter.get(), nullptr, &image.bitmap);
        }
        found = images_.emplace(png.get(), image).first;
    }
    if (!found->second.bitmap) return;
    D2D1_RECT_F box = rect(r);
    target_->DrawBitmap(found->second.bitmap, &box, opacity, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, nullptr);
}

void Canvas::chart(const Rect& r, const float* values, int count, float top, Color c, int first) {
    first = std::clamp(first, 0, count);
    if (!target_ || count - first < 2 || top <= 0 || r.w <= 0 || r.h <= 0) return;
    Com<ID2D1PathGeometry> area, outline;
    Com<ID2D1GeometrySink> area_sink, line_sink;
    if (FAILED(shared().d2d->CreatePathGeometry(area.put())) || FAILED(area->Open(area_sink.put())) ||
        FAILED(shared().d2d->CreatePathGeometry(outline.put())) || FAILED(outline->Open(line_sink.put())))
        return;
    auto point = [&](int i) {
        float x = r.x + r.w * static_cast<float>(i) / static_cast<float>(count - 1);
        float v = std::clamp(values[i] / top, 0.0f, 1.0f);
        return D2D1::Point2F(x, r.y + (r.h - 1) * (1 - v));
    };
    area_sink->BeginFigure(D2D1::Point2F(point(first).x, r.y + r.h), D2D1_FIGURE_BEGIN_FILLED);
    line_sink->BeginFigure(point(first), D2D1_FIGURE_BEGIN_HOLLOW);
    for (int i = first; i < count; i++) {
        area_sink->AddLine(point(i));
        if (i > first) line_sink->AddLine(point(i));
    }
    area_sink->AddLine(D2D1::Point2F(r.x + r.w, r.y + r.h));
    area_sink->EndFigure(D2D1_FIGURE_END_CLOSED);
    line_sink->EndFigure(D2D1_FIGURE_END_OPEN);
    area_sink->Close();
    line_sink->Close();
    D2D1_COLOR_F soft = color(c.alpha(0.16f)), solid = color(c);
    brush_->SetColor(&soft);
    target_->FillGeometry(area.get(), brush_, nullptr);
    brush_->SetColor(&solid);
    target_->DrawGeometry(outline.get(), brush_, 1.5f, nullptr);
}

void Canvas::clip(const Rect& r) {
    if (!target_) return;
    D2D1_RECT_F box = rect(r);
    target_->PushAxisAlignedClip(&box, D2D1_ANTIALIAS_MODE_ALIASED);
}

void Canvas::unclip() {
    if (target_) target_->PopAxisAlignedClip();
}

}  // namespace hl::ui
