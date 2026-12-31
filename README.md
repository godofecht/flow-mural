# mural

A graphics library for Flow. It draws shapes, text, gradients and effects, animates them, and
gives a sketch controls. A sketch runs in a window, records to frames with no window, loads into a
YUI interface as a component, and its shaders become Kahlo visuals.

## A sketch

```flow
import mural.base { hsl, TAU }
import mural.sketch { Sketch, param }
import mural.window { run }
import mural.canvas { Canvas, background, no_fill, stroke, stroke_width }
import mural.shapes { circle }

extern {
    function sin(x: f64) -> f64
}

function draw(s: ptr<Sketch>) -> void {
    let c: ptr<Canvas> = &s.c
    let speed: f64 = s.param("Speed", 1.0, 0.0, 4.0)
    c.background(0x0b0d12)
    c.no_fill()
    c.stroke_width(3.0)
    for i in 0 to 8 {
        let k: f64 = (i as f64) / 8.0
        c.stroke(hsl(k, 0.8, 0.6))
        c.circle(s.width * 0.5, s.height * 0.5, 20.0 + 140.0 * k * (0.6 + 0.4 * sin(s.time * speed + k * TAU)))
    }
}

function main() -> i32 {
    return run(640, 400, "Rings", draw)
}
```

`s.param` names a value. The name gets a slider in a panel that Tab shows, and a host can read and
set it.

## Running

```
bin/mural run examples/rings.flow            a window
bin/mural watch examples/rings.flow          a window that follows edits
bin/mural shot examples/rings.flow out.ppm   one frame, no window
bin/mural record examples/rings.flow --frames 60 --out frames
```

It needs the `flow` command on the PATH. `bin/mural init my_sketches` starts a project in a new
folder: a `flow.toml` that names the library, and a first sketch.

`examples/outline/` is an instrument. Its shape is its sound: the left ear hears how far the outline
is to the right and the right ear how far down, once around for each cycle of the note. A circle is
a pure tone. `flow gfx examples/outline/main.flow` plays it, and `bin/mural watch` lets you edit the
shape in `shape.flow` while a note is held.
`bin/mural app examples/outline/main.flow Outline` builds it as a macOS app and puts it in
/Applications. An `icon.flow` next to a sketch draws the icon of its app.

`bin/mural plugin examples/outline/plugin.flow` builds the same instrument as CLAP, VST3 and Audio
Unit and puts them where hosts look. An instrument is a Flow file that defines the functions in
`native/plug/plug.h`: its parameters, its sound, its state and its picture. The formats come from
[cplug](https://github.com/Tremus/CPLUG), with a few fixes, in `native/plug/cplug`. The plugin makes
its sound on the host's audio thread and needs no open editor. In place of the microphone it takes a
side input. It builds on macOS, for the kind of processor it is built on.

`examples/kdial/` is a second instrument, built the same way. Each note is a particle in the well
`c|x|^k`. At k = 2 a note keeps its pitch as it dies away. Above 2 the pitch falls and below 2 it rises.
Tune puts each pluck in tune at any k, and Drift sets how far the pitch moves after it. Listen and
Width choose between the place of the particle and its speed for each ear. Lean moves the walls of
the well, Twin adds a second particle, Sway moves k, and a drag in the picture pulls a particle out
by hand. Heat keeps a held particle moving with random kicks. There is a filter with an envelope, an
echo, a room, vibrato, six tunings, up to 16 voices, 26 presets, a random sound, and A and B to
compare two sounds. It follows
[The K-Dial Oscillator](https://k-dial.langer-marc-19.workers.dev/k-dial/), an article and a Mac app. The
code and the drawing here were written from the physics in the article.

The K-Dial takes MPE and MIDI 2.0, and the note expressions of CLAP and VST3. Each finger bends its
own note. By default its pressure bows the particle and its slide moves the k of that note. Four
routes set what else moves: twelve targets, from velocity, pressure, slide, the wheel, the envelope,
the key and chance. The last page of the editor shows every finger and whether the notes came as MIDI
1.0, MPE or MIDI 2.0. MIDI-CI, the talk by which devices find out about each other, is missing.

`examples/` holds ten sketches. `controls.flow`, `mixer.flow` and `synth.flow` show every control, `effects.flow`
the post effects, `listen.flow` draws the sound a host sends, and `live.flow` draws the microphone
and a MIDI keyboard.

## In a YUI interface

`bin/mural embed sketch.flow sketch.dylib` builds a library. `native/yup/mural_yup.h` loads it and
gives the document a component and a model:

```cpp
mural::Sketch rings (yup::File ("rings.dylib"));
mural::addSketch (document, "Rings", rings);
```

```
Component { custom: Rings; flexGrow: 1; }
Slider { value <=> rings.Speed; minimum: 0; maximum: 4; }
```

The slider and the sketch stay in step in both directions. Any other host can use the C interface
in `native/mural.h`.

## In Kahlo

Kahlo draws live fills with shaders. A Flow shader becomes a Kahlo visual and a YUI shader:

```flow
shader fill ripple {
    let rings: f32 = 6.0                           # param 1 to 20
    let ink: vec4 = vec4(0.45, 0.85, 1.0, 1.0)     # param color
    let d: f32 = length(uv - vec2(0.5))
    let a: f32 = smoothstep(0.2, 1.0, sin(d * rings * 6.28318 - time * 4.0))
    color = vec4(ink.rgb * a, 1.0)
}
```

```
bin/mural visual shaders/ripple.flow out
bin/mural pack my.shaders "My shaders" out shaders/*.flow
```

`visual` writes `out/kahlo/Ripple.frag` for the code card in Kahlo, and `out/yui/ripple.frag` with
`out/yui/ripple.yui` for a YUI document. `pack` writes a folder that Kahlo installs. A `let` that
ends in `# param` becomes an input with a slider or a color well. The same file runs under
`flow shader`.

Kahlo can also run a whole sketch as a fill. That is on the branch `flow-sketch-fill` of Kahlo:
`install_sketch` takes a Flow file or a library from `mural embed`, and `add_visual` with `sketch`
puts it on a layer. Each named value of the sketch is an input that variables and controls move.

## What is in it

| Module | Contents |
| --- | --- |
| `canvas`, `shapes`, `gradients` | Fills, strokes, dashes, caps, joins, transforms, save and restore, 26 blend modes, linear, radial and conic gradients, rectangles, round rectangles, circles, arcs, pies, rings, polygons, stars and free paths |
| `clip` | Clips from rectangles, any shapes and text, nested |
| `layer` | A group of shapes put down as one, with one opacity, a blend mode or a drop shadow |
| `hit` | Whether a point lies in a shape, by its fill rule and transform |
| `combine` | Two sets of shapes as one fill: union, overlap, difference and xor |
| `image`, `png`, `png_save` | PNG and PPM pictures, drawn whole or in parts, and saved as PNG |
| `text`, `font` | Two built-in faces of Barlow, any TrueType file, alignment, tracking, word wrap |
| `anim` | 31 easings, tweens, springs, key frame tracks, stagger |
| `fx`, `fx_color` | Blur, bloom, feedback, color split, pixelate, grade, vignette, grain, posterize, invert, CRT |
| `sound` | A waveform, a spectrum and a loudness from raw samples, and a beat clock |
| `mic` | The system's input device as the sound of a sketch |
| `play` | Sound out: a function that fills blocks of samples on a thread of its own |
| `midi` | Notes, controllers and pitch bend from every MIDI source |
| `notes` | MIDI 1.0, MPE and MIDI 2.0 for an instrument: bend, pressure, slide and pitch for each note |
| `widgets`, `controls` | Knob, slider, toggle, button, XY pad, checkbox, choice, tabs, stepper, fader, number box, progress bar, themes |
| `input` | A text field and a dropdown menu. In a window the field types what the keyboard layout in use gives. Dead keys and input methods are not read |
| `sets`, `music` | Radio buttons, a slider with two ends, a piano keyboard and an envelope with handles |
| `viz`, `panel` | Meter, scope, spectrum bars, a panel of named values |
| `sketch`, `window`, `embed` | The sketch loop, pointer and keys, named values, the window, the C interface |
| `gpu` | Hands outlines, paints and clips to the Metal canvas |
| `mem` | Large buffers on pages of their own, which return to the system when freed |

Pixels stay between frames in the window, in a recording and in a host. A recording is the same
bytes on every run.

## Against mgfx

The target is [mgfx](https://github.com/olilarkin/mgfx) 0.0.4. This table is the state on
2026-12-28.

| mgfx | mural |
| --- | --- |
| Canvas2D: paths, fills, strokes, gradients, transforms | Done |
| 26 composite modes | All 26 |
| Clipping | Done, and text can be a clip |
| Path booleans, hit testing | Hit testing is done. Union, overlap, difference and xor are done as fills (`combine`). The combined outline is not kept, so it has no stroke |
| Images | PNG and PPM, whole or in parts. JPEG is missing |
| Shadows | A drop shadow for any layer. Inner shadows are missing |
| Fonts and text | Done for one line and wrapped text. Paragraphs and markdown are missing. The built-in Barlow carries no kerning pairs, and the pairs of a loaded font are not read. Text input is a one-line field |
| 7 post effects | All 7, and blur, feedback, posterize and invert |
| Easings and Tween | Done, and springs and key frame tracks |
| About 45 control classes | 21 |
| Theme | Dark, light and custom colors |
| Parameters | Named values with a panel and host access |
| SkSL runtime shaders | Flow shaders run under `flow shader`, in YUI and in Kahlo. They do not mix into the canvas |
| Headless render, frame capture | Done |
| Live reload | `mural watch`. An edit to a sketch shows in under a second while it runs |
| Plugin embedding | A C library, and a YUI component with a model |
| Audio data, spectrum, beat clock | Done from samples that a host sends and from the microphone. Playback runs a Flow function on a sound thread (`play`) |
| MIDI, Ableton Link, video, camera, gamepad, motion | MIDI input is done on macOS through CoreMIDI. The rest is missing |
| Offscreen 3D, Gaussian splats | Missing |
| Node graph editor, waveform editor | Missing |
| WebView, dialogs, popup menus | A dropdown menu. The rest is missing |
| Web export, screensaver | Missing |
| GPU canvas | Shapes, gradients, pictures, clips and all blend modes are drawn with Metal in a window on Apple silicon. Effects run there too. Layer contents, shape clips and combined shapes are worked out on the CPU. Elsewhere all drawing is on the CPU |

Where it differs from mgfx by design:

- One language. Sketches, controls and shaders are Flow.
- An unknown name is an error. A value set by a name that does not exist is refused, and a shader
  that uses a reserved word is rejected with its line.
- The window and the recorder keep pixels the same way.
- The licence is MIT.

## Speed

`flow run bench/frame_time.flow` draws 60 frames at 1280 by 800 pixels on the CPU. On an Apple
silicon laptop, across runs:

| Scene | Milliseconds a frame |
| --- | --- |
| Rings with a full-screen veil | 5 to 9 |
| A gradient and 20 lines of text | 8 to 14 |
| Rings and bloom | 10 to 14 |
| Rings and blur | 12 to 17 |
| Two large cards with drop shadows | 9 to 12 |

The MLIR backend runs the same scenes in 6 to 17 ms (`flow run --backend=mlir`).

In a window of a million pixels or more on Apple silicon, shapes are drawn on the GPU. `flow gfx
bench/shapes.flow` draws 60 large circles, 15 of them with a gradient, and 8 curves of 400 points,
at 3024 by 1836 pixels:

| Canvas | Milliseconds a frame |
| --- | --- |
| GPU | 8.3, the pace of a 120 Hz display |
| CPU (`MURAL_CANVAS=cpu`) | 93 |
| GPU, with bloom and a vignette | 8.3 |
| CPU, with bloom and a vignette | 136 |

The two canvases agree to within one step of a color channel on the nine examples that were
compared, and `tests/gpu_fx.flow` holds each effect against its CPU version. A recording and a sketch
inside a host draw on the CPU. `MURAL_CANVAS=gpu` draws a recording on the GPU too.

`flow gfx bench/present.flow` shows 240 frames as fast as it can, also in 8.3 ms a frame. With `FLOW_GFX_PRESENT=cpu`, the CoreGraphics copy, it takes 14 ms or more,
and the process holds about 140 MB more.

## Memory

`flow run bench/memory.flow` prints the physical footprint of one sketch at 1280 by 800 points
with two pixels a point, which is 2560 by 1600 pixels.

| State | Megabytes |
| --- | --- |
| Drawing shapes | 33 |
| With a clip | 36 |
| With a layer over most of the canvas that casts a shadow | 60 |
| With blur, bloom and feedback as well | 79 |
| 90 frames after the last layer, clip or effect | 33 |
| After `sketch_free` | 1 |

A sketch always holds its picture and one buffer of the same size that turns outlines into
coverage. Layers, clips and effects take a spare buffer each on first use. A layer costs time
and memory for the box of pixels drawn in it, so a small shape in a layer is cheap. A spare buffer that
no frame has used for 90 frames goes back to the system, and `canvas_trim` gives them all back at
once. A host calls `mural_trim` for a sketch it has stopped drawing.

## Tests

```
flow test              190 checks of pixels, motion, effects, text, controls, typing, clips, blends, layers, combined shapes, pictures, sound, MIDI, memory, the GPU against the CPU, and the sound of `outline` and `kdial`
flow test --backend=mlir   the same checks through MLIR
sh tests/embed.sh      a C program loads a sketch library and sends it a tone
sh tests/yup.sh        a YUI document hosts a sketch and binds a slider to it
sh tests/visual.sh     every shader compiles, and draws in YUI and in Kahlo
sh tests/play.sh       sound goes on through slow frames, and an app is built, signed and run
sh tests/plugin.sh     both plugins in a small host: pitch, timing, state, editor, bends and expression in all three formats, and the validators
```

The last two skip what is not installed.

## Licence

MIT, in `LICENSE`. Barlow is under the SIL Open Font License, in `fonts/OFL-Barlow.txt`.
