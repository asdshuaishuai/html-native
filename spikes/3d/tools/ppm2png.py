#!/usr/bin/env python3
"""Convert PPM (P6) samples under spikes/3d/out to PNG (Pillow). Usage: ppm2png.py [dir]."""
import sys, glob, os
from PIL import Image

def main():
    d = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "out")
    files = sorted(glob.glob(os.path.join(d, "*.ppm")))
    for f in files:
        im = Image.open(f)
        out = os.path.splitext(f)[0] + ".png"
        im.save(out)
        print("png:", os.path.relpath(out))

if __name__ == "__main__":
    main()
