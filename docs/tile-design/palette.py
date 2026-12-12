"""K1073 colour pass: four modes (bold light, bold dark, quiet light, quiet dark) on one stated harmony.

Harmony: complementary with a split. The logo's teal (hue about 183) and red-orange (about 14) sit 169 degrees
apart, a near-complement. Amber (about 37) is the third colour, 23 degrees from the orange: a split-complement
triad (teal, orange, amber). Neutrals lean warm in light (cream, hue about 35) and toward the logo's basalt in dark
(hue about 280, low saturation), so the three hues are the only saturated colours on the page.
Bold: the three hues fill whole tiles. Quiet: tiles are neutral and the hues appear only as an icon chip and the
small displays. Dark modes use deep, saturated fills (about the same lightness for all three), not light tints.
Every pair below is checked at WCAG 2.2 AA (4.5:1 text, 3:1 large text, controls and icons): see report()."""

def lum(h):
    c = [int(h[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    c = [x / 12.92 if x <= .03928 else ((x + .055) / 1.055) ** 2.4 for x in c]
    return .2126 * c[0] + .7152 * c[1] + .0722 * c[2]

def cr(a, b):
    x, y = lum(a), lum(b)
    return (max(x, y) + .05) / (min(x, y) + .05)

CREAM, BASALT = "#F5EBDD", "#2A282C"
LOGO = {"orange": "#E4572E", "teal": "#1C8C92", "amber": "#F2A541"}

# name -> variables. tt/ta/tr: tile fill (bold); aT/aA/aR: accent chip (quiet); x = text on it.
MODES = {
 "bold-dark": dict(bg="#131115", sf="#1E1C22", ink="#F5EBDD", mu="#BDB3B8", bd="#3A363E", ctl="#A79EA6", link="#7FD3D8",
    tt="#0E7C86", ttx="#FFFFFF", ta="#A85F00", tax="#FFFFFF", tr="#C93E19", trx="#FFFFFF", tbf="#FFFFFF", tbt="#1B191D", st="#2A282C", stx="#F5EBDD",
    bf="#F5EBDD", bt="#1B191D", pill="#2E2B33", onpill="#F5EBDD"),
 "bold-light": dict(bg="#F6EFE4", sf="#FFFDF8", ink="#2A282C", mu="#5C5560", bd="#DDD0BD", ctl="#6E655C", link="#0B5C63",
    tt="#0E7C86", ttx="#FFFFFF", ta="#A85F00", tax="#FFFFFF", tr="#C93E19", trx="#FFFFFF", tbf="#FFFFFF", tbt="#1B191D", st="#2A282C", stx="#F5EBDD",
    bf="#FFFDF8", bt="#2A282C", pill="#E9DECD", onpill="#2A282C"),
 "quiet-dark": dict(bg="#131115", sf="#1E1C22", ink="#F5EBDD", mu="#BDB3B8", bd="#3A363E", ctl="#A79EA6", link="#7FD3D8",
    aT="#52C0C7", aTx="#10181A", aA="#F2A541", aAx="#1B1304", aR="#F0845F", aRx="#1F0D07", st="#1E1C22", stx="#F5EBDD",
    bf="#1E1C22", bt="#F5EBDD", pill="#2E2B33", onpill="#F5EBDD"),
 "quiet-light": dict(bg="#F6EFE4", sf="#FFFDF8", ink="#2A282C", mu="#5C5560", bd="#DDD0BD", ctl="#6E655C", link="#0B5C63",
    aT="#0B5C63", aTx="#FFFFFF", aA="#9A5B00", aAx="#FFFFFF", aR="#A8310F", aRx="#FFFFFF", st="#FFFDF8", stx="#2A282C",
    bf="#FFFDF8", bt="#2A282C", pill="#E9DECD", onpill="#2A282C"),
}

def pairs(m, v):
    """(label, foreground, background, needed ratio)"""
    p = [("Page text", v["ink"], v["bg"], 4.5), ("Muted text", v["mu"], v["bg"], 4.5), ("Link", v["link"], v["bg"], 4.5),
         ("Tile text", v["ink"], v["sf"], 4.5), ("Muted text on tile", v["mu"], v["sf"], 4.5),
         ("Control outline", v["ctl"], v["sf"], 3.0), ("Control outline on page", v["ctl"], v["bg"], 3.0),
         ("Tile edge", v["bd"], v["bg"], 1.0)]
    p = [q for q in p if q[0] != "Tile edge"]
    if m.startswith("bold"):
        p += [("Teal tile text", v["ttx"], v["tt"], 4.5), ("Amber tile text", v["tax"], v["ta"], 4.5), ("Orange tile text", v["trx"], v["tr"], 4.5),
              ("Button text on button", v["bt"], v["bf"], 4.5), ("Button on teal tile", v["tbf"], v["tt"], 3.0),
              ("Button on amber tile", v["tbf"], v["ta"], 3.0), ("Button text on tile button", v["tbt"], v["tbf"], 4.5), ("Button on orange tile", v["tbf"], v["tr"], 3.0),
              ("Status tile text", v["stx"], v["st"], 4.5), ("Tile on page, teal", v["tt"], v["bg"], 1.0)]
        p = [q for q in p if q[3] > 1.0]
    else:
        p += [("Teal chip glyph", v["aTx"], v["aT"], 4.5), ("Amber chip glyph", v["aAx"], v["aA"], 4.5), ("Orange chip glyph", v["aRx"], v["aR"], 4.5),
              ("Teal chip on tile", v["aT"], v["sf"], 3.0), ("Amber chip on tile", v["aA"], v["sf"], 3.0), ("Orange chip on tile", v["aR"], v["sf"], 3.0)]
    return p

def report():
    out = {}
    for m, v in MODES.items():
        out[m] = [(l, f, b, round(cr(f, b), 2), need, cr(f, b) >= need) for l, f, b, need in pairs(m, v)]
    return out

if __name__ == "__main__":
    for m, rows in report().items():
        print(m)
        for l, f, b, r, need, ok in rows:
            print(f"  {'ok ' if ok else 'FAIL'} {l:26} {f} on {b}  {r}  (need {need})")


def _mix(a, b, t):
    a = a.lstrip("#"); b = b.lstrip("#")
    return "#" + "".join(f"{round(int(a[i:i+2], 16) * (1 - t) + int(b[i:i+2], 16) * t):02X}" for i in (0, 2, 4))


def _st(bg, fg, away=False):
    """Sub-tile fills. Bold tiles sit near the contrast limit, so their sub-tiles shift away from the text color (never toward it)."""
    if away:
        t = "#000000" if sum(int(fg.lstrip("#")[i:i+2], 16) for i in (0, 2, 4)) > sum(int(bg.lstrip("#")[i:i+2], 16) for i in (0, 2, 4)) else "#FFFFFF"
        return f"--stbg:{_mix(bg, t, .12)};--stbg2:{_mix(bg, t, .22)};--stbd:{_mix(bg, fg, .6)};"
    return f"--stbg:{_mix(bg, fg, .12)};--stbg2:{_mix(bg, fg, .22)};--stbd:{_mix(bg, fg, .6)};"


def mode_css(m):
    v = MODES[m]; bold = m.startswith("bold")
    c = f"html body[class]{{--bg:{v['bg']};--sf:{v['sf']};--ink:{v['ink']};--mu:{v['mu']};--bd:{v['bd']};--ctl:{v['ctl']};--link:{v['link']};background:{v['bg']};color:{v['ink']};--pill:{v['pill']};--onpill:{v['onpill']}}}\n"
    c += f".btn{{background:{v['bf']};color:{v['bt']};border:2px solid {v['ctl']}}}\n"
    if bold:
        for cls, bg, fg in (("teal", v["tt"], v["ttx"]), ("brown", v["ta"], v["tax"]), ("rust", v["tr"], v["trx"]), ("basalt", v["st"], v["stx"])):
            c += f".tile.{cls}{{background:{bg};color:{fg};border-color:{bg};--tink:{fg};--teal:{bg};--avbg:{fg};--avfg:{bg};{_st(bg, fg, True)}}}\n"
            c += f".tile.{cls} .btn{{background:{v['tbf']};color:{v['tbt']};border-color:{v['tbf']}}}\n.tile.{cls} .mu,.tile.{cls} .lab{{color:inherit}}\n"
            c += f".tile.{cls} .ico{{background:{fg};color:{bg};border-color:{fg}}}\n"
    else:
        for cls, a, ax in (("teal", v["aT"], v["aTx"]), ("brown", v["aA"], v["aAx"]), ("rust", v["aR"], v["aRx"]), ("basalt", v["sf"], v["ink"])):
            c += f".tile.{cls}{{background:{v['sf']};color:{v['ink']};border-color:{v['bd']};--tink:{v['ink']};--avbg:{a};--avfg:{ax};{_st(v['sf'], v['ink'])}}}\n"
            c += f".tile.{cls} .ico{{background:transparent;color:{a};border-color:{a}}}\n"
        c += f".tile.basalt .ico{{background:transparent;color:{v['aT']};border-color:{v['aT']}}}\n.tile.basalt .btn{{border-color:{v['ctl']}}}\n"
    c += (".tile .input{background:#FFFFFF;color:#1B191D;border:2px solid #FFFFFF}\n" if bold else f".tile .input{{background:{v['bg']};color:{v['ink']};border:2px solid {v['ctl']}}}\n")
    rb, rf = (v["tt"], v["ttx"]) if bold else (v["aT"], v["aTx"])
    c += f".pill.run{{background:{rb};color:{rf};border-color:{rb}}}\n"
    c += ".av{width:44px;height:44px;border-radius:50%;display:grid;place-items:center;font-weight:700;background:var(--avbg);color:var(--avfg);font-size:20px}\n"
    return c
