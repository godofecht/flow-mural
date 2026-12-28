"""Puts a generated visual into Kahlo with no window and checks what Kahlo draws.

Usage: python3 tests/kahlo.py <folder made by `mural visual` or `mural pack`> [folder/for/pictures/x.png]

Needs Kahlo at /Applications/Kahlo.app (or FIDGET_APP_BINARY) and its test helper in
~/fidget-mopper/tests (or KAHLO_TESTS). Without them the check says so and passes.
"""
import os
import sys
import shutil
import tempfile
from pathlib import Path

helpers = Path(os.environ.get('KAHLO_TESTS', Path.home() / 'fidget-mopper/tests'))
binary = Path(os.environ.get('FIDGET_APP_BINARY', '/Applications/Kahlo.app/Contents/MacOS/Kahlo'))
if not (helpers / 'headless.py').is_file() or not binary.is_file():
    print('kahlo.py: Kahlo or its test helper is not here, skipped')
    sys.exit(0)
sys.path.insert(0, str(helpers))
from headless import Editor, pixels  # noqa: E402

folder = Path(sys.argv[1])
failures = []


def check(ok, what):
    if not ok:
        failures.append(what)
        print('FAILED:', what)


with tempfile.TemporaryDirectory() as work:
    editor = Editor(work)
    try:
        for source in sorted([*(folder / 'kahlo').glob('*.frag'), *(folder / 'visuals').glob('*.frag')]):
            code = source.read_text()
            frame = editor.make('frame', 0, 0, 320, 200, fill='#101010')
            box = editor.make('rectangle', 0, 0, 320, 200, parent=frame, fill='#000000')
            answer = editor.send('add_visual', id=box, code=code)
            check(answer.get('ok'), f'{source.name} compiles in Kahlo: {answer.get("error")}')
            if not answer.get('ok'):
                continue
            image = Path(work) / (source.stem + '.png')
            editor.do('select', id=frame, brief=True)
            editor.do('export_png', id=frame, path=str(image), selectionOnly=True, brief=True)
            width, height, rows = pixels(image)
            tones = {tuple(p[:3]) for row in rows[::8] for p in row[::8]}
            check(len(tones) > 8, f'{source.name} draws a picture with many colors, got {len(tones)}')
            if len(sys.argv) > 2:
                shutil.copy(image, Path(sys.argv[2]).with_name(source.stem + '.png'))
        if (folder / 'pack.json').is_file():
            # The folder is a pack: Kahlo takes it in and lists its visuals by name.
            answer = editor.send('install_pack', path=str(folder))
            check(answer.get('ok'), f'Kahlo installs the pack: {answer.get("error")}')
            listed = str(editor.do('visuals'))
            for source in sorted((folder / 'visuals').glob('*.frag')):
                check(source.stem in listed, f'{source.stem} is listed after the install')
    finally:
        editor.close()

if not failures:
    print('kahlo.py: all checks passed')
sys.exit(1 if failures else 0)
