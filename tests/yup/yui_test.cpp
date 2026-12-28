/* Loads a YUI document that holds a sketch, and checks the component and the model.
 * Usage: yui_test rings.dylib */
#include "../../native/yup/mural_yup.h"

#include <yup_gui_widgets/yup_gui_widgets.h>

#include <cstdio>

static int failures = 0;

static void check (bool ok, const char* what)
{
    if (! ok)
    {
        ++failures;
        std::fprintf (stderr, "FAILED: %s\n", what);
    }
}

static const char* const page = R"yui(
Column {
    Component { id: stage; custom: Rings; flexGrow: 1; }
    Slider { id: speed; value <=> rings.Speed; minimum: 0; maximum: 4; }
}
)yui";

int main (int argc, char** argv)
{
    if (argc < 2)
        return 2;

    yup::ScopedYupInitialiser_GUI gui;
    int result = 0;

    {
        auto rings = std::make_shared<mural::Sketch>();
        check (rings->load (yup::File (argv[1])), "the library loads");
        check (rings->getProperties().size() >= 2, "the controls are model values");

        yup::YuiDocument document;
        mural::addSketch (document, "Rings", rings);
        const auto loaded = document.loadFromString (page);
        check (loaded.wasOk(), "the document loads");

        if (loaded.failed())
            std::fprintf (stderr, "%s\n", loaded.getErrorMessage().toRawUTF8());

        auto* stage = dynamic_cast<mural::SketchComponent*> (document.findById ("stage"));
        check (stage != nullptr, "custom: Rings makes a sketch component");

        auto* slider = dynamic_cast<yup::Slider*> (document.findById ("speed"));
        check (slider != nullptr, "the slider is there");

        if (slider != nullptr)
        {
            check (std::abs (slider->getValue() - 1.0) < 0.001, "the slider starts at the value of the control");
            slider->setValue (3.0);
            document.applyPendingChanges();
            check (std::abs (static_cast<double> (rings->getValue ("Speed")) - 3.0) < 0.001, "moving the slider sets the control");

            rings->setValue ("Speed", 2.0);
            document.applyPendingChanges();
            check (std::abs (slider->getValue() - 2.0) < 0.001, "setting the control moves the slider");
        }

        if (stage != nullptr)
        {
            stage->setBounds ({ 0.0f, 0.0f, 200.0f, 120.0f });
            stage->advance();
            const auto& image = stage->getImage();
            check (image.isValid() && image.getWidth() >= 200 && image.getHeight() >= 120, "a frame fills an image of the component size");

            long lit = 0;
            const auto raw = image.getRawData();

            for (size_t i = 0; i + 3 < raw.size(); i += 4)
                lit += raw[i] != 0 || raw[i + 1] != 0 || raw[i + 2] != 0;

            check (lit > 100, "the image has a picture");
        }

        result = failures;
    }

    if (result == 0)
        std::printf ("yui_test: all checks passed\n");

    return result == 0 ? 0 : 1;
}
