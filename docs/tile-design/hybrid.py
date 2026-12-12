#!/usr/bin/env python3
"""K1073 hybrid direction: Door's big plain tiles on Board's live grid. Calm words: one word per tile label,
short plain sentences, no idioms, nothing to translate that a number or a date can say.
Type is pairing D: Lilita One title, Lexend headings, body, labels and buttons, Atkinson numbers.
Run: GM_CHROME_TIMEOUT=300 python3 hybrid.py --out <dir>"""
import argparse, json, pathlib, re, html as htmllib, sys
sys.path.insert(0, str(pathlib.Path(__file__).parent))
import build, theme, directions as D, palette as PAL
from directions import I, ATK, TORT

LEX = pathlib.Path("~/Code/ExtantApe/interwebs/game/art/ui/fonts/Lexend-Variable.ttf").expanduser()
WM = pathlib.Path("~/Code/ExtantApe/ops/brand/gilamonster-wordmark").expanduser()


ACTION_ICON = {"Stop": "stop", "Restart": "restart", "Back up": "download", "Change": "edit", "Change schedule": "edit", "Set memory": "edit", "Set Java": "edit", "Set port": "edit", "Set updates": "edit", "Remove player": "minus", "Restore backup": "undo", "Add player": "plus", "Add": "plus", "Remove": "minus", "Restore": "undo", "Update": "download"}
NAV = {"See players", "See backups", "See plugins", "See worlds", "See settings", "Open console", "Packmule settings", "BlueMapMini settings", "Sheriff settings"}   # moves to another screen: caret on the right. Actions: standard icon on the left.


def btn(label, cls=""):
    if cls == "back":
        return f'<span class="btn back" data-label="{label}">{I("back", 20)}{label}</span>'
    if label in NAV:
        return f'<span class="btn nav" data-label="{label}">{label}{I("chev", 20)}</span>'
    ic = I(ACTION_ICON[label], 20) if label in ACTION_ICON else ""
    return f'<span class="btn {cls}" data-label="{label}">{ic}{label}</span>'


def wordmark():
    import importlib.util
    spec = importlib.util.spec_from_file_location("px", WM / "pixel.py"); px = importlib.util.module_from_spec(spec); spec.loader.exec_module(px)
    return px.svg("square", "col", bold=True, cw=1.25, ew=0.2).replace("<svg ", '<svg height="26" ')


def top():
    return ('<div class="top"><img src="{ICON}" alt="">' + wordmark() +
            '<span class="sp"></span><span class="srv">Made-up Server</span><span class="pill run">Running</span></div>')


def back():
    return f'<div class="backrow">{btn("Home", "back")}</div>'


CSS = D.CSS + """
body,.btn,.chip,.pill,h1,h2,.lab{font-family:'Lexend',system-ui,sans-serif}
h1,h2{font-weight:700;letter-spacing:0}
h1{font-size:44px} h2{font-size:26px}
.btn,.pill{font-weight:700}
.lab{font-weight:600;text-transform:none;letter-spacing:0;font-size:16px}
.val,.num,.input{font-family:%s;font-variant-numeric:tabular-nums}
.bigv{font:600 60px/1 %s;font-variant-numeric:tabular-nums}
.vl{display:flex;align-items:baseline;flex-wrap:wrap;column-gap:12px}.unit{font:600 19px/1.2 'Lexend',sans-serif}
.btn.nav{justify-content:space-between}
.wrap{padding:20px 28px 28px;gap:16px}.grid{gap:16px}.tile{padding:22px;gap:10px}.backrow{padding:16px 28px 0}
.ptile{min-height:0;justify-content:flex-start;gap:14px}.ptile .btn{margin-top:auto}.ptile>div:nth-child(2){flex:1}
.tile .ico{width:48px;height:48px;border-radius:14px}.top{padding-top:12px;padding-bottom:12px}
.ptile .head{display:flex;align-items:center;gap:14px}
.ptile h2{font-size:28px}
.top svg{display:block}
""" % (ATK, ATK)

VIZ = """
.vseg{display:flex;gap:3px;margin-top:12px;width:100%}.vseg i{flex:1;height:16px;border-radius:3px;background:currentColor}.vseg i.o{opacity:.22}
.vbars{display:flex;align-items:flex-end;gap:5px;height:40px;margin-top:12px}.vbars i{width:14px;border-radius:3px 3px 0 0;background:currentColor}.vbars i.o{opacity:.22}
.vavs{display:flex;margin-top:12px}.vavs{gap:6px}.vavs b{width:36px;height:36px;border-radius:50%;display:grid;place-items:center;font:700 17px 'Lexend',sans-serif;border:3px solid currentColor}
.vavs b.o{border-style:dashed;opacity:.4}
.vchips{display:flex;gap:6px;margin-top:12px}.vchips i{width:26px;height:26px;border-radius:5px;background:currentColor}.vchips i:nth-child(2){opacity:.7}.vchips i:nth-child(3){opacity:.45}
.vmap{display:grid;grid-template-columns:repeat(10,11px);grid-auto-rows:11px;gap:2px;margin-top:12px}.vmap i{background:currentColor;opacity:.3;border-radius:1px}.vmap i.m{opacity:.6}.vmap i.p{opacity:1;outline:2px solid currentColor;outline-offset:1px}
.vprompt{font:600 20px/1.2 'Atkinson Hyperlegible Next',monospace;margin-top:12px}.vprompt u{text-decoration:none;display:inline-block;width:10px;height:20px;background:currentColor;vertical-align:-3px;margin-left:3px}
.flag{display:inline-flex;align-items:center;gap:8px;margin-top:12px;font-weight:700;font-size:16px}.flag i{width:14px;height:14px;border-radius:50%;background:currentColor}
.vpip{display:flex;gap:6px;margin-top:12px}.vpip i{width:18px;height:18px;border-radius:50%;background:currentColor}.vpip i.o{opacity:.22}.vpip i.u{background:transparent;border:3px solid currentColor}
"""
CSS += VIZ
CSS += """
.sts.two{grid-template-columns:1fr 1fr}
.sts{display:grid;grid-template-columns:repeat(auto-fit,minmax(104px,1fr));gap:8px;margin-top:12px}
.st{border-radius:12px;padding:9px 12px;background:var(--stbg);border:2px solid var(--stbd);display:flex;flex-direction:column;gap:2px;min-width:0}
.st .k{font:600 15px/1.2 'Lexend',sans-serif}
.st .v{font:700 24px/1.15 __ATK__;font-variant-numeric:tabular-nums}
.st.empty{border-style:dashed;background:transparent}
.st.up{border-width:3px;border-color:currentColor;background:var(--stbg2)}
.st.row{flex-direction:row;align-items:center;gap:12px;padding:8px 12px}
.st .grow{flex:1;font-size:21px;font-weight:700}
.st .kids{margin-top:8px;display:flex;align-items:center;gap:12px;border-radius:10px;padding:8px 12px;background:var(--stbg);border:2px solid var(--stbd)}
.stack{display:flex;flex-direction:column;gap:8px;margin-top:12px}
""".replace("__ATK__", ATK)


def seg(n, total):
    return '<div class="vseg" aria-hidden="true">' + "".join('<i></i>' if k < n else '<i class="o"></i>' for k in range(total)) + '</div>'


def bars(vals, hi=None):
    m = max(vals)
    return '<div class="vbars" aria-hidden="true">' + "".join(f'<i style="height:{max(6, round(40 * v / m))}px"></i>' if v else '<i class="o" style="height:6px"></i>' for v in vals) + '</div>'


def avs(names, slots):
    a = "".join(f'<b><span>{n[0]}</span></b>' for n in names) + '<b class="o"></b>' * (slots - len(names))
    return f'<div class="vavs" aria-hidden="true">{a}</div>'


def pip(n, total, upd=0):
    return '<div class="vpip" aria-hidden="true">' + "".join('<i class="u"></i>' if k < upd else '<i></i>' if k < n else '<i class="o"></i>' for k in range(total)) + '</div>'


def chips(n):
    return '<div class="vchips" aria-hidden="true">' + '<i></i>' * n + '</div>'


def minimap():
    rows = ["mmmmmmmmmm", "mm.mmmm.mm", "m..mmmm..m", "m.mm.pmm.m", "mm..mmm.mm", "mmmmmmmmmm"]
    cells = "".join('<i class="p"></i>' if c == "p" else '<i class="m"></i>' if c == "m" else '<i></i>' for r in rows for c in r)
    return f'<div class="vmap" aria-hidden="true">{cells}</div>'


def vline(value, unit=""):
    if not value:
        return ""
    u = f'<span class="unit">{unit}</span>' if unit else ""
    return f'<div class="vl"><span class="bigv">{value}</span>{u}</div>'


def st(k, v="", cls=""):
    return f'<div class="st {cls}"><span class="k">{k}</span>' + (f'<span class="v">{v}</span>' if v else '') + '</div>'


def sts(*items):
    """Sub-tiles inside a tile. They share the row and wrap by their count; with none, one dashed empty tile says so."""
    return '<div class="sts">' + ("".join(items) if items else st("Nobody yet", "", "empty")) + '</div>'


def ptile(cls, icon, label, value, button, span=1, sub="", viz=""):
    s = ""
    return (f'<div class="tile ptile {cls}" style="grid-column:span {span}"><div class="head"><span class="ico">{I(icon, 28)}</span><h2>{label}</h2></div>'
            f'<div>{vline(value, sub)}{viz}</div>{btn(button)}</div>')


def home():
    return top() + f"""<div class="wrap"><div class="grid" style="grid-template-columns:repeat(3,1fr)">
<div class="tile basalt ptile" style="grid-column:span 3;flex-direction:row;align-items:center;gap:28px;min-height:0">
 <div style="flex:1"><div class="lab">Server</div><h1>Running</h1></div>
 <div style="width:310px">{vline("20", "ticks per second")}{seg(10, 10)}</div>
 <div style="width:350px">{vline("2.1 GB", "of 4 GB memory")}{seg(5, 10)}</div>
 <div class="row" style="flex-wrap:nowrap;flex-shrink:0">{btn("Stop")}{btn("Restart")}</div></div>
{ptile("teal","shield","Players","3",  "See players", sub="online", viz=sts(st("Alex","42 min"),st("Mossy","17 min"),st("Riley","5 min")))}
{ptile("brown","box","Backups","14:40","See backups", sub="last backup", viz=sts(st("Size","1.2 GB"),st("Kept","14"),st("Next","18:00")))}
{ptile("rust","puzzle","Plugins","1","See plugins", sub="update ready", viz=sts(st("Packmule","0.3.1"),st("BlueMapMini","0.5.1","up"),st("Sheriff","0.2.0"),st("Preflight","0.4.2")).replace("sts\"","sts two\"",1))}
{ptile("teal","globe","Worlds","3","See worlds", sub="loaded", viz=sts(st("Overworld","2"),st("Nether","1"),st("End","0","empty")))}
{ptile("brown","gear","Settings","4 GB","See settings", sub="memory", viz=seg(4, 8))}
{ptile("rust","term","Console","","Open console", viz='<div class="sts">'+st("Last line","&gt; ready")+'</div>')}
</div></div>{D.keys()}"""


def players():
    online = '<div class="stack">' + "".join(f'<div class="st row"><span class="av">{n[0]}</span><span class="grow">{n}</span><span class="val">{m}</span></div>' for n, m, c in [("Alex", "42 min", ""), ("Mossy", "17 min", "b"), ("Riley", "5 min", "c")]) + '</div>'
    allowed = '<div class="stack">' + "".join(f'<div class="st row"><span class="grow">{n}</span>{btn("Remove player")}</div>' for n in ["Alex", "Mossy", "Riley", "Sam"]) + '</div>'
    return top() + back() + f"""<div class="wrap"><h1>Players</h1>
<div class="grid" style="grid-template-columns:repeat(2,1fr);align-items:stretch">
<div class="tile teal" style="grid-column:1;grid-row:1"><div class="head" style="display:flex;align-items:center;gap:14px"><span class="ico">{I("shield", 26)}</span><h2>Online</h2></div>{online}</div>
<div class="tile brown" style="grid-column:2;grid-row:1"><div class="head" style="display:flex;align-items:center;gap:14px"><span class="ico">{I("people", 26)}</span><h2>Allowed</h2></div>{allowed}</div>
<div class="tile rust" style="grid-column:1 / span 2;grid-row:2;flex-direction:row;align-items:flex-end;gap:24px"><div class="head" style="display:flex;align-items:center;gap:14px;align-self:center"><span class="ico">{I("plus", 26)}</span><h2>Add</h2></div><div style="flex:1"><div class="lab">Minecraft name</div>
<div class="input" style="border-radius:12px;padding:12px 16px;font-size:20px;margin-top:6px">Jordan</div></div><div>{btn("Add player")}</div></div>
</div></div>{D.keys()}"""


def backups():
    rows = '<div class="stack">' + "".join(f'<div class="st row"><span class="val grow">{t}</span><span class="val">{s}</span>{btn("Restore backup")}</div>' for t, s in [("Today 14:40", "1.2 GB"), ("Today 11:05", "1.2 GB"), ("Yesterday 21:12", "1.1 GB")]) + '</div>'
    return top() + back() + f"""<div class="wrap"><h1>Backups</h1>
<div class="grid" style="grid-template-columns:repeat(3,1fr)">
<div class="tile teal ptile" style="grid-column:span 2"><div class="head"><span class="ico">{I("box", 26)}</span><h2>Latest</h2></div><div>{vline("Today 14:40", "")}{sts(st("Size","1.2 GB"),st("Kept","14"),st("Next","18:00"))}</div>{btn("Back up")}</div>
<div class="tile rust ptile"><div class="head"><span class="ico">{I("clock", 26)}</span><h2>Schedule</h2></div><div>{vline("Auto", "")}{sts(st("Every","4 hours"))}</div>{btn("Change schedule")}</div>
<div class="tile brown" style="grid-column:span 3"><div class="head"><span class="ico">{I("clock", 26)}</span><h2>Earlier</h2></div>{rows}</div></div></div>{D.keys()}"""


def settings():
    items = [("Memory", "4 GB"), ("Java", "25"), ("Port", "25565"), ("Updates", "Auto")]
    viz = {"Memory": seg(4, 8)}
    ic = {"Memory": "gear", "Java": "flask", "Port": "link", "Updates": "refresh"}
    t = "".join(f'<div class="tile ptile teal"><div class="head"><span class="ico">{I(ic[a], 26)}</span><h2>{a}</h2></div><div>{vline(b, "")}{viz.get(a, "")}</div>{btn("Set " + a.lower() if a != "Java" else "Set Java")}</div>' for a, b in items)
    pl = [("Packmule", "3", "packs sent", chips(3)), ("BlueMapMini", "On", "map", minimap()), ("Sheriff", "4", "players allowed", avs(["Alex","Mossy","Riley","Sam"], 6))]
    p = "".join(f'<div class="tile ptile brown"><div class="head"><span class="ico">{I("puzzle", 26)}</span><h2>{a}</h2></div><div>{vline(b, c)}{v}</div>{btn(a + " settings")}</div>' for a, b, c, v in pl)
    return top() + back() + f"""<div class="wrap"><h1>Settings</h1><div class="grid" style="grid-template-columns:repeat(4,1fr)">{t}</div>
<h2>Plugins</h2><div class="grid" style="grid-template-columns:repeat(3,1fr)">{p}</div></div>{D.keys()}"""


def plugins():
    rows = [("Packmule", "0.3.1", "", ""), ("BlueMapMini", "0.5.0", "0.5.1", "Update"), ("Sheriff", "0.2.0", "", ""), ("Preflight", "0.4.2", "", "")]
    r = '<div class="stack">' + "".join(f'<div class="st{" up" if u else ""}"><div class="row"><span class="grow">{n}</span><span class="val">{v}</span>' + ('' if u else '<span class="status">Current</span>') + '</div>'
                + (f'<div class="kids"><span class="k grow">Update ready</span><span class="val">{v} to {u}</span>{btn(b)}</div>' if u else '') + '</div>' for n, v, u, b in rows) + '</div>'
    return top() + back() + f"""<div class="wrap"><h1>Plugins</h1>
<div class="tile teal"><div class="head" style="display:flex;align-items:center;gap:14px"><span class="ico">{I("puzzle", 26)}</span><h2>Installed</h2></div>{r}</div></div>{D.keys()}"""


SCREENS = {"home": ("Home", home), "players": ("Players", players), "backups": ("Backups", backups), "plugins": ("Plugins", plugins), "settings": ("Settings", settings)}


MODE_ORDER = ["bold-dark", "quiet-dark", "bold-light", "quiet-light"]


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--out", required=True); a = ap.parse_args()
    out = pathlib.Path(a.out).expanduser(); (out / "img").mkdir(parents=True, exist_ok=True); (out / "html").mkdir(exist_ok=True)
    tokens = build.KIT / "kit" / "themes-tokens.json"; fonts = build.KIT / "fonts"
    icon = "file://" + str(build.KIT / "icon-1024.png")
    faces = f"@font-face{{font-family:'Atkinson Hyperlegible Next';src:url('file://{TORT}/atkinsonhyperlegiblenext/AtkinsonHyperlegibleNext[wght].ttf');font-weight:200 800}}@font-face{{font-family:'Lexend';src:url('file://{LEX}');font-weight:100 900}}"
    res = {}
    for sk, (label, fn) in SCREENS.items():
        body = fn().replace("{ICON}", icon)
        for mode in MODE_ORDER:
            dark = mode.endswith("dark"); name = f"hybrid-{sk}-{mode}"
            f = out / "html" / f"{name}.html"
            f.write_text(f'<!doctype html><html lang="en"><meta charset="utf-8"><title>{name}</title><style>{theme.css(tokens, fonts, dark, False)}{faces}{CSS}{PAL.mode_css(mode)}</style><body class="{"dark" if dark else "light"}">{body}{build.CHECK_JS}</body></html>')
            base = ["--virtual-time-budget=4000"]
            r = build.chrome(base + ["--window-size=1280,900", "--dump-dom", f"file://{f}"])
            info = json.loads(htmllib.unescape(re.search(r'<pre id="m"[^>]*>(.*?)</pre>', r.stdout, re.S).group(1)))
            build.chrome(base + [f"--window-size=1280,{info['h']}", "--force-device-scale-factor=2", f"--screenshot={out}/img/{name}.png", f"file://{f}"])
            res[name] = info
            print(name, info["h"], "min", info["minRatio"], "text", len(info["bad"]), "control", len(info["lowControl"]), "small", len(info["small"]), flush=True)
    (out / "checks.json").write_text(json.dumps(res, indent=1))
    css = open(pathlib.Path(__file__).with_name("page.css")).read() + ".pair{display:grid;grid-template-columns:1fr 1fr;gap:16px}@media(max-width:760px){.pair{grid-template-columns:1fr}}"
    MN = {"bold-dark": "Bold, dark", "quiet-dark": "Quiet, dark", "bold-light": "Bold, light", "quiet-light": "Quiet, light"}
    figs = "".join(f'<h3>{l}</h3><div class="pair">' + "".join(f'<figure><figcaption>{MN[m]}</figcaption><img alt="{l}, {MN[m].lower()}" src="img/hybrid-{k}-{m}.png"></figure>' for m in MODE_ORDER) + '</div>' for k, (l, _) in SCREENS.items())
    tabs = ""
    for m, rows in PAL.report().items():
        tabs += f"<h3>{MN[m]}</h3><table><tr><th>Pair</th><th>Colors</th><th>Ratio</th><th>Needs</th><th></th></tr>" + "".join(f"<tr><td>{l}</td><td>{f} on {b}</td><td>{r}</td><td>{n}</td><td>{'pass' if ok else 'FAIL'}</td></tr>" for l, f, b, r, n, ok in rows) + "</table>"
    pal = f"""<section class="box"><h2>The color system</h2><p><b>Harmony:</b> split-complement. The logo's teal and red-orange sit about 170 degrees apart on the color wheel; amber is 23 degrees from the orange. Teal, orange and amber are the only saturated colors. Neutrals are warm cream in light and the logo's basalt in dark.</p>
<p><b>Bold</b> fills each tile with one of the three hues. <b>Quiet</b> keeps tiles neutral and uses the hues only on each tile's icon chip and its small display. Dark modes use deep fills of similar lightness, never pale tints, so no tile glares.</p>
<p>Standard: WCAG 2.2 AA. Text 4.5:1, controls and icons 3:1. Every pair below was computed, not eyeballed.</p>{tabs}</section>"""
    (out / "index.html").write_text(f"""<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>GilaMonster, Door and Board mixed</title><style>{css}table{{border-collapse:collapse;width:100%;font-size:14px}}td,th{{border-bottom:1px solid #ccc;padding:4px 8px;text-align:left}}</style></head><body><main>
<header style="display:grid;gap:12px"><div class="bar"></div><h1>GilaMonster, Door and Board mixed</h1>
<p class="lede">Four color modes on one harmony: bold and quiet, each in light and dark.</p></header>
<section class="box"><h2>How the words work</h2><ul>
<li>One word per tile. Buttons say what they do and to what: See players, Restore backup, Set memory, Add player. No two buttons share a bare label like Open or Change.</li>
<li>Short plain sentences only where a word is not enough. No jokes, idioms or word play.</li>
<li>Numbers and times carry the meaning, so less text needs translating. Dates, times and sizes follow the device language.</li>
<li>No sentence is built from pieces (no "Add Jordan"), so each label can be translated alone. Words may grow 30 to 40 percent in German or Finnish; tiles wrap and grow.</li>
<li>Type is pairing D. The banner shows the pixel wordmark (option A).</li></ul></section>
{pal}
<section class="box">{figs}</section>
<section class="box"><h2>Checked, and not</h2><p>Contrast, control borders and 44 px tap size ran on every render (checks.json). Not tested: Dynamic Type, VoiceOver, focus order, Reduce Motion, real translations.</p></section>
</main></body></html>""")


if __name__ == "__main__":
    main()
