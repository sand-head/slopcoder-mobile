#!/usr/bin/env python3
"""Embed the Kubai icon sprite as drawing instructions the app can render.

Reads assets/icons/kubai/sprite.svg — a byte-for-byte copy of the slopcoder
repo's src/SlopCoder.Web/wwwroot/icons/kubai/sprite.svg — and writes
Sources/SlopcoderCore/Icons/BundledKubaiIcons.swift: for each symbol, its fills
and strokes in paint order, each in one of the two tones (`ink`, the
foreground; `body`, the light tone the web draws through --kd-b), and the
groups the sprite wraps them in (a transform, a clip, and a mask reduced to the
shapes it cuts out). Path data is kept as the sprite writes it; the core parses
it (SVGPath.swift), where it is tested.

Anything in the sprite this does not understand stops the script rather than
being dropped: an icon drawn without a piece of itself is worse than none.

    scripts/embed-kubai-icons.py            # write the Swift file
    scripts/embed-kubai-icons.py --check    # exit 1 if it is out of date
"""

import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SPRITE = ROOT / "assets/icons/kubai/sprite.svg"
OUT = ROOT / "Sources/SlopcoderCore/Icons/BundledKubaiIcons.swift"
NS = "{http://www.w3.org/2000/svg}"
BODY = "var(--kd-b,color-mix(in srgb,currentColor 40%,#fff))"
MASK_GROUND = "M-2-2h20v20H-2z"


def fnv1a64(data: bytes) -> int:
    h = 0xCBF29CE484222325
    for b in data:
        h ^= b
        h = (h * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return h


def tag(el):
    return el.tag[len(NS):] if el.tag.startswith(NS) else el.tag


def swift_string(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def number(v):
    text = repr(float(v))
    return text[:-2] if text.endswith(".0") else text


def paint(value, where):
    if value is None or value == "none":
        return None
    if value == "currentColor":
        return ".ink"
    if value == BODY:
        return ".body"
    raise SystemExit(f"{where}: unknown paint {value!r}")


def transform(text, where):
    """translate(x y) and scale(s[ t]) in sequence → a b c d e f."""
    a, b, c, d, e, f = 1.0, 0.0, 0.0, 1.0, 0.0, 0.0
    for name, args in re.findall(r"(\w+)\(([^)]*)\)", text):
        nums = [float(x) for x in re.findall(r"-?(?:\d+\.?\d*|\.\d+)(?:e-?\d+)?", args)]
        if name == "translate":
            tx, ty = nums[0], nums[1] if len(nums) > 1 else 0.0
            e, f = a * tx + c * ty + e, b * tx + d * ty + f
        elif name == "scale":
            sx, sy = nums[0], nums[1] if len(nums) > 1 else nums[0]
            a, b, c, d = a * sx, b * sx, c * sy, d * sy
        else:
            raise SystemExit(f"{where}: unknown transform {name}")
    return [a, b, c, d, e, f]


def cap(v, where):
    return {"round": ".round", "butt": ".butt", "square": ".square", None: ".butt"}.get(v) or sys.exit(f"{where}: cap {v}")


def join(v, where):
    return {"round": ".round", "miter": ".miter", "bevel": ".bevel", None: ".miter"}.get(v) or sys.exit(f"{where}: join {v}")


KNOWN = {"d", "fill", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin", "transform", "mask", "clip-path"}


def collect_defs(symbol, where):
    masks, clips = {}, {}
    for el in symbol.iter():
        t = tag(el)
        if t == "mask":
            kids = list(el)
            if not kids or tag(kids[0]) != "path" or kids[0].get("fill") != "#fff" or kids[0].get("d") != MASK_GROUND:
                raise SystemExit(f"{where}: mask {el.get('id')} does not start with the white ground")
            cuts = []
            for k in kids[1:]:
                if tag(k) != "path":
                    raise SystemExit(f"{where}: mask {el.get('id')} holds a {tag(k)}")
                fill = k.get("fill", "#000")
                stroke = k.get("stroke")
                if fill not in ("#000", "none") or stroke not in (None, "#000"):
                    raise SystemExit(f"{where}: mask {el.get('id')} uses a grey")
                width = float(k.get("stroke-width", "1")) if stroke else 0.0
                cuts.append(
                    f"IconCut(path: {swift_string(k.get('d'))}, fills: {'true' if fill == '#000' else 'false'}, "
                    f"stroke: {number(width)}, cap: {cap(k.get('stroke-linecap'), where)}, join: {join(k.get('stroke-linejoin'), where)})"
                )
            masks[el.get("id")] = cuts
        elif t == "clipPath":
            paths = [k.get("d") for k in el if tag(k) == "path"]
            if len(paths) != len(list(el)):
                raise SystemExit(f"{where}: clip {el.get('id')} holds something other than paths")
            clips[el.get("id")] = paths
    return masks, clips


def ops(parent, masks, clips, where, inherited, depth):
    out = []
    pad = "    " * depth
    for el in parent:
        t = tag(el)
        if t == "defs":
            continue
        unknown = set(el.attrib) - KNOWN - ({"id"} if t == "g" else set())
        if unknown:
            raise SystemExit(f"{where}: {t} has {sorted(unknown)}")
        attrs = dict(inherited)
        for k in ("fill", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin"):
            if el.get(k) is not None:
                attrs[k] = el.get(k)
        if t == "path":
            d = el.get("d")
            # SVG's default fill is black, which neither tone is.
            if attrs.get("fill") is None:
                raise SystemExit(f"{where}: a path with no fill would be black")
            fill = paint(attrs["fill"], where)
            if fill:
                out.append(f"{pad}.fill({fill}, {swift_string(d)})")
            stroke = paint(attrs.get("stroke"), where)
            if stroke:
                out.append(
                    f"{pad}.stroke({stroke}, {swift_string(d)}, width: {number(attrs.get('stroke-width', '1'))}, "
                    f"cap: {cap(attrs.get('stroke-linecap'), where)}, join: {join(attrs.get('stroke-linejoin'), where)})"
                )
        elif t == "g":
            m = re.fullmatch(r"url\(#([^)]+)\)", el.get("mask", "")) if el.get("mask") else None
            c = re.fullmatch(r"url\(#([^)]+)\)", el.get("clip-path", "")) if el.get("clip-path") else None
            matrix = transform(el.get("transform"), where) if el.get("transform") else None
            cuts = masks[m.group(1)] if m else []
            clip = clips[c.group(1)] if c else []
            inner = ops(el, masks, clips, where, attrs, depth + 2)
            out.append(
                f"{pad}.group(IconGroup(\n"
                f"{pad}    transform: {'[' + ', '.join(number(x) for x in matrix) + ']' if matrix else 'nil'},\n"
                f"{pad}    clip: [{', '.join(swift_string(p) for p in clip)}],\n"
                f"{pad}    cuts: [{', '.join(cuts)}],\n"
                f"{pad}    ops: [\n" + ",\n".join(inner) + f"\n{pad}    ]\n{pad}))"
            )
        else:
            raise SystemExit(f"{where}: unknown element {t}")
    return out


def generate():
    data = SPRITE.read_bytes()
    root = ET.fromstring(data)
    entries = []
    for symbol in root:
        if tag(symbol) != "symbol":
            raise SystemExit(f"unexpected {tag(symbol)} at the top of the sprite")
        sid = symbol.get("id")
        if not sid.startswith("kubai-") or symbol.get("viewBox") != "0 0 16 16":
            raise SystemExit(f"{sid}: not a 16-grid Kubai symbol")
        name = sid[len("kubai-"):]
        masks, clips = collect_defs(symbol, name)
        body = ops(symbol, masks, clips, name, {}, 3)
        entries.append(f"        ({swift_string(name)}, [\n" + ",\n".join(body) + "\n        ]),")
    return (
        "// Generated by scripts/embed-kubai-icons.py from assets/icons/kubai/sprite.svg — do not edit.\n"
        "// Re-copy the sprite from the slopcoder repo and run the script; a test fails if this is stale.\n"
        "// The icons are Kubai Icons (MIT): assets/icons/kubai/LICENSE.\n\n"
        "extension KubaiIcons {\n"
        f"    /// FNV-1a 64 of the sprite these were read from.\n"
        f"    static let spriteHash: UInt64 = 0x{fnv1a64(data):016x}\n\n"
        "    static let table: [(name: String, ops: [IconOp])] = [\n" + "\n".join(entries) + "\n    ]\n}\n"
    )


def main():
    text = generate()
    if "--check" in sys.argv:
        if not OUT.exists() or OUT.read_text() != text:
            print(f"{OUT.relative_to(ROOT)} is out of date: run scripts/embed-kubai-icons.py", file=sys.stderr)
            sys.exit(1)
        return
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(text)
    print(f"wrote {OUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
