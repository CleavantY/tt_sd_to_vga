#!/usr/bin/env python3
"""Create a raw disk image for the 16x12 Tiny Tapeout SD animation player.

Requires Pillow: python -m pip install pillow
No SD device is opened by this script; it only writes a regular image file.
"""
import argparse
from pathlib import Path
from bisect import bisect_right
from PIL import Image, ImageOps, ImageDraw

WIDTH, HEIGHT = 16, 12
FIRST_LBA = 2048
SECTOR_SIZE = 512
FRAME_MS = 84  # 5 VGA refreshes at 25 MHz / (800*525)
MAX_FRAMES = 65536 - FIRST_LBA


def pack(im, threshold):
    rgba = im.convert('RGBA')
    bg = Image.new('RGBA', rgba.size, (0, 0, 0, 255))
    bg.alpha_composite(rgba)
    thumb = ImageOps.contain(bg.convert('L'), (WIDTH, HEIGHT), Image.Resampling.LANCZOS)
    canvas = Image.new('L', (WIDTH, HEIGHT), 0)
    canvas.paste(thumb, ((WIDTH-thumb.width)//2, (HEIGHT-thumb.height)//2))
    pix = canvas.tobytes()
    return bytes(sum((pix[i+b] >= threshold) << (7-b) for b in range(8))
                 for i in range(0, len(pix), 8))


def gif_frames(path, threshold):
    frames, ends = [], []
    total_ms = 0
    with Image.open(path) as im:
        for i in range(getattr(im, 'n_frames', 1)):
            im.seek(i)
            frames.append(pack(im, threshold))
            duration = int(im.info.get('duration', FRAME_MS) or FRAME_MS)
            total_ms += max(1, duration)
            ends.append(total_ms)
    # Sample the source timeline at the fixed hardware playback interval.
    n = max(1, (total_ms + FRAME_MS//2)//FRAME_MS)
    if n > MAX_FRAMES:
        raise ValueError(f'Animation has {n} output frames; maximum {MAX_FRAMES}')
    return [frames[min(bisect_right(ends, i*FRAME_MS), len(frames)-1)] for i in range(n)]


def demo_frames():
    frames = []
    for x in list(range(1, 13)) + list(range(11, 1, -1)):
        im = Image.new('L', (WIDTH, HEIGHT), 0)
        draw = ImageDraw.Draw(im)
        draw.rectangle((0, 0, 15, 11), outline=255)
        draw.rectangle((x, 4, x+2, 6), fill=255)
        frames.append(pack(im, 128))
    return frames


def write_image(path, frames, payload_only=False):
    if not 1 <= len(frames) <= MAX_FRAMES:
        raise ValueError('Invalid frame count')
    # Exclusive creation avoids accidentally overwriting an existing file/device.
    with open(path, 'xb') as f:
        if not payload_only:
            f.write(bytes(FIRST_LBA * SECTOR_SIZE))
        for i, pixels in enumerate(frames):
            if len(pixels) != 24:
                raise ValueError('Each frame must have 24 bytes')
            f.write(pixels + bytes([0xa1 if i == len(frames)-1 else 0xa0]) + bytes(487))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('gif', nargs='?', type=Path, help='Input GIF (or other Pillow-readable image)')
    parser.add_argument('-o', '--output', type=Path, required=True, help='New output image file')
    parser.add_argument('--demo', action='store_true', help='Generate a bouncing square without input GIF')
    parser.add_argument('--threshold', type=int, default=128, choices=range(1,256), metavar='1..255')
    parser.add_argument('--payload-only', action='store_true', help='Omit first 2048 zero sectors; write at LBA 2048 explicitly')
    args = parser.parse_args()
    if args.demo == (args.gif is not None):
        parser.error('Specify either a GIF or --demo')
    frames = demo_frames() if args.demo else gif_frames(args.gif, args.threshold)
    write_image(args.output, frames, args.payload_only)
    print(f'{len(frames)} frames, {len(frames)*FRAME_MS/1000:.3f} s loop, {args.output.stat().st_size} bytes')
    print('Write as a RAW disk image, not as a file on an SD filesystem.')


if __name__ == '__main__':
    main()
