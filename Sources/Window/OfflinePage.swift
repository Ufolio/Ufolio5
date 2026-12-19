import Foundation

/// The page for when the Mac is offline: the little alien with a bent antenna, "Lost contact with
/// Earth", Try Again, and a game to play while you wait: steer a saucer and beam up the cows (beaming
/// drains its power, which comes back while it rests). The page tries the address again by itself
/// the moment the Mac is back online. Nothing is saved: the best score lasts as long as the page.
enum OfflinePage {
    /// The page for `url`: its Try Again is a plain link there (these pages load under the site's own address, so
    /// on a site whose scripts are blocked a script button did nothing).
    static func html(for url: URL) -> String {
        template.replacingOccurrences(of: "__UFOLIO_ADDRESS__", with: PageError.escaped(url.absoluteString))
    }

    private static let template = #"""
    <!doctype html><html><head><meta charset="utf-8"><title>Lost contact with Earth</title>
    <meta name="color-scheme" content="light dark"><style>
    html, body { height: 100%; margin: 0; }
    body { display: flex; align-items: center; justify-content: center; font: 13px -apple-system, system-ui, sans-serif; -webkit-font-smoothing: antialiased;
           -webkit-user-select: none; cursor: default; color: #1d1d1f;
           background: radial-gradient(120% 90% at 70% 10%, #ece6ff 0%, #f6f3ff 45%, #f5f5f7 100%); }
    main { width: 460px; max-width: calc(100% - 48px); text-align: center; }
    svg.alien { width: 92px; height: 92px; display: block; margin: 0 auto 14px; }
    h1 { font-size: 24px; font-weight: 600; letter-spacing: -0.015em; margin: 0 0 6px; }
    p { color: #6e6e73; line-height: 1.45; margin: 0 0 18px; }
    .row { display: flex; gap: 10px; justify-content: center; }
    button, .button { font: inherit; font-weight: 500; padding: 6px 16px; border-radius: 6px; border: 0; cursor: default;
                      display: inline-block; text-decoration: none; }
    button:active, .button:active { transform: scale(0.97); }
    .go { color: #fff; background: #1d1d1f; }
    .play { color: inherit; background: rgba(0,0,0,0.06); box-shadow: inset 0 0 0 0.5px rgba(0,0,0,0.1); }
    .game { margin-top: 22px; border-radius: 20px; padding: 10px; display: none;
            background: rgba(255,255,255,0.55); box-shadow: inset 0 0 0 0.5px rgba(0,0,0,0.08), 0 10px 30px rgba(60,30,120,0.10);
            -webkit-backdrop-filter: blur(20px); }
    .game.on { display: block; }
    canvas { display: block; width: 100%; height: 210px; border-radius: 12px; outline: none; }
    .help { font-size: 11px; color: #86868b; margin: 8px 0 2px; }
    @media (prefers-color-scheme: dark) {
      body { color: #f5f5f7; background: radial-gradient(120% 90% at 70% 10%, #3b2a78 0%, #211a45 45%, #15131f 100%); }
      p { color: #a1a1a6; } .help { color: #8e8e93; }
      .go { color: #1d1d1f; background: #f5f5f7; }
      .play { background: rgba(255,255,255,0.10); box-shadow: inset 0 0 0 0.5px rgba(255,255,255,0.16); }
      .game { background: rgba(255,255,255,0.07); box-shadow: inset 0 0 0 0.5px rgba(255,255,255,0.14), 0 10px 30px rgba(0,0,0,0.25); }
    }
    </style></head><body><main>
    <svg class="alien" viewBox="0 0 92 92" aria-hidden="true">
      <defs>
        <linearGradient id="skin" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#9eff8c"/><stop offset="1" stop-color="#33b366"/></linearGradient>
        <radialGradient id="tip"><stop offset="0" stop-color="#e0ffd6"/><stop offset=".45" stop-color="#8cff8c" stop-opacity=".7"/><stop offset="1" stop-color="#8cff8c" stop-opacity="0"/></radialGradient>
      </defs>
      <ellipse cx="46" cy="86" rx="22" ry="3.5" fill="#000" opacity=".12"/>
      <g class="me">
        <path d="M37 22 Q35 13 28 8" stroke="#2e9e5b" stroke-width="2.4" fill="none" stroke-linecap="round"/>
        <circle cx="28" cy="8" r="7" fill="url(#tip)"/><circle cx="28" cy="8" r="2.6" fill="#e6ffe0"/>
        <path d="M55 22 Q57 15 60 13 L66 15 L70 10" stroke="#2e9e5b" stroke-width="2.4" fill="none" stroke-linecap="round" stroke-linejoin="round"/>
        <circle cx="70" cy="10" r="2.4" fill="#9aa39a"/>
        <path d="M74 5 l3 -2 M75 11 l4 0 M73 15 l3 2" stroke="#ffd36b" stroke-width="1.4" stroke-linecap="round"/>
        <path d="M30 62 Q46 54 62 62 L64 80 Q46 88 28 80 Z" fill="url(#skin)"/>
        <ellipse cx="46" cy="40" rx="25" ry="22" fill="url(#skin)"/>
        <ellipse cx="38" cy="25" rx="9" ry="4" fill="#fff" opacity=".22"/>
        <g transform="translate(36 40) rotate(-24)"><ellipse rx="8.6" ry="6.2" fill="#0a0f14"/><ellipse cx="-2.6" cy="-2.2" rx="2.3" ry="1.6" fill="#fff" opacity=".92"/></g>
        <g transform="translate(56 40) rotate(24)"><ellipse rx="8.6" ry="6.2" fill="#0a0f14"/><ellipse cx="-2.6" cy="-2.2" rx="2.3" ry="1.6" fill="#fff" opacity=".92"/></g>
        <ellipse cx="46" cy="53" rx="2.6" ry="2" fill="#1f6b3c" opacity=".55"/>
      </g>
    </svg>
    <h1>Lost contact with Earth</h1>
    <p>Your Mac isn’t connected to the internet. This page opens by itself once it’s back online.</p>
    <div class="row"><a class="button go" href="__UFOLIO_ADDRESS__">Try Again</a>
    <button class="play" id="play">Play while you wait</button></div>
    <div class="game" id="game"><canvas id="c" tabindex="0" aria-label="Beam up the cows: arrow keys to fly, Space to beam"></canvas>
    <div class="help">← → or the pointer to fly · hold Space or click to beam up a cow</div></div>
    </main><script>
    addEventListener('online', () => location.reload());
    const game = document.getElementById('game'), cv = document.getElementById('c'), ctx = cv.getContext('2d');
    const dark = matchMedia('(prefers-color-scheme: dark)');
    let W = 0, H = 210, running = false, last = 0, frame = 0, keys = {}, pointerX = null, pointerDown = false;
    let ufo, cows, score, best = 0, energy, spawnIn;
    function size() { const r = cv.getBoundingClientRect(), s = devicePixelRatio || 1; W = r.width; cv.width = W * s; cv.height = H * s; ctx.setTransform(s, 0, 0, s, 0, 0); }
    function reset() { ufo = { x: 120, v: 0, t: 0 }; cows = []; score = 0; energy = 1; spawnIn = 0; for (let i = 0; i < 3; i++) cows.push(cow()); }
    function cow() { return { x: 30 + Math.random() * (W - 60), dir: Math.random() < .5 ? -1 : 1, speed: 14 + Math.random() * 14,
                              lift: 0, gold: Math.random() < .08, pause: 0, step: Math.random() * 6 }; }
    document.getElementById('play').onclick = () => {
      game.classList.add('on'); size(); reset(); cv.focus();
      if (!running) start();
    };
    // Paused while you're not playing (clicked away, or in another app), picked up where it was: it drew every frame for
    // as long as the page was on screen, long after the last game.
    function start() { cancelAnimationFrame(frame); running = true; last = performance.now(); frame = requestAnimationFrame(loop); }
    const resume = () => { if (game.classList.contains('on') && !running) start(); };
    cv.addEventListener('focus', resume);
    addEventListener('resize', () => { if (game.classList.contains('on')) { size(); if (!running) draw(); } });
    // Not with ⌘ or another modifier: those are Ufolio's shortcuts, and the Mac sends no key-up for a key let go while ⌘
    // is held, so the saucer flew on (or beamed) by itself. Leaving the game lets go of every key too.
    cv.addEventListener('keydown', e => { if (e.metaKey || e.ctrlKey || e.altKey) return; resume(); keys[e.key] = true; if ([' ', 'ArrowLeft', 'ArrowRight'].includes(e.key)) e.preventDefault(); });
    cv.addEventListener('keyup', e => { keys[e.key] = false; });
    const letGo = () => { keys = {}; pointerDown = false; running = false; };
    cv.addEventListener('blur', letGo);
    addEventListener('blur', letGo);
    cv.addEventListener('pointermove', e => { pointerX = e.offsetX; });
    cv.addEventListener('pointerleave', () => { pointerX = null; pointerDown = false; });
    cv.addEventListener('pointerdown', () => { pointerDown = true; cv.focus(); resume(); });
    addEventListener('pointerup', () => { pointerDown = false; });
    const ground = () => H - 30;
    function loop(now) {
      const dt = Math.min(0.05, (now - last) / 1000); last = now;
      update(dt); draw();
      if (running) frame = requestAnimationFrame(loop);
    }
    function update(dt) {
      ufo.t += dt;
      const left = keys.ArrowLeft || keys.a, right = keys.ArrowRight || keys.d;
      if (left || right) { ufo.v += (right ? 1 : -1) * 900 * dt; pointerX = null; }
      else if (pointerX !== null) ufo.v += (pointerX - ufo.x) * 14 * dt;
      ufo.v *= Math.pow(0.02, dt);
      ufo.x = Math.max(26, Math.min(W - 26, ufo.x + ufo.v * dt));
      const beaming = (keys[' '] || pointerDown) && energy > 0.02;
      energy = Math.max(0, Math.min(1, energy + (beaming ? -0.42 : 0.22) * dt));
      ufo.beam = beaming;
      for (const c of cows) {
        const under = beaming && Math.abs(c.x - ufo.x) < 20;
        if (under) { c.lift = Math.min(1, c.lift + dt * 1.3); c.x += (ufo.x - c.x) * 3 * dt; }
        else { c.lift = Math.max(0, c.lift - dt * 2.4); }
        if (c.lift === 0) {
          if (c.pause > 0) c.pause -= dt;
          else { c.x += c.dir * c.speed * dt; c.step += dt * c.speed * .4; if (Math.random() < dt * .25) c.pause = 1 + Math.random() * 2; }
          if (c.x < 18 || c.x > W - 18) c.dir *= -1;
          if (Math.random() < dt * .15) c.dir *= -1;
        }
        if (c.lift >= 1) { c.gone = true; score += c.gold ? 5 : 1; best = Math.max(best, score); spawnIn = 0.8; }
      }
      cows = cows.filter(c => !c.gone);
      if (cows.length < 3) { spawnIn -= dt; if (spawnIn <= 0) { cows.push(cow()); spawnIn = 1.2; } }
    }
    function draw() {
      const d = dark.matches, g = ground();
      ctx.clearRect(0, 0, W, H);
      const sky = ctx.createLinearGradient(0, 0, 0, g);
      sky.addColorStop(0, d ? '#1b1640' : '#dcd3ff'); sky.addColorStop(1, d ? '#2d2466' : '#f1edff');
      ctx.fillStyle = sky; ctx.fillRect(0, 0, W, g);
      ctx.fillStyle = d ? 'rgba(255,255,255,.7)' : 'rgba(120,100,200,.35)';
      for (let i = 0; i < 24; i++) { const x = (i * 97.3) % W, y = (i * 53.7) % (g - 40); ctx.fillRect(x, y, 1.2, 1.2); }
      ctx.fillStyle = d ? '#24483a' : '#a6dd9a'; ctx.beginPath(); ctx.moveTo(0, g);
      for (let x = 0; x < W + 20; x += 20) ctx.lineTo(Math.min(x, W), g - 4 - Math.sin(Math.min(x, W) / 60) * 3);
      ctx.lineTo(W, H); ctx.lineTo(0, H); ctx.fill();
      ctx.fillStyle = d ? '#1c3a2e' : '#8acb7d'; ctx.fillRect(0, g + 6, W, H);
      const y = 48 + Math.sin(ufo.t * 2.2) * 2.5, tilt = Math.max(-.25, Math.min(.25, ufo.v / 900));
      if (ufo.beam) {
        const b = ctx.createLinearGradient(0, y, 0, g);
        b.addColorStop(0, 'rgba(158,240,122,.65)'); b.addColorStop(1, 'rgba(158,240,122,.08)');
        ctx.fillStyle = b; ctx.beginPath(); ctx.moveTo(ufo.x - 10, y + 6); ctx.lineTo(ufo.x + 10, y + 6);
        ctx.lineTo(ufo.x + 26, g + 4); ctx.lineTo(ufo.x - 26, g + 4); ctx.fill();
      }
      for (const c of cows) drawCow(c, g, y);
      drawUfo(ufo.x, y, tilt);
      ctx.fillStyle = d ? 'rgba(255,255,255,.12)' : 'rgba(0,0,0,.08)'; round(12, 12, 70, 6, 3); ctx.fill();
      ctx.fillStyle = energy > .25 ? '#7be05a' : '#ffb340'; round(12, 12, 70 * energy, 6, 3); ctx.fill();
      ctx.font = '600 12px -apple-system, system-ui, sans-serif'; ctx.textAlign = 'right'; ctx.fillStyle = d ? '#f5f5f7' : '#1d1d1f';
      ctx.fillText('Cows ' + score + (best > score ? '   Best ' + best : ''), W - 12, 20);
    }
    function round(x, y, w, h, r) { ctx.beginPath(); ctx.roundRect(x, y, Math.max(0, w), h, r); }
    function drawUfo(x, y, tilt) {
      ctx.save(); ctx.translate(x, y); ctx.rotate(tilt);
      ctx.fillStyle = 'rgba(200,232,255,.75)'; ctx.beginPath(); ctx.ellipse(0, -5, 9, 8, 0, Math.PI, 0); ctx.fill();
      ctx.fillStyle = '#6fd65a'; ctx.beginPath(); ctx.arc(0, -4, 3.6, 0, 7); ctx.fill();
      ctx.fillStyle = '#0a0f14'; ctx.fillRect(-2, -5, 1.4, 1.4); ctx.fillRect(.6, -5, 1.4, 1.4);
      const disc = ctx.createLinearGradient(0, -4, 0, 6); disc.addColorStop(0, '#e0daff'); disc.addColorStop(1, '#8a7fd6');
      ctx.fillStyle = disc; ctx.beginPath(); ctx.ellipse(0, 1, 24, 6, 0, 0, 7); ctx.fill();
      const cols = ['#ffd36b', '#ff7b9c', '#7be0ff', '#ffd36b', '#9ff07a'];
      cols.forEach((col, i) => { ctx.fillStyle = col; ctx.beginPath(); ctx.arc(-16 + i * 8, 2 + (i === 2 ? 1 : 0), 1.4, 0, 7); ctx.fill(); });
      ctx.restore();
    }
    function drawCow(c, g, top) {
      const lifted = c.lift, y = g - 4 - lifted * (g - top - 20), spin = lifted * Math.sin(lifted * 6) * .5;
      ctx.save(); ctx.translate(c.x, y); ctx.rotate(spin); ctx.scale(c.dir, 1); ctx.scale(1 - lifted * .35, 1 - lifted * .35);
      const body = c.gold ? '#ffd76b' : '#fbfbfd', spot = c.gold ? '#e0a92a' : '#2b2b30';
      const leg = Math.sin(c.step) * (lifted ? 0 : 1.6);
      ctx.fillStyle = spot;
      [[-7, leg], [-3, -leg], [4, leg], [8, -leg]].forEach(([lx, s]) => ctx.fillRect(lx + s * .3, -2, 2, 6));
      ctx.fillStyle = body; round(-10, -12, 21, 11, 5); ctx.fill();
      ctx.fillStyle = spot; ctx.beginPath(); ctx.ellipse(-3, -8, 3.4, 2.6, .4, 0, 7); ctx.fill();
      ctx.beginPath(); ctx.ellipse(5, -5, 2.4, 1.8, -.3, 0, 7); ctx.fill();
      ctx.fillStyle = body; round(9, -15, 8, 7, 3); ctx.fill();
      ctx.fillStyle = '#f4a6b6'; round(13, -11, 4.5, 3.5, 1.6); ctx.fill();
      ctx.fillStyle = spot; ctx.fillRect(11, -14, 1.4, 1.4);
      ctx.restore();
    }
    </script></body></html>
    """#
}
