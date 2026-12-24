#!/usr/bin/env python3
"""Draw the dmux app icon: a neon "D" with a prompt chevron inside.

Writes, from the shapes below:
  - Assets.xcassets/AppIcon-Dmux.appiconset, the icon built into the app
    (scripts/dmux/build-and-install.sh selects it). Always the black tile:
    given both, Finder shows the light one even when macOS is in dark mode.
  - Assets.xcassets/AppIconDark.imageset and AppIconLight.imageset, the images
    the running app puts in the Dock and shows in Settings. These replace
    upstream's cmux images under the same names, so no Swift code changes.

Small sizes are drawn differently so they stay readable: a larger "D", heavier
lines, no inner outline, and at 32 pixels and below a single-stroke cyan chevron
and "D", because the glow has no room to show around them.

Requires Pillow. Usage: scripts/dmux/generate-icon.py [--out DIR]
"""
import argparse
import json
import math
import os
from typing import NamedTuple

from PIL import Image, ImageChops, ImageDraw, ImageFilter

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
CANVAS = 1024
# Apple's macOS icon grid: an 824 pixel tile centered on a 1024 pixel canvas.
TILE = 824
CORNER_RADIUS = 185
SUPERSAMPLE = 4

ICON_POINTS = (16, 32, 128, 256, 512)

THEMES = {
    "dark": {
        "top": (0, 0, 0),
        "bottom": (0, 0, 0),
        "glow": (64, 214, 228),
        "echo": (38, 128, 137),
        "glow_strength": 0.92,
        "inner_strength": 0.55,
    },
    "light": {
        "top": (255, 255, 255),
        "bottom": (232, 238, 240),
        "glow": (40, 190, 212),
        "echo": (110, 190, 203),
        "glow_strength": 1.0,
        "inner_strength": 0.45,
    },
}


class Detail(NamedTuple):
    """How to draw the icon up to a given size, in units of a 1024 unit tile."""

    max_pixels: int
    line: float
    # Size of the whole drawing, and of the chevron within it.
    scale: float
    chevron_scale: float
    # Radius multiplier for the glow, and whether to use its wide outer layers.
    glow: float
    wide_glow: bool
    single_stroke_chevron: bool
    inner_outline: bool
    line_color: tuple


WHITE = (255, 255, 255)
CYAN = (122, 234, 245)
DETAILS = (
    Detail(16, 74, 1.30, 0.80, 1.0, False, True, False, CYAN),
    Detail(32, 50, 1.22, 0.92, 1.0, False, True, False, CYAN),
    Detail(64, 26, 1.12, 1.10, 1.1, True, False, False, WHITE),
    Detail(CANVAS, 14, 1.0, 1.0, 1.0, True, False, True, WHITE),
)


def letter_d(left, top, right, bottom):
    """A "D": straight left side, half circle on the right."""
    radius = (bottom - top) / 2
    center = (right - radius, top + radius)
    arc = [
        (center[0] + radius * math.sin(a), center[1] - radius * math.cos(a))
        for a in (math.pi * i / 180 for i in range(181))
    ]
    return [(left, top), *arc, (left, bottom)]


def chevron(center_x, center_y, scale):
    """A prompt chevron with a flat tip."""
    width, height, thickness = 236 * scale, 250 * scale, 64 * scale
    left, top = center_x - width / 2, center_y - height / 2
    return [
        (left, top),
        (left + width, center_y - thickness / 2),
        (left + width, center_y + thickness / 2),
        (left, top + height),
        (left, top + height - thickness),
        (left + width * 0.70, center_y),
        (left, top + thickness),
    ]


def prompt_stroke(center_x, center_y, scale):
    """The same chevron as a single open line."""
    width, height = 150 * scale, 250 * scale
    return [
        (center_x - width / 2, center_y - height / 2),
        (center_x + width / 2, center_y),
        (center_x - width / 2, center_y + height / 2),
    ]


def zoomed(shape, factor):
    middle = CANVAS / 2
    return [(middle + (x - middle) * factor, middle + (y - middle) * factor) for x, y in shape]


def outline(closed, width, opened=()):
    """Mask of the outlines, with round corners and ends."""
    size = CANVAS * SUPERSAMPLE
    mask = Image.new("L", (size, size))
    draw = ImageDraw.Draw(mask)
    radius = width * SUPERSAMPLE / 2
    for shape, is_closed in [(s, True) for s in closed] + [(s, False) for s in opened]:
        points = [(x * SUPERSAMPLE, y * SUPERSAMPLE) for x, y in shape]
        for start, end in zip(points, points[1:] + (points[:1] if is_closed else [])):
            draw.line([start, end], fill=255, width=round(radius * 2))
        for x, y in points:
            draw.ellipse((x - radius, y - radius, x + radius, y + radius), fill=255)
    return mask.resize((CANVAS, CANVAS), Image.Resampling.LANCZOS)


def filled(shape):
    size = CANVAS * SUPERSAMPLE
    mask = Image.new("L", (size, size))
    ImageDraw.Draw(mask).polygon(
        [(x * SUPERSAMPLE, y * SUPERSAMPLE) for x, y in shape], fill=255
    )
    return mask.resize((CANVAS, CANVAS), Image.Resampling.LANCZOS)


def scaled(mask, factor):
    return mask.point(lambda value: min(255, round(value * factor)))


def blurred(mask, radius, strength):
    return scaled(mask.filter(ImageFilter.GaussianBlur(radius)), strength)


def paint(image, color, mask):
    image.paste(color, (0, 0, CANVAS, CANVAS), mask)


def background(theme):
    gradient = Image.linear_gradient("L").resize((CANVAS, CANVAS))
    return Image.composite(
        Image.new("RGB", (CANVAS, CANVAS), theme["bottom"]),
        Image.new("RGB", (CANVAS, CANVAS), theme["top"]),
        gradient,
    )


def render(theme_name, pixels):
    theme = THEMES[theme_name]
    detail = next(detail for detail in DETAILS if pixels <= detail.max_pixels)

    body = zoomed(letter_d(258, 232, 790, 792), detail.scale)
    closed, opened = [body], []
    # Left of the middle of the "D", because its right side is round.
    if detail.single_stroke_chevron:
        opened.append(zoomed(prompt_stroke(500, 512, detail.chevron_scale), detail.scale))
    else:
        closed.append(zoomed(chevron(508, 512, detail.chevron_scale), detail.scale))

    image = background(theme)
    halo_source = outline(closed, detail.line * (2.1 if detail.wide_glow else 1.0), opened)

    if detail.wide_glow:
        inside = ImageChops.multiply(
            filled(body), blurred(halo_source, 34 * detail.glow, 1.5)
        )
        paint(image, theme["glow"], scaled(inside, theme["inner_strength"]))
    if detail.inner_outline:
        paint(image, theme["echo"], scaled(outline([letter_d(300, 274, 748, 750)], 8), 0.7))

    if detail.wide_glow:
        halo = blurred(halo_source, 9 * detail.glow, 1.0)
        halo = ImageChops.add(halo, blurred(halo_source, 24 * detail.glow, 0.55))
        halo = ImageChops.add(halo, blurred(halo_source, 55 * detail.glow, 0.18))
    else:
        halo = blurred(halo_source, 26 * detail.glow, 0.7)
    paint(image, theme["glow"], scaled(halo, theme["glow_strength"]))
    paint(image, detail.line_color, outline(closed, detail.line, opened))

    tile_size = TILE * SUPERSAMPLE
    corners = Image.new("L", (tile_size, tile_size))
    ImageDraw.Draw(corners).rounded_rectangle(
        (0, 0, tile_size - 1, tile_size - 1), CORNER_RADIUS * SUPERSAMPLE, fill=255
    )
    icon = Image.new("RGBA", (CANVAS, CANVAS))
    margin = (CANVAS - TILE) // 2
    icon.paste(
        image.resize((TILE, TILE), Image.Resampling.LANCZOS),
        (margin, margin),
        corners.resize((TILE, TILE), Image.Resampling.LANCZOS),
    )
    if pixels == CANVAS:
        return icon
    return icon.resize((pixels, pixels), Image.Resampling.LANCZOS)


def write_app_icon(directory):
    os.makedirs(directory, exist_ok=True)
    images = []
    for points in ICON_POINTS:
        for scale in (1, 2):
            stem = f"{points}" if scale == 1 else f"{points}@2x"
            filename = f"{stem}.png"
            render("dark", points * scale).save(
                os.path.join(directory, filename), optimize=True
            )
            images.append(
                {
                    "filename": filename,
                    "idiom": "mac",
                    "scale": f"{scale}x",
                    "size": f"{points}x{points}",
                }
            )
    with open(os.path.join(directory, "Contents.json"), "w") as file:
        json.dump(
            {"images": images, "info": {"author": "xcode", "version": 1}},
            file,
            indent=2,
            sort_keys=True,
        )
        file.write("\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument(
        "--out",
        default=os.path.join(REPO, "Assets.xcassets"),
        help="asset catalog to write into (default: Assets.xcassets)",
    )
    catalog = parser.parse_args().out

    write_app_icon(os.path.join(catalog, "AppIcon-Dmux.appiconset"))
    for theme_name, name in (("dark", "AppIconDark"), ("light", "AppIconLight")):
        directory = os.path.join(catalog, f"{name}.imageset")
        os.makedirs(directory, exist_ok=True)
        render(theme_name, CANVAS).save(os.path.join(directory, f"{name}.png"), optimize=True)
    print(f"Wrote the dmux icons to {catalog}")


if __name__ == "__main__":
    main()
