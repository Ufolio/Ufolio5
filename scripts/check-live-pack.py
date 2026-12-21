#!/usr/bin/env python3
# Checks live/live.json before it's published (by the PushQuick workflow and by scripts/push-quick-local.sh):
# that every copy of Ufolio can read it, and that its version is above the published one in published.json.
import json, math, re, sys
# Swift's decoder, which every copy of Ufolio reads this with, refuses NaN and Infinity, and a whole pack it
# can't read is ignored everywhere without a word: so are they here.
def refuse(c): raise ValueError(f"{c} isn't allowed in the pack")
p = json.load(open("live/live.json"), parse_constant=refuse)
assert isinstance(p, dict), "the pack must be an object"
for k in ("text", "switches", "sites", "lists", "tuning"):
    assert isinstance(p.get(k, {}), dict), f"{k} must be an object, like {{}}"
for k in ("targeted", "announcements"):
    assert isinstance(p.get(k, []), list), f"{k} must be a list, like []"
v = p.get("version")
assert isinstance(v, int) and v > 0, "version must be a whole number above 0"
for k, t in (p.get("text") or {}).items():
    assert isinstance(t, str) and t.strip(), f"text {k} is empty"
    assert t.count("{") == t.count("}"), f"text {k} has unbalanced {{ }}"
    assert len(t) < 600, f"text {k} is too long"
for k, s in (p.get("switches") or {}).items():
    assert isinstance(s, bool), f"switch {k} must be true or false"
chans = {"stable", "beta", "experimental"}
def audience(a, where):
    if a is None: return
    assert isinstance(a, dict), f"{where}: audience must be an object"
    for k in ("minVersion", "maxVersion"):
        if k in a: assert isinstance(a[k], str) and re.fullmatch(r"\d+\.\d+\.\d+(-[a-z]+\.\d+)?", a[k]), f"{where}: {k} looks wrong"
    assert set(a.get("channels") or []) <= chans, f"{where}: channels are stable, beta, experimental"
# Each entry's type is checked before .get: anything else failed with an AttributeError, not a clear message.
for i, t in enumerate(p.get("targeted") or []):
    assert isinstance(t, dict), f"targeted {i} must be an object"
    assert isinstance(t.get("switch"), str) and isinstance(t.get("on"), bool), f"targeted {i} needs switch and on"
    audience(t.get("audience"), f"targeted {i}")
ids = set()
for a in p.get("announcements") or []:
    assert isinstance(a, dict), "every announcement must be an object"
    i = a.get("id"); assert isinstance(i, str) and i, "every announcement needs an id"
    assert i not in ids, f"announcement id {i} is used twice"; ids.add(i)
    for k in ("title", "detail"): assert isinstance(a.get(k), str) and a[k].strip(), f"announcement {i} needs {k}"
    assert a.get("color") in (None, "green", "amber", "blue"), f"announcement {i}: color is green, amber or blue"
    if "until" in a: assert isinstance(a["until"], str) and re.fullmatch(r"\d{4}-\d{2}-\d{2}", a["until"]), f"announcement {i}: until is YYYY-MM-DD"
    audience(a.get("audience"), f"announcement {i}")
# Ufolio2's feature names and v5's (both read this file while people move to v5).
feats = {"headStart", "forceField", "adWall", "autoPiP", "tabPreviews",
         "suggestions", "lookalike", "cleanLinks", "extensions", "sync"}
for host, f in (p.get("sites") or {}).items():
    # The last label may be punycode (xn--…), for internationalised domains.
    assert re.fullmatch(r"[a-z0-9.-]+\.(?:[a-z]+|xn--[a-z0-9-]+)", host), f"site {host} should be a plain host name"
    assert isinstance(f, dict), f"site {host} must be an object"
    assert set(f.get("off") or []) <= feats, f"site {host}: off holds {sorted(feats)}"
    assert f.get("userAgent") in (None, "chrome", "firefox"), f"site {host}: userAgent is chrome or firefox"
L = p.get("lists") or {}
for k in ("trackingTags", "protectedSites", "warmSites"):
    assert all(isinstance(x, str) and x for x in L.get(k) or []), f"lists.{k} must be words"
for e, u in (L.get("suggestions") or {}).items():
    assert isinstance(u, str) and u.startswith("https://") and "{query}" in u, f"lists.suggestions.{e} must be https with {{query}}"
    assert e in {"google", "duckduckgo", "bing", "brave", "ecosia"}, f"lists.suggestions.{e}: unknown search engine"
for b in L.get("starterBookmarks") or []:
    assert isinstance(b, dict), "starter bookmarks must be objects"
    assert isinstance(b.get("title"), str) and str(b.get("url", "")).startswith("https://"), "starter bookmarks need a title and an https url"
for k, n in (p.get("tuning") or {}).items():
    assert isinstance(n, (int, float)) and not isinstance(n, bool) and math.isfinite(n), f"tuning {k} must be a number"
live = json.load(open("published.json"))
if v <= live["version"]:
    print(f"::error::Raise \"version\" above {live['version']}: Ufolio only takes a newer pack."); sys.exit(1)
print(f"live pack version {v} looks good")
