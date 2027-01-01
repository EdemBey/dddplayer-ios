#!/usr/bin/env python3
"""Makes the app icons from the Android player's launcher vector. Needs rsvg-convert and Pillow.
Usage: scripts/icons.py <path to ic_launcher_foreground_vector.xml>"""
import io, json, re, subprocess, sys
from pathlib import Path
from PIL import Image

xml = Path(sys.argv[1]).read_text()
path = re.search(r'pathData="([^"]+)"', xml).group(1)
assets = Path(__file__).parent.parent / "DDDPlayer/Assets.xcassets"
INFO = {"info": {"author": "xcode", "version": 1}}
BACKGROUND = (0x20, 0x20, 0x20, 255)

def logo(height):
    svg = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="60 220 780 460" height="{height}"><path fill="#fff" fill-rule="evenodd" d="{path}"/></svg>'
    png = subprocess.run(["rsvg-convert", "-h", str(height)], input=svg.encode(), stdout=subprocess.PIPE, check=True).stdout
    return Image.open(io.BytesIO(png)).convert("RGBA")

def write(folder, name, size, layer):  # layer: back, front or both
    folder.mkdir(parents=True, exist_ok=True)
    image = Image.new("RGBA", size, BACKGROUND if layer != "front" else (0, 0, 0, 0))
    if layer != "back":
        mark = logo(min(size[1] // 2, int(size[0] * 0.7 * 460 / 780)))
        image.alpha_composite(mark, ((size[0] - mark.width) // 2, (size[1] - mark.height) // 2))
    (image if layer == "front" else image.convert("RGB")).save(folder / name)

def contents(folder, **data):
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "Contents.json").write_text(json.dumps({**data, **INFO}, indent=2) + "\n")

contents(assets)
write(assets / "AppIcon.appiconset", "icon.png", (1024, 1024), "both")
contents(assets / "AppIcon.appiconset", images=[{"filename": "icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}])

brand = assets / "AppIcon.brandassets"
def stack(name, width, height, scales):
    root = brand / f"{name}.imagestack"
    for layer in ("front", "back"):
        images = root / f"{layer}.imagestacklayer/Content.imageset"
        for s in scales: write(images, f"{s}x.png", (width * s, height * s), layer)
        contents(images, images=[{"filename": f"{s}x.png", "idiom": "tv", "scale": f"{s}x"} for s in scales])
        contents(images.parent)
    contents(root, layers=[{"filename": "front.imagestacklayer"}, {"filename": "back.imagestacklayer"}])
stack("Large", 1280, 768, [1])
stack("Small", 400, 240, [1, 2])
for name, width in (("Shelf", 1920), ("ShelfWide", 2320)):
    folder = brand / f"{name}.imageset"
    for s in (1, 2): write(folder, f"{s}x.png", (width * s, 720 * s), "both")
    contents(folder, images=[{"filename": f"{s}x.png", "idiom": "tv", "scale": f"{s}x"} for s in (1, 2)])
contents(brand, assets=[
    {"filename": "Large.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
    {"filename": "Small.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
    {"filename": "ShelfWide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
    {"filename": "Shelf.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
])
