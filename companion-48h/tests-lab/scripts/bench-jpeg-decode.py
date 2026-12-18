#!/usr/bin/env python3
"""Guest JPEG decode proxy (companion-48h 续轮线C).

Sandbox PIL/libjpeg decode timing for synthetic code/photo windows at the
resolutions/quality the Mac host uses. This bounds the decode step that the
loopback bench (bench-stream-latency.mjs) deliberately excludes: a phone
browser decodes via its image pipeline (often hardware-assisted, plus
<img> paint/composite), so these numbers are a labelled proxy for order of
magnitude only — NOT phone numbers, NOT Mac ImageIO numbers.

Usage: python3 scripts/bench-jpeg-decode.py [--json] > results/jpeg-decode-proxy.json
"""
import io, json, math, random, statistics, sys, time
from PIL import Image, ImageDraw

def code_window(w, h, seed=1):
    rnd = random.Random(seed)
    img = Image.new('RGB', (w, h), (30, 30, 46)); d = ImageDraw.Draw(img)
    d.rectangle([0, 0, w, 28], fill=(45, 45, 66))
    d.rectangle([0, 28, int(w * 0.18), h], fill=(37, 37, 56))
    colors = [(200, 205, 220), (130, 170, 255), (255, 180, 120),
              (160, 230, 160), (255, 140, 160), (120, 220, 230)]
    lh = max(14, h // 42)
    for i in range((h - 40) // lh):
        y = 40 + i * lh; x = int(w * 0.20) + rnd.randint(0, 60)
        for _ in range(rnd.randint(3, 9)):
            seg = rnd.randint(18, 90)
            d.rectangle([x, y + 3, x + seg, y + lh - 6], fill=rnd.choice(colors))
            x += seg + rnd.randint(8, 20)
            if x > w - 40: break
    return img

def photo_window(w, h, seed=2):
    rnd = random.Random(seed)
    img = Image.new('RGB', (w, h)); px = img.load()
    for y in range(0, h, 4):
        for x in range(0, w, 4):
            c = (int(127 + 120 * math.sin(x / 90 + y / 140)),
                 int(127 + 110 * math.cos(y / 80)),
                 int(100 + 90 * math.sin((x + y) / 120)))
            for dy in range(4):
                for dx in range(4):
                    if x + dx < w and y + dy < h: px[x + dx, y + dy] = c
    d = ImageDraw.Draw(img)
    for _ in range(300):
        x, y = rnd.randint(0, w), rnd.randint(0, h); r = rnd.randint(4, 40)
        d.ellipse([x - r, y - r, x + r, y + r],
                  fill=(rnd.randint(0, 255), rnd.randint(0, 255), rnd.randint(0, 255)))
    return img

def pct(sorted_vals, p):
    if not sorted_vals: return 0.0
    idx = min(len(sorted_vals) - 1, max(0, math.ceil(p / 100 * len(sorted_vals)) - 1))
    return sorted_vals[idx]

def summarize(vals):
    s = sorted(vals)
    return {"count": len(s), "meanMs": round(statistics.mean(s), 3),
            "p50Ms": round(pct(s, 50), 3), "p95Ms": round(pct(s, 95), 3),
            "maxMs": round(s[-1], 3)}

rows = {}
for name, maker in [('code', code_window), ('photo', photo_window)]:
    for (w, h) in [(840, 664), (1280, 800), (1440, 900)]:
        img = maker(w, h)
        for q in [0.5, 0.62, 0.75]:
            buf = io.BytesIO(); img.save(buf, 'JPEG', quality=int(q * 100))
            data = buf.getvalue()
            enc, dec = [], []
            for _ in range(40):
                b = io.BytesIO(); t = time.perf_counter()
                img.save(b, 'JPEG', quality=int(q * 100))
                enc.append((time.perf_counter() - t) * 1000)
                t = time.perf_counter()
                out = Image.open(io.BytesIO(data)); out.load()
                dec.append((time.perf_counter() - t) * 1000)
            rows[f"{name} {w}x{h} q={q}"] = {
                "jpegBytes": len(data), "encode": summarize(enc), "decode": summarize(dec)}

result = {
    "kind": "jpeg-decode-proxy",
    "caveats": [
        "PIL/libjpeg on sandbox CPU; phone browser decode+paint not measured",
        "synthetic content denser than a real editor window (frame bytes biased large)",
    ],
    "rows": rows,
}
if '--json' in sys.argv:
    print(json.dumps(result, indent=2))
else:
    for k, v in rows.items():
        print(f"{k:24} {v['jpegBytes']:>7}B  enc p50 {v['encode']['p50Ms']:.2f}ms  "
              f"dec p50 {v['decode']['p50Ms']:.2f}ms p95 {v['decode']['p95Ms']:.2f}ms")
