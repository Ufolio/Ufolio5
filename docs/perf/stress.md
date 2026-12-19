# Stress tests

Steps: how long the main thread was held by each (the worst is what you feel). Frames missed meanwhile.

## 2026-12-19 11:55 · e360db6+changes
```
memory at start: 38 MB
open 99 tabs: 99 steps, median 3.7 ms, worst 91.0 ms · 47 frames missed of 346 (13.6%), worst frame 125 ms
memory with 100 tabs: 67 MB
switch through 100 tabs: 100 steps, median 15.4 ms, worst 820.9 ms · 1634 frames missed of 1933 (84.5%), worst frame 2051 ms
sidebar with 100 tabs: 4 steps, median 9.6 ms, worst 14.7 ms · 99 frames missed of 338 (29.3%), worst frame 330 ms
resize with 100 tabs: 240 steps, median 36.4 ms, worst 238.2 ms · 880 frames missed of 1119 (78.6%), worst frame 294 ms
open + close 10 windows: 20 steps, median 189.3 ms, worst 1333.6 ms · 1005 frames missed of 1334 (75.3%), worst frame 1841 ms
close 99 tabs: 99 steps, median 3.9 ms, worst 66.6 ms · 58 frames missed of 357 (16.2%), worst frame 122 ms
memory after closing them: 200 MB
```

## 2026-12-19 12:07 · e360db6+changes
```
memory at start: 39 MB
open 99 tabs: 99 steps, median 3.7 ms, worst 60.3 ms · 84 frames missed of 383 (21.9%), worst frame 285 ms
memory with 100 tabs: 65 MB
switch through 100 tabs: 100 steps, median 14.2 ms, worst 647.5 ms · 3754 frames missed of 4053 (92.6%), worst frame 5653 ms
sidebar with 100 tabs: 4 steps, median 9.3 ms, worst 9.7 ms · 439 frames missed of 678 (64.7%), worst frame 103 ms
resize with 100 tabs: 240 steps, median 19.6 ms, worst 360.7 ms · 582 frames missed of 821 (70.9%), worst frame 587 ms
open + close 10 windows: 20 steps, median 162.4 ms, worst 887.3 ms · 521 frames missed of 850 (61.3%), worst frame 992 ms
close 99 tabs: 99 steps, median 2.5 ms, worst 21.9 ms · 13 frames missed of 312 (4.2%), worst frame 50 ms
memory after closing them: 181 MB
```

## 2026-12-19 12:37 · e360db6+changes
```
memory at start: 38 MB
open 99 tabs: 99 steps, median 3.5 ms, worst 22.2 ms · 69 frames missed of 368 (18.8%), worst frame 126 ms
memory with 100 tabs: 65 MB
switch through 100 tabs: 100 steps, median 3.4 ms, worst 154.9 ms · 263 frames missed of 562 (46.8%), worst frame 534 ms
memory after switching: 70 MB
sidebar with 100 tabs: 4 steps, median 8.8 ms, worst 8.9 ms · 462 frames missed of 701 (65.9%), worst frame 304 ms
resize with 100 tabs: 240 steps, median 13.3 ms, worst 43.8 ms · 393 frames missed of 632 (62.2%), worst frame 83 ms
open + close 10 windows: 20 steps, median 168.5 ms, worst 687.5 ms · 336 frames missed of 665 (50.5%), worst frame 765 ms
memory after the windows: 160 MB · closed windows still in memory: 10 of 10
close 99 tabs: 99 steps, median 1.4 ms, worst 6.4 ms · 0 frames missed of 299 (0.0%), worst frame 23 ms
memory after closing them: 159 MB
```

## 2026-12-19 12:52 · e360db6+changes
```
memory at start: 38 MB
open 99 tabs: 99 steps, median 3.4 ms, worst 55.0 ms · 55 frames missed of 354 (15.5%), worst frame 150 ms
memory with 100 tabs: 67 MB
switch through 100 tabs: 100 steps, median 3.3 ms, worst 164.8 ms · 178 frames missed of 477 (37.3%), worst frame 556 ms
memory after switching: 72 MB
sidebar with 100 tabs: 4 steps, median 8.8 ms, worst 9.8 ms · 364 frames missed of 603 (60.4%), worst frame 63 ms
resize with 100 tabs: 240 steps, median 14.4 ms, worst 99.3 ms · 424 frames missed of 663 (64.0%), worst frame 159 ms
open + close 10 windows: 20 steps, median 169.1 ms, worst 338.5 ms · 391 frames missed of 720 (54.3%), worst frame 696 ms
closed windows alive at: 0x00007fbea02c8000 0x00007fbe9f352a00 0x00007fbea02ffa00 · pid 91903
memory after the windows: 162 MB · closed windows still in memory: 10 of 10
close 99 tabs: 99 steps, median 1.4 ms, worst 6.5 ms · 2 frames missed of 301 (0.7%), worst frame 27 ms
memory after closing them: 160 MB
```

## 2026-12-19 13:21 · e360db6+changes
```
memory at start: 38 MB
open 99 tabs: 99 steps, median 3.6 ms, worst 125.0 ms · 289 frames missed of 588 (49.1%), worst frame 1615 ms
memory with 100 tabs: 68 MB
switch through 100 tabs: 100 steps, median 3.5 ms, worst 138.1 ms · 103 frames missed of 402 (25.6%), worst frame 409 ms
memory after switching: 72 MB
sidebar with 100 tabs: 4 steps, median 9.3 ms, worst 9.7 ms · 2 frames missed of 241 (0.8%), worst frame 33 ms
resize with 100 tabs: 240 steps, median 11.1 ms, worst 18.4 ms · 47 frames missed of 286 (16.4%), worst frame 35 ms
open + close 10 windows: 20 steps, median 172.5 ms, worst 689.6 ms · 332 frames missed of 661 (50.2%), worst frame 754 ms
memory after the windows: 162 MB · closed windows still in memory: 0 of 10
close 99 tabs: 99 steps, median 1.3 ms, worst 6.5 ms · 0 frames missed of 299 (0.0%), worst frame 24 ms
memory after closing them: 161 MB
```

## 2026-12-19 22:45 · Beta 17
```
memory at start: 39 MB
open 99 tabs: 99 steps, median 3.7 ms, worst 45.6 ms · 35 frames missed of 334 (10.5%), worst frame 170 ms
memory with 100 tabs: 68 MB
switch through 100 tabs: 100 steps, median 3.3 ms, worst 93.8 ms · 59 frames missed of 358 (16.5%), worst frame 357 ms
memory after switching: 73 MB
sidebar with 100 tabs: 4 steps, median 8.6 ms, worst 8.6 ms · 3 frames missed of 242 (1.2%), worst frame 33 ms
resize with 100 tabs: 240 steps, median 11.8 ms, worst 17.3 ms · 116 frames missed of 355 (32.7%), worst frame 71 ms
open + close 10 windows: 20 steps, median 165.9 ms, worst 463.3 ms · 478 frames missed of 807 (59.2%), worst frame 612 ms
memory after the windows: 112 MB · closed windows still in memory: 0 of 10
close 99 tabs: 100 steps, median 1.4 ms, worst 8.5 ms · 0 frames missed of 299 (0.0%), worst frame 19 ms
memory after closing them: 103 MB
```
