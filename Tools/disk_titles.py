"""Boot a list of slot-6 images and capture each screen for manual review.

  # images already on the card
  python Tools/disk_titles.py COM49 /sdcard/Disks/LodeRunner.woz ...

  # upload local files first, then boot/capture them
  python Tools/disk_titles.py COM49 --upload --out reports/disk_titles \
      "Machine/Disks/Lode Runner.dsk" "Machine/Disks/hobbit_1.dsk"

This is the copy-protection regression harness: it asserts nothing about the
game, it produces a screenshot + text page + head-track report per image so a
human can say "this title still boots".  A title that fails shows the monitor,
garbage or a stuck head; record that image/hash in the regression set.  The
DOS/ProDOS/fidelity functional checks live in Tools/disk_smoke.py.
"""
import argparse
import os
import sys
import time

from disk_smoke import Suite

OUT_DEFAULT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                           'reports', 'disk_titles')


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('port', nargs='?', default='COM49')
    ap.add_argument('images', nargs='+', help='card paths, or local paths with --upload')
    ap.add_argument('--upload', action='store_true',
                    help='upload each local image to /sdcard/Disks/<basename> first')
    ap.add_argument('--out', default=OUT_DEFAULT)
    ap.add_argument('--seconds', type=float, default=20.0,
                    help='time to let each title boot before the capture')
    args = ap.parse_args()

    os.makedirs(args.out, exist_ok=True)
    s = Suite(args.port)
    print(f'=== Q2e title captures on {args.port} ===')
    if not s.open():
        print(f'FAIL: the console on {args.port} never answered `status`')
        return 1

    failures = 0
    try:
        for image in args.images:
            card = image
            if args.upload:
                card = '/sdcard/Disks/' + os.path.basename(image)
                if not s.transfer('upload_disk_file.py', image, card, s.port, '1000000'):
                    print(f'  FAIL  upload {image}')
                    failures += 1
                    continue
            name = os.path.splitext(os.path.basename(image))[0]
            print(f'\n[{name}] {card}')
            for drv in ('s6d1', 's6d2', 's7d1', 's7d2'):
                s.unmount(drv)
            if not s.mount('s6d1', card):
                print('  FAIL  mount s6d1')
                failures += 1
                continue
            s.board.console('coldreset')
            time.sleep(args.seconds)
            text = s.screen()
            track, stopped, telemetry = s.disk_telemetry()
            st, _, png = s.board.api('GET', '/api/screen/capture')
            png_path = os.path.join(args.out, name + '.png')
            txt_path = os.path.join(args.out, name + '.txt')
            open(png_path, 'wb').write(png)
            open(txt_path, 'w', encoding='utf-8', newline='\n').write(text)
            lines = [ln.rstrip() for ln in text.splitlines() if ln.strip()]
            print(f'  head {track:g}  motor {"off" if stopped else "on"}  '
                  f'png {os.path.getsize(png_path)} B  text {len(lines)} lines')
            for ln in lines[:4]:
                print(f'    | {ln[:78]}')
    finally:
        s.close()

    print(f'\ncaptures in {args.out}')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
