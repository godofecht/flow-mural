/* mural_yup.h: a Mural sketch as a YUP component and as a YUI model.
 *
 * Build the sketch with `mural embed rings.flow rings.dylib`. Then, with a YUI document:
 *
 *     auto rings = std::make_shared<mural::Sketch>();
 *     rings->load (yup::File ("/path/rings.dylib"));
 *     mural::addSketch (view.getDocument(), "Rings", rings);
 *
 * and in the .yui file:
 *
 *     Component { custom: Rings; flexGrow: 1; }
 *     Slider { value <=> rings.Speed; minimum: 0; maximum: 4; }
 *
 * The component draws the sketch at the frame rate of the timer and sends it the pointer. Each
 * named control of the sketch is a number in the model, under the name of the sketch with a
 * small first letter. A space in a control name becomes an underscore.
 *
 * This file is the whole bridge. Include it in one or more files of a target that links YUP.
 */
#pragma once

#include <yup_gui/yup_gui.h>
#include <yup_gui_markup/yup_gui_markup.h>

#include <cstdint>
#include <cstring>
#include <memory>
#include <vector>

namespace mural
{

//==============================================================================
/** One loaded sketch: the library, the picture and the controls. */
class Sketch final : public yup::BindingProvider
{
public:
    Sketch() = default;

    ~Sketch() override
    {
        close();
    }

    /** Loads the library and draws frame zero, which makes the controls known. */
    bool load (const yup::File& file, int width = 320, int height = 200, double scale = 1.0)
    {
        close();

        if (! library.open (file.getFullPathName()))
            return false;

        create = fn<CreateFn> ("mural_create");
        destroy = fn<DestroyFn> ("mural_destroy");
        resizeFn = fn<ResizeFn> ("mural_resize");
        frameFn = fn<FrameFn> ("mural_frame");
        pixelWidth = fn<IntFn> ("mural_pixel_width");
        pixelHeight = fn<IntFn> ("mural_pixel_height");
        pointerFn = fn<PointerFn> ("mural_pointer");
        wheelFn = fn<WheelFn> ("mural_wheel");
        paramCount = fn<IntFn> ("mural_param_count");
        paramName = fn<NameFn> ("mural_param_name");
        paramGet = fn<ValueFn> ("mural_param_get");
        paramSet = fn<SetFn> ("mural_param_set");
        soundFn = fn<SoundFn> ("mural_sound");
        samplesFn = fn<SamplesFn> ("mural_samples");

        if (! (create && destroy && resizeFn && frameFn && pixelWidth && pixelHeight && pointerFn
               && wheelFn && paramCount && paramName && paramGet && paramSet && soundFn))
        {
            library.close();
            return false;
        }

        handle = create (width, height, scale);
        frame (0.0);
        readControls();
        return true;
    }

    bool isLoaded() const noexcept { return handle != nullptr; }

    void close()
    {
        if (handle != nullptr && destroy != nullptr)
            destroy (handle);

        handle = nullptr;
        controls.clear();
        library.close();
    }

    //==============================================================================
    /** Gives the sketch a new size in points and pixels for each point. */
    void resize (int width, int height, double scale)
    {
        if (handle != nullptr && width > 0 && height > 0)
            resizeFn (handle, width, height, scale);
    }

    /** Draws the frame at a time in seconds. The picture is premultiplied RGBA. */
    const std::uint8_t* frame (double seconds)
    {
        return handle != nullptr ? frameFn (handle, seconds) : nullptr;
    }

    int getPixelWidth() const { return handle != nullptr ? pixelWidth (handle) : 0; }

    int getPixelHeight() const { return handle != nullptr ? pixelHeight (handle) : 0; }

    void setPointer (double x, double y, bool down)
    {
        if (handle != nullptr)
            pointerFn (handle, x, y, down ? 1 : 0);
    }

    void addWheel (double amount)
    {
        if (handle != nullptr)
            wheelFn (handle, amount);
    }

    /** Sound for the sketch: spectrum levels from 0 to 1 and waveform values from -1 to 1. */
    void setSound (const float* spectrum, int bins, const float* wave, int samples, double loudness)
    {
        if (handle != nullptr)
            soundFn (handle, spectrum, bins, wave, samples, loudness);
    }

    /** Raw audio for the sketch, one channel. The sketch gets a waveform, a spectrum and a loudness. */
    void feed (const float* samples, int count, double sampleRate)
    {
        if (handle != nullptr && samplesFn != nullptr)
            samplesFn (handle, samples, count, sampleRate);
    }

    /** Draws the frame into an image that YUP can paint. */
    yup::Image render (double seconds)
    {
        const auto* source = frame (seconds);
        const int w = getPixelWidth();
        const int h = getPixelHeight();

        if (source == nullptr || w <= 0 || h <= 0)
            return {};

        yup::Image image (w, h, yup::PixelFormat::RGBA);
        auto target = image.getPixelData().getRawData();
        const auto count = static_cast<size_t> (w) * static_cast<size_t> (h);

        // A YUP image holds colour that is not premultiplied.
        for (size_t i = 0; i < count; ++i)
        {
            const auto* in = source + i * 4;
            auto* out = target.data() + i * 4;
            const unsigned alpha = in[3];

            if (alpha == 255 || alpha == 0)
            {
                std::memcpy (out, in, 4);
            }
            else
            {
                out[0] = static_cast<std::uint8_t> ((in[0] * 255u + alpha / 2u) / alpha);
                out[1] = static_cast<std::uint8_t> ((in[1] * 255u + alpha / 2u) / alpha);
                out[2] = static_cast<std::uint8_t> ((in[2] * 255u + alpha / 2u) / alpha);
                out[3] = in[3];
            }
        }

        return image;
    }

    //==============================================================================
    /** Reads the controls again. Call it when a sketch adds controls after frame zero. */
    void readControls()
    {
        controls.clear();

        if (handle == nullptr)
            return;

        const int count = paramCount (handle);

        for (int i = 0; i < count; ++i)
        {
            yup::String name (paramName (handle, i));
            controls.push_back ({ yup::Identifier (name.replaceCharacter (' ', '_')), name, i });
        }
    }

    std::vector<Property> getProperties() const override
    {
        std::vector<Property> result;

        for (const auto& control : controls)
            result.push_back ({ control.id, yup::ComponentProperty::Type::number, yup::ComponentProperty::Type::any });

        return result;
    }

    yup::var getValue (const yup::Identifier& name) const override
    {
        if (const auto* control = find (name))
            return paramGet (handle, control->index);

        return {};
    }

    void setValue (const yup::Identifier& name, const yup::var& value) override
    {
        const auto* control = find (name);

        if (control == nullptr)
            return;

        const double before = paramGet (handle, control->index);
        paramSet (handle, control->name.toRawUTF8(), static_cast<double> (value));

        if (paramGet (handle, control->index) != before)
            notifyValueChanged (name);
    }

private:
    struct Control
    {
        yup::Identifier id;
        yup::String name;
        int index = 0;
    };

    using CreateFn = void* (*) (std::int32_t, std::int32_t, double);
    using DestroyFn = void (*) (void*);
    using ResizeFn = void (*) (void*, std::int32_t, std::int32_t, double);
    using FrameFn = const std::uint8_t* (*) (void*, double);
    using IntFn = std::int32_t (*) (void*);
    using PointerFn = void (*) (void*, double, double, std::int32_t);
    using WheelFn = void (*) (void*, double);
    using NameFn = const char* (*) (void*, std::int32_t);
    using ValueFn = double (*) (void*, std::int32_t);
    using SetFn = std::int32_t (*) (void*, const char*, double);
    using SoundFn = void (*) (void*, const float*, std::int32_t, const float*, std::int32_t, double);
    using SamplesFn = void (*) (void*, const float*, std::int32_t, double);

    template <class Fn>
    Fn fn (const char* name)
    {
        return reinterpret_cast<Fn> (library.getFunction (name));
    }

    const Control* find (const yup::Identifier& name) const
    {
        if (handle == nullptr)
            return nullptr;

        for (const auto& control : controls)
            if (control.id == name)
                return &control;

        return nullptr;
    }

    yup::DynamicLibrary library;
    void* handle = nullptr;
    std::vector<Control> controls;

    CreateFn create = nullptr;
    DestroyFn destroy = nullptr;
    ResizeFn resizeFn = nullptr;
    FrameFn frameFn = nullptr;
    IntFn pixelWidth = nullptr;
    IntFn pixelHeight = nullptr;
    PointerFn pointerFn = nullptr;
    WheelFn wheelFn = nullptr;
    IntFn paramCount = nullptr;
    NameFn paramName = nullptr;
    ValueFn paramGet = nullptr;
    SetFn paramSet = nullptr;
    SoundFn soundFn = nullptr;
    SamplesFn samplesFn = nullptr;

    YUP_DECLARE_NON_COPYABLE_WITH_LEAK_DETECTOR (Sketch)
};

//==============================================================================
/** Shows a sketch and sends it the pointer. */
class SketchComponent final : public yup::Component,
                              private yup::Timer
{
public:
    explicit SketchComponent (std::shared_ptr<Sketch> sketchToShow, int framesPerSecond = 60)
        : sketch (std::move (sketchToShow))
        , startMs (yup::Time::getMillisecondCounterHiRes())
    {
        startTimerHz (framesPerSecond);
    }

    ~SketchComponent() override
    {
        stopTimer();
    }

    /** Draws the next frame now. The timer calls this. */
    void advance()
    {
        if (sketch == nullptr || ! sketch->isLoaded())
            return;

        const auto bounds = getLocalBounds();
        const int w = static_cast<int> (bounds.getWidth());
        const int h = static_cast<int> (bounds.getHeight());
        const double scale = yup::jmax (1.0, static_cast<double> (getScaleDpi()));

        if (w <= 0 || h <= 0)
            return;

        if (w != lastWidth || h != lastHeight || scale != lastScale)
        {
            sketch->resize (w, h, scale);
            lastWidth = w;
            lastHeight = h;
            lastScale = scale;
        }

        image = sketch->render ((yup::Time::getMillisecondCounterHiRes() - startMs) / 1000.0);
        repaint();
    }

    const yup::Image& getImage() const noexcept { return image; }

    void paint (yup::Graphics& g) override
    {
        if (image.isValid())
            g.drawImage (image, getLocalBounds());
    }

    void mouseMove (const yup::MouseEvent& event) override { point (event, false); }

    void mouseDown (const yup::MouseEvent& event) override { point (event, true); }

    void mouseDrag (const yup::MouseEvent& event) override { point (event, true); }

    void mouseUp (const yup::MouseEvent& event) override { point (event, false); }

    bool mouseWheel (const yup::MouseEvent&, const yup::MouseWheelData& wheel) override
    {
        if (sketch != nullptr)
            sketch->addWheel (wheel.getDeltaY() * 10.0);

        return true;
    }

private:
    void timerCallback() override { advance(); }

    void point (const yup::MouseEvent& event, bool down)
    {
        if (sketch != nullptr)
            sketch->setPointer (event.getPosition().getX(), event.getPosition().getY(), down);
    }

    std::shared_ptr<Sketch> sketch;
    yup::Image image;
    double startMs = 0.0;
    int lastWidth = 0;
    int lastHeight = 0;
    double lastScale = 0.0;

    YUP_DECLARE_NON_COPYABLE_WITH_LEAK_DETECTOR (SketchComponent)
};

//==============================================================================
/** Makes a sketch available to a YUI document as `custom: Name` and as the model `name`. */
inline void addSketch (yup::YuiDocument& document, const yup::String& name, std::shared_ptr<Sketch> sketch)
{
    const auto model = name.substring (0, 1).toLowerCase() + name.substring (1);

    document.setModel (model, *sketch);
    document.setFactory (name, [sketch]
    {
        return std::make_unique<SketchComponent> (sketch);
    });
}

} // namespace mural
