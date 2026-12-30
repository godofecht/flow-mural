#!/bin/sh
# Sound out and the app builder, in a hidden window. The sound is silence. It needs a Mac with a
# sound device: a machine with none skips the first half and says so.
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
work=$here/tests/.play_$$
mkdir "$work"
trap 'rm -rf "$work"' EXIT
cat > "$work/play_check.flow" <<'FLOW'
import mural.sketch { Sketch }
import mural.window { sketch_open, frame, quit }
import mural.play { Player, Block, play_open, play_close }
extern {
    function printf(fmt: string, ...) -> i32
    function usleep(us: i32) -> i32
}
struct Count { blocks: i32, frames: i32 }
function silent(b: ptr<Block>) -> void {
    let n: ptr<Count> = b.state as ptr<Count>
    n.blocks = n.blocks + 1
    n.frames = n.frames + b.frames
    for i in 0 to b.frames * 2 {
        b.out[i] = 0.0 as f32
    }
}
function main() -> i32 {
    let mut s: Sketch = sketch_open(320, 200, "check")
    let mut n: Count = Count { blocks: 0, frames: 0 }
    let p: ptr<Player> = play_open(&s, silent, &n as ptr<void>)
    while s.frame() {
        # A frame of 200 ms now and then, far longer than the sound that is ready.
        if s.frame_count % 30 == 20 {
            usleep(200000)
        }
        if s.frame_count == 90 {
            printf("on %d enough %d\n", if p.on { 1 } else { 0 }, if (n.frames as f64) > s.time * 48000.0 * 0.9 { 1 } else { 0 })
            quit(&s)
        }
    }
    play_close(p)
    let last: i32 = n.blocks
    usleep(50000)
    printf("stopped %d\n", if n.blocks == last { 1 } else { 0 })
    return 0
}
FLOW
FLOW_GFX_HIDDEN=1 flow gfx "$work/play_check.flow" >"$work/log" 2>&1 || { grep -vi warning "$work/log" | tail -20; exit 1; }
if grep -q '^on 0' "$work/log"; then
    echo "play.sh: no sound device, playback skipped"
else
    grep -q '^on 1 enough 1' "$work/log" || { grep '^on' "$work/log"; echo "play.sh: a slow frame held up the sound"; exit 1; }
fi
grep -q '^stopped 1' "$work/log" || { echo "play.sh: the sound went on after play_close"; exit 1; }

"$here/bin/mural" app "$work/play_check.flow" "Play Check" "$work" >"$work/log" 2>&1 || { grep -vi warning "$work/log" | tail -20; exit 1; }
app="$work/Play Check.app"
codesign --verify --strict "$app"
(cd / && FLOW_GFX_HIDDEN=1 "$app/Contents/MacOS/Play Check") >"$work/log" 2>&1 || { grep -vi warning "$work/log" | tail -20; exit 1; }
grep -q '^stopped 1' "$work/log" || { cat "$work/log"; echo "play.sh: the app did not run to its end"; exit 1; }
echo "play.sh: all checks passed"
