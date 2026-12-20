# Glide measurements

Hitches: frames shown more than half a frame late while the window resizes, tabs switch, the sidebar slides and windows open.

## 2026-12-14 08:38 · c0f15b8+changes · https://en.wikipedia.org/wiki/Mars
```
resize (top tabs): 239 frames at 60Hz, 47 hitches, 47 frames missed (16.4%), p95 33.2 ms, worst 40.7 ms
switch tabs: 215 frames at 60Hz, 53 hitches, 133 frames missed (38.2%), p95 62.0 ms, worst 289.6 ms
sidebar slide: 359 frames at 60Hz, 1 hitches, 1 frames missed (0.3%), p95 16.8 ms, worst 33.4 ms
resize (sidebar): 239 frames at 60Hz, 1 hitches, 1 frames missed (0.4%), p95 16.8 ms, worst 33.4 ms
open + close windows: 299 frames at 60Hz, 17 hitches, 92 frames missed (23.5%), p95 35.0 ms, worst 298.1 ms
  window opens: 230, 206, 200, 224 ms
```

## 2026-12-14 08:49 · c0f15b8+changes · https://en.wikipedia.org/wiki/Mars
```
resize (top tabs): 239 frames at 60Hz, 47 hitches, 47 frames missed (16.4%), p95 33.3 ms, worst 33.4 ms
switch tabs: 215 frames at 60Hz, 20 hitches, 24 frames missed (10.0%), p95 33.3 ms, worst 100.1 ms
sidebar slide: 359 frames at 60Hz, 0 hitches, 0 frames missed (0.0%), p95 16.8 ms, worst 17.6 ms
resize (sidebar): 239 frames at 60Hz, 17 hitches, 31 frames missed (11.5%), p95 33.2 ms, worst 126.1 ms
open + close windows: 299 frames at 60Hz, 23 hitches, 146 frames missed (32.8%), p95 39.5 ms, worst 501.2 ms
  window opens: 235, 193, 211, 280 ms
```

## 2026-12-14 08:57 · c0f15b8+changes · https://en.wikipedia.org/wiki/Mars
```
resize (top tabs): 239 frames at 60Hz, 48 hitches, 51 frames missed (17.6%), p95 33.4 ms, worst 43.4 ms
switch tabs: 215 frames at 60Hz, 6 hitches, 9 frames missed (4.0%), p95 19.2 ms, worst 67.3 ms
sidebar slide: 359 frames at 60Hz, 1 hitches, 1 frames missed (0.3%), p95 16.9 ms, worst 33.4 ms
resize (sidebar): 239 frames at 60Hz, 8 hitches, 8 frames missed (3.2%), p95 19.0 ms, worst 33.2 ms
open + close windows: 299 frames at 60Hz, 24 hitches, 117 frames missed (28.1%), p95 50.0 ms, worst 461.5 ms
  window opens: 241, 175, 191, 327 ms
```

## 2026-12-14 08:57 · c0f15b8+changes · https://en.wikipedia.org/wiki/Mars
```
resize (top tabs): 239 frames at 60Hz, 79 hitches, 169 frames missed (41.4%), p95 78.4 ms, worst 161.2 ms
switch tabs: 215 frames at 60Hz, 10 hitches, 24 frames missed (10.0%), p95 18.6 ms, worst 141.2 ms
sidebar slide: 359 frames at 60Hz, 1 hitches, 1 frames missed (0.3%), p95 16.7 ms, worst 34.0 ms
resize (sidebar): 239 frames at 60Hz, 19 hitches, 34 frames missed (12.5%), p95 33.4 ms, worst 86.0 ms
open + close windows: 299 frames at 60Hz, 20 hitches, 138 frames missed (31.6%), p95 34.0 ms, worst 605.1 ms
  window opens: 272, 220, 274, 379 ms
```

## 2026-12-14 13:52 · 8b481d1+changes (ButterySmooth notices, before the resize fixes) · https://en.wikipedia.org/wiki/Mars
```
resize (top tabs): 239 frames at 60Hz, 6 hitches, 6 frames missed (2.4%), p95 17.5 ms, worst 33.7 ms
switch tabs: 215 frames at 60Hz, 5 hitches, 5 frames missed (2.3%), p95 22.3 ms, worst 38.4 ms
sidebar slide: 359 frames at 60Hz, 3 hitches, 6 frames missed (1.6%), p95 16.8 ms, worst 83.3 ms
resize (sidebar): 239 frames at 60Hz, 0 hitches, 0 frames missed (0.0%), p95 16.8 ms, worst 19.0 ms
open + close windows: 299 frames at 60Hz, 9 hitches, 62 frames missed (17.2%), p95 19.8 ms, worst 243.0 ms
  window opens: 183, 146, 159, 192 ms
```

## 2026-12-14 13:52 · 8b481d1+changes (ButterySmooth notices, before the resize fixes) · https://en.wikipedia.org/wiki/Mars
```
resize (top tabs): 239 frames at 60Hz, 1 hitches, 1 frames missed (0.4%), p95 17.2 ms, worst 33.4 ms
switch tabs: 215 frames at 60Hz, 5 hitches, 5 frames missed (2.3%), p95 22.8 ms, worst 35.7 ms
sidebar slide: 359 frames at 60Hz, 1 hitches, 1 frames missed (0.3%), p95 16.8 ms, worst 33.4 ms
resize (sidebar): 239 frames at 60Hz, 0 hitches, 0 frames missed (0.0%), p95 16.7 ms, worst 18.0 ms
open + close windows: 299 frames at 60Hz, 9 hitches, 58 frames missed (16.2%), p95 21.4 ms, worst 221.4 ms
  window opens: 177, 159, 160, 166 ms
```


## 2026-12-18 20:55 · d1614c6 + toolbar installed before the content (tried, dropped) · https://en.wikipedia.org/wiki/Mars
```
resize (top tabs): 239 frames at 60Hz, 21 hitches, 24 frames missed (9.1%), p95 33.0 ms, worst 68.8 ms
switch tabs: 215 frames at 60Hz, 9 hitches, 9 frames missed (4.0%), p95 17.6 ms, worst 40.4 ms
sidebar slide: 359 frames at 60Hz, 1 hitches, 1 frames missed (0.3%), p95 16.8 ms, worst 33.5 ms
resize (sidebar): 239 frames at 60Hz, 14 hitches, 14 frames missed (5.5%), p95 29.8 ms, worst 33.4 ms
open + close windows: 299 frames at 60Hz, 19 hitches, 113 frames missed (27.4%), p95 28.3 ms, worst 334.3 ms
  window opens: 225, 204, 227, 221 ms
```

## 2026-12-18 21:03 · d1614c6 (baseline) · https://en.wikipedia.org/wiki/Mars
```
resize (top tabs): 239 frames at 60Hz, 21 hitches, 29 frames missed (10.8%), p95 32.8 ms, worst 104.2 ms
switch tabs: 215 frames at 60Hz, 1 hitches, 1 frames missed (0.5%), p95 18.1 ms, worst 27.5 ms
sidebar slide: 359 frames at 60Hz, 2 hitches, 2 frames missed (0.6%), p95 16.8 ms, worst 33.6 ms
resize (sidebar): 239 frames at 60Hz, 8 hitches, 8 frames missed (3.2%), p95 20.8 ms, worst 33.4 ms
open + close windows: 299 frames at 60Hz, 22 hitches, 95 frames missed (24.1%), p95 33.5 ms, worst 270.8 ms
  window opens: 197, 172, 175, 204 ms
```


Toolbar first, then content (17 Dec lead): window opens 204–227 ms against 172–204 ms without it, both while
the bug-fixing agents were working. Slower, so dropped. setToolbar's reshape is AppKit's own; leave it.

Scroll stalls (18 Dec): Mars scrolls with 0–2.8% of frames missed, an occasional stall of 130–275 ms. A sample of
Ufolio during a run found its main thread idle bar the measuring harness: the stalls are in WebKit and the page
(its layout, compositing and its own timers), not in Ufolio. Ufolio's page scripts run no repeating timers while
scrolling (AutoFill's polls stop after 6 s or once a password's offered). Scroll item closed.
## 2026-12-19 10:51 · 92a80b2 · https://en.wikipedia.org/wiki/Mars
```
resize (top tabs): 239 frames at 60Hz, 34 hitches, 58 frames missed (19.5%), p95 33.3 ms, worst 167.5 ms
switch tabs: 215 frames at 60Hz, 1 hitches, 1 frames missed (0.5%), p95 17.1 ms, worst 28.2 ms
sidebar slide: 359 frames at 60Hz, 4 hitches, 4 frames missed (1.1%), p95 16.9 ms, worst 33.4 ms
resize (sidebar): 239 frames at 60Hz, 13 hitches, 13 frames missed (5.2%), p95 27.1 ms, worst 33.5 ms
open + close windows: 299 frames at 60Hz, 25 hitches, 110 frames missed (26.9%), p95 40.1 ms, worst 270.7 ms
  window opens: 191, 184, 199, 237 ms
```

## 2026-12-19 16:41 · fa5ec2e+changes · https://en.wikipedia.org/wiki/Mars
```
resize (top tabs): 239 frames at 60Hz, 24 hitches, 35 frames missed (12.8%), p95 32.9 ms, worst 165.5 ms
switch tabs: 215 frames at 60Hz, 6 hitches, 10 frames missed (4.4%), p95 18.5 ms, worst 57.0 ms
sidebar slide: 359 frames at 60Hz, 0 hitches, 0 frames missed (0.0%), p95 16.9 ms, worst 17.5 ms
resize (sidebar): 239 frames at 60Hz, 22 hitches, 22 frames missed (8.4%), p95 33.2 ms, worst 34.2 ms
folder open + close: 359 frames at 60Hz, 19 hitches, 63 frames missed (14.9%), p95 33.3 ms, worst 159.8 ms
menu open + close: 299 frames at 60Hz, 10 hitches, 24 frames missed (7.4%), p95 19.1 ms, worst 116.7 ms
open + close windows: 299 frames at 60Hz, 22 hitches, 110 frames missed (26.9%), p95 33.4 ms, worst 313.6 ms
  window opens: 181, 181, 183, 230 ms
```


Where the time goes (19 Dec, Beta 16's optimised build, sampled). A window opening holds the main thread about 190 ms:
110 to build it (the toolbar 40, AppKit's own), 70-80 for its first layout (the toolbar again, half of it). Closing is
cheap. So the next window is built ahead while you pause (SpareWindow). Resizing: 7-10 ms of layout a step, the toolbar
and the SwiftUI views in the window. Every page made its own WebKit process pool (0.61 shared one, kept warm): PagePool.
Not measured yet.

## 2026-12-19 23:23 · Beta 17, against Beta 16 (four runs each, turn about; frames missed, averages)

Resize with top tabs 8.0% (8.6%), resize with the sidebar 7.7% (9.7%), folder 3.5% (4.1%), menu 6.7% (6.6%: no change).
⌘N with the spare window about 28 ms after the first (building one: about 190 ms). First paint 340 ms with the shared page pool,
473 ms without, same build. macOS's autosave name for the window's frame wrote to the settings at every step of a resize, 9% of
each step; Ufolio saves it once at the end instead. The last Beta 17 run:
```
resize (top tabs): 239 frames at 60Hz, 18 hitches, 18 frames missed (7.0%), p95 30.5 ms, worst 33.7 ms
switch tabs: 215 frames at 60Hz, 6 hitches, 9 frames missed (4.0%), p95 22.8 ms, worst 68.4 ms
sidebar slide: 359 frames at 60Hz, 1 hitches, 1 frames missed (0.3%), p95 16.8 ms, worst 33.4 ms
resize (sidebar): 239 frames at 60Hz, 23 hitches, 23 frames missed (8.8%), p95 33.3 ms, worst 33.4 ms
folder open + close: 359 frames at 60Hz, 12 hitches, 13 frames missed (3.5%), p95 17.0 ms, worst 50.0 ms
menu open + close: 299 frames at 60Hz, 10 hitches, 21 frames missed (6.6%), p95 23.6 ms, worst 63.5 ms
open + close windows: 299 frames at 60Hz, 22 hitches, 94 frames missed (23.9%), p95 31.3 ms, worst 245.3 ms
  window opens: 173, 188, 196, 191 ms
new windows, as ⌘N: 959 frames at 60Hz, 16 hitches, 87 frames missed (8.3%), p95 17.4 ms, worst 233.2 ms
  window opens: 41, 26, 28, 26 ms
```

## 2026-12-20 · Beta 20, against Beta 18 (two runs each, turn about; frames missed, averages)

Resize with top tabs 5.0% (5.8%), switch tabs 4.2% (5.7%), sidebar slide 0.9% (0.5%), resize with the sidebar 3.2% (4.4%),
folder 5.9% (3.9%: one run had a single 217 ms stall), menu 6.2% (6.6%), windows 24.4% (23.9%), ⌘N 8.0% (8.0%), opening in about
25 ms after the first. No real change. Open the copy with `open`: started from the command line it isn't in front, so
the spare window is never built ("not ready", 140-240 ms).
