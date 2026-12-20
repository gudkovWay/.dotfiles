#!/usr/bin/env python3
"""Accent-colored cursor themes in ~/.local/share/icons.

Usage: cursor-dot.py '#rrggbb' [names...] [--as NAME]   builds (only the named ones of) Rice-Dot, Rice-Ring and Rice-Fluent
(--as: the one named, under another name; printed when done)
--native-sizes: comma-separated pixel sizes to render directly for Hyprcursor.

Fluent has animations from the dot to each shape and back. The cursorshape plugin
selects the return animation when the pointer leaves a shape.
"""
from io import BytesIO
import shutil
import struct
import sys
from pathlib import Path
from zipfile import ZipFile

from PIL import Image, ImageDraw

ICONS = Path.home() / ".local/share/icons"
SIZES = [24, 28, 32, 36, 40, 48, 56, 64, 72, 96]
HYPRCURSOR_SIZE = 64
SS = 4
FRAMES = 12

POINTER = ["default", "left_ptr", "arrow", "top_left_arrow", "right_ptr", "context-menu", "copy",
           "alias", "dnd-copy", "dnd-link", "dnd-move", "dnd-none", "dnd-no-drop", "no-drop",
           "not-allowed", "crossed_circle", "circle", "help", "question_arrow", "whats_this",
           "cell", "plus", "crosshair", "cross", "tcross", "vertical-text", "zoom-in", "zoom-out",
           "move", "fleur", "all-scroll", "size_all", "col-resize", "row-resize", "e-resize",
           "w-resize", "n-resize", "s-resize", "ne-resize", "nw-resize", "se-resize", "sw-resize",
           "ew-resize", "ns-resize", "nesw-resize", "nwse-resize", "size_hor", "size_ver",
           "size_bdiag", "size_fdiag", "sb_h_double_arrow", "sb_v_double_arrow", "h_double_arrow",
           "v_double_arrow", "left_side", "right_side", "top_side", "bottom_side",
           "top_left_corner", "top_right_corner", "bottom_left_corner", "bottom_right_corner",
           "split_h", "split_v", "grab", "openhand", "grabbing", "closedhand", "pencil", "X_cursor"]
HAND = ["pointer", "hand", "hand1", "hand2", "pointing_hand", "link"]
TEXT = ["text", "xterm", "ibeam"]
# Fluent's own shapes for names that are otherwise the plain dot
FLUENT = {"grab": ["grab", "openhand"],
          "grabbing": ["grabbing", "closedhand", "move", "fleur", "all-scroll", "size_all", "dnd-move"],
          "ew": ["ew-resize", "e-resize", "w-resize", "col-resize", "size_hor", "sb_h_double_arrow",
                 "h_double_arrow", "left_side", "right_side", "split_h"],
          "ns": ["ns-resize", "n-resize", "s-resize", "row-resize", "size_ver", "sb_v_double_arrow",
                 "v_double_arrow", "top_side", "bottom_side", "split_v"],
          "nwse": ["nwse-resize", "nw-resize", "se-resize", "size_fdiag", "top_left_corner", "bottom_right_corner"],
          "nesw": ["nesw-resize", "ne-resize", "sw-resize", "size_bdiag", "top_right_corner", "bottom_left_corner"],
          "no": ["not-allowed", "no-drop", "dnd-no-drop", "crossed_circle", "X_cursor"],
          "cross": ["crosshair", "cross", "tcross", "cell", "plus"],
          "help": ["help", "question_arrow", "whats_this"]}
WAIT = ["wait", "watch", "progress", "left_ptr_watch", "half-busy"]


def rgb(hexstr):
    h = hexstr.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def canvas(size):
    s = size * SS
    return Image.new("RGBA", (s, s)), s


def done(im, size):
    return im.resize((size, size), Image.LANCZOS)


def circle(d, c, r, **kw):
    d.ellipse((c - r, c - r, c + r, c + r), **kw)


def dot(size, accent, style, big=False):
    im, s = canvas(size)
    d = ImageDraw.Draw(im)
    c = s / 2
    if style == "dot":
        r = s * (0.2 if big else 0.13)
        circle(d, c, r + s * 0.035, fill=(10, 12, 16, 150))
        circle(d, c, r, fill=accent + (255,))
    else:
        r = s * (0.3 if big else 0.22)
        w = max(SS, round(s * 0.05))
        circle(d, c, r + w * 0.6, outline=(10, 12, 16, 120), width=w * 2)
        circle(d, c, r, outline=accent + (255,), width=w)
        circle(d, c, s * 0.045, fill=accent + (255,))
    return done(im, size)


def bar(size, accent):
    im, s = canvas(size)
    d = ImageDraw.Draw(im)
    c, h, w = s / 2, s * 0.32, s * 0.035
    d.rounded_rectangle((c - w - SS * 2, c - h - SS * 2, c + w + SS * 2, c + h + SS * 2), w + SS * 2, fill=(10, 12, 16, 150))
    d.rounded_rectangle((c - w, c - h, c + w, c + h), w, fill=accent + (255,))
    return done(im, size)


def spinner(size, accent, frame):
    im, s = canvas(size)
    d = ImageDraw.Draw(im)
    c, r, w = s / 2, s * 0.24, max(SS, round(s * 0.06))
    box = (c - r, c - r, c + r, c + r)
    d.ellipse(box, outline=accent + (60,), width=w)
    a = frame * 360 / FRAMES
    d.arc(box, a, a + 110, fill=accent + (255,), width=w)
    circle(d, c, s * 0.05, fill=accent + (255,))
    return done(im, size)


def blob(size, accent, w, h, fill, edge, extra=None, t=1, rot=0):
    im, s = canvas(size)
    d = ImageDraw.Draw(im)
    c, w, h, p = s / 2, w * s / 2, h * s / 2, SS * 2
    d.rounded_rectangle((c - w - p, c - h - p, c + w + p, c + h + p), min(w, h) + p, fill=(10, 12, 16, 110))
    d.rounded_rectangle((c - w, c - h, c + w, c + h), min(w, h), fill=accent + (fill,),
                        outline=accent + (edge,), width=max(SS, round(s * 0.03)))
    if extra:
        extra(d, s, c, accent, t)
    if rot:
        im = im.rotate(rot, Image.BICUBIC)
    return done(im, size)


def tri(d, s, x, y, ang, r, col):
    import math
    pts = [(x + r * math.cos(math.radians(ang + k)), y - r * math.sin(math.radians(ang + k))) for k in (0, 140, -140)]
    d.polygon(pts, fill=col)


def arrows(dirs, dist):
    # small triangles sliding out from the centre along the given angles
    def f(d, s, c, accent, t):
        if t <= 0:
            return
        import math
        for a in dirs:
            r = s * dist * t
            x, y = c + r * math.cos(math.radians(a)), c - r * math.sin(math.radians(a))
            tri(d, s, x, y, a, s * 0.085, (10, 12, 16, round(110 * t)))
            tri(d, s, x, y, a, s * 0.06, accent + (round(255 * t),))
    return f


def slash(d, s, c, accent, t):
    if t <= 0:
        return
    k, w = s * 0.17 * t, max(SS, round(s * 0.045))
    d.line((c - k, c + k, c + k, c - k), fill=accent + (round(255 * t),), width=w)


def cross(d, s, c, accent, t):
    if t <= 0:
        return
    k, g, w = s * 0.3 * t, s * 0.08, max(SS, round(s * 0.035))
    col = accent + (round(255 * t),)
    for a, b in ((1, 0), (0, 1)):
        d.line((c - k * a, c - k * b, c - g * a, c - g * b), fill=col, width=w)
        d.line((c + g * a, c + g * b, c + k * a, c + k * b), fill=col, width=w)


MORPH = 8
HOLD = 3600000
# (width, height, fill alpha, outlined) as fractions of the cursor size
# plus an optional decoration fading in and a rotation in degrees
SHAPES = {"dot": (0.2, 0.2, 255, False),
          "hand": (0.56, 0.56, 70, True),
          "text": (0.08, 0.6, 255, False),
          "grab": (0.34, 0.34, 70, True),
          "grabbing": (0.14, 0.14, 255, False, arrows((0, 90, 180, 270), 0.3)),
          "ew": (0.4, 0.12, 255, False, arrows((0, 180), 0.3)),
          "ns": (0.12, 0.4, 255, False, arrows((90, 270), 0.3)),
          "nwse": (0.4, 0.12, 255, False, arrows((0, 180), 0.3), -45),
          "nesw": (0.4, 0.12, 255, False, arrows((0, 180), 0.3), 45),
          "no": (0.44, 0.44, 40, True, slash),
          "cross": (0.08, 0.08, 255, False, cross),
          "help": (0.44, 0.44, 40, True, lambda d, s, c, a, t: d.text((c, c), "?", fill=a + (round(255 * t),),
                   anchor="mm", font_size=s * 0.34) if t > 0 else None)}


def outline_alpha(shape):
    return 255 if shape[3] else shape[2]


def morph(size, accent, frm, to, f):
    p = f / (MORPH - 1)
    returning = to == "dot"
    t = p * p * (3 - 2 * p) if returning else 1 - (1 - p) ** 3
    a, b = SHAPES[frm], SHAPES[to]
    lerp = lambda i: a[i] + (b[i] - a[i]) * t
    shape, amount = (a, 1 - t) if returning else (b, t)
    extra = shape[4] if len(shape) > 4 else None
    rotation = shape[5] * amount if len(shape) > 5 else 0
    edge = round(outline_alpha(a) * (1 - t) + outline_alpha(b) * t)
    return blob(size, accent, lerp(0), lerp(1), round(lerp(2)), edge, extra, amount, rotation)


POP = 10


def pop(size, accent, shape, f):
    # Swells fast and settles back; the last frame is the shape itself
    x = f / (POP - 1)
    k = 1 + 0.45 * (x / 0.3 if x < 0.3 else 1 - ((x - 0.3) / 0.7) ** 0.7) if x < 1 else 1
    b = SHAPES[shape]
    return blob(size, accent, b[0] * k, b[1] * k, b[2], outline_alpha(b), b[4] if len(b) > 4 else None, 1,
                b[5] if len(b) > 5 else 0)


def cursor_frames(draw, nframes, delay, last, sizes=SIZES):
    for size in sizes:
        for frame in range(nframes):
            duration = (last if last and frame == nframes - 1 else delay) if nframes > 1 else 0
            yield size, draw(size, frame), duration


def xcursor(frames):
    chunks = []
    for size, image, delay in frames:
        r, g, b, a = image.convert("RGBa").split()
        pixels = Image.merge("RGBA", (b, g, r, a)).tobytes()
        header = struct.pack("<9I", 36, 0xfffd0002, size, 1, size, size, size // 2, size // 2, delay)
        chunks.append((size, header + pixels))
    out = [struct.pack("<4sIII", b"Xcur", 16, 0x10000, len(chunks))]
    pos = 16 + 12 * len(chunks)
    for size, data in chunks:
        out.append(struct.pack("<III", 0xfffd0002, size, pos))
        pos += len(data)
    return b"".join(out + [d for _, d in chunks])


def hyprcursor(directory, names, frames):
    # One archive per shape. Aliases share the loaded frames in Hyprland.
    # Hyprcursor scales these frames to the output and reads every PNG when loading a theme.
    meta = ["resize_algorithm = bilinear", "hotspot_x = 0.5", "hotspot_y = 0.5"]
    meta.extend(f"define_override = {name}" for name in names[1:])
    with ZipFile(directory / f"{names[0]}.hlc", "w") as archive:
        for index, (size, image, delay) in enumerate(frames):
            filename = f"{index}.png"
            png = BytesIO()
            image.save(png, format="PNG", compress_level=1)
            archive.writestr(filename, png.getvalue())
            meta.append(f"define_size = {size}, {filename}, {delay}" if delay else
                        f"define_size = {size}, {filename}")
        archive.writestr("meta.hl", "\n".join(meta) + "\n")


def build(name, style, accent, native_sizes):
    tmp = ICONS / f".{name}.new"
    shutil.rmtree(tmp, ignore_errors=True)
    cur = tmp / "cursors"
    cur.mkdir(parents=True)
    if style == "fluent":
        native = tmp / "hyprcursors"
        native.mkdir()
        (tmp / "manifest.hl").write_text(f"name = {name}\ncursors_directory = hyprcursors\n")
        rest = [n for n in POINTER if not any(n in v for v in FLUENT.values())]
        shapes = [("hand", HAND), ("text", TEXT)] + list(FLUENT.items())
        groups = [(rest + ["return_" + n for n in rest + WAIT], lambda s, f: morph(s, accent, "dot", "dot", 0), 1, 0, None)]
        for shape, names in shapes:
            groups.append((names, lambda s, f, shape=shape: morph(s, accent, "dot", shape, f), MORPH, 16, HOLD))
            groups.append((["return_" + n for n in names],
                           lambda s, f, shape=shape: morph(s, accent, shape, "dot", f), MORPH, 16, HOLD))
        # pop_<name>: the press bounce, set by the cursorshape Hyprland plugin
        groups += [(["pop_" + n for n in names], lambda s, f, shape=shape: pop(s, accent, shape, f), POP, 16, HOLD)
                   for shape, names in [("dot", rest)] + shapes]
    else:
        groups = [(POINTER, lambda s, f: dot(s, accent, style), 1, 0, None),
                  (HAND, lambda s, f: dot(s, accent, style, big=True), 1, 0, None),
                  (TEXT, lambda s, f: bar(s, accent), 1, 0, None)]
    groups += [(WAIT + (["pop_" + n for n in WAIT] if style == "fluent" else []),
                lambda s, f: spinner(s, accent, f), FRAMES, 60, None)]
    for names, draw, count, delay, last in groups:
        frames = list(cursor_frames(draw, count, delay, last))
        (cur / names[0]).write_bytes(xcursor(frames))
        for n in names[1:]:
            (cur / n).symlink_to(names[0])
        if style == "fluent":
            hyprcursor(native, names, cursor_frames(draw, count, delay, last, native_sizes))
    (tmp / "index.theme").write_text(f"[Icon Theme]\nName={name}\nComment=Rice {style} cursor\n")
    final = ICONS / name
    old = ICONS / f".{name}.old"
    shutil.rmtree(old, ignore_errors=True)
    if final.exists():
        final.rename(old)
    tmp.rename(final)
    shutil.rmtree(old, ignore_errors=True)


if __name__ == "__main__":
    accent = rgb(sys.argv[1] if len(sys.argv) > 1 else "#33ccff")
    args = sys.argv[2:]
    alias = args[args.index("--as") + 1] if "--as" in args else None
    native_sizes = [HYPRCURSOR_SIZE]
    if "--native-sizes" in args:
        native_sizes = sorted({int(size) for size in args[args.index("--native-sizes") + 1].split(",")})
    only = [a for a in args if a.startswith("Rice-")]
    for name, style in [("Rice-Dot", "dot"), ("Rice-Ring", "ring"), ("Rice-Fluent", "fluent")]:
        if not only or name in only:
            build(alias or name, style, accent, native_sizes)
            print(alias or name, flush=True)
