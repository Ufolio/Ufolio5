import WebKit

/// AutoFill's page script (Ufolio2 0.66.1's, plus a held-back password and stricter field checks). It runs in WebKit's isolated "client"
/// world, in the top-level page only: pages can't see it, call it, or fake its messages. What it
/// finds goes to AutofillCenter (Window/AutofillCenter.swift) through the "hushAutofill" handler;
/// values come back as arguments to `window.__hushFill`, never pasted into its source.
enum AutofillScript {
    static let handlerName = "hushAutofill"

    /// Any of Settings › Passwords' three switches on: pages get the script.
    static var isEnabled: Bool {
        Prefs.bool(Prefs.autofillPasswords) || Prefs.bool(Prefs.autofillCards) || Prefs.bool(Prefs.autofillContact)
    }

    static let script = WKUserScript(source: #"""
    (function () {
      if (window.__hushAutofillReady) return;
      window.__hushAutofillReady = true;
      function post(m) { try { webkit.messageHandlers.hushAutofill.postMessage(m); } catch (e) {} }
      function visible(el) { var r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0; }
      // For filling in by itself (no click from you): only a field you could really see and use.
      // A page, or a tracker running on it, can add a tiny, see-through or off-screen login box
      // and read what lands in it; such boxes are never filled without you.
      // A floating label laid over the field is fine; a box covering the whole field isn't.
      // Only a zero alpha (the fourth number): "rgb(0, 0, 0)", plain black, also ended in ", 0)" and counted as see-through,
      // so black-text boxes were never offered or filled and a black cover over a field didn't count as hiding it.
      function clear(c) { return !c || c === 'transparent' || /^rgba\((?:[^,)]*,){3}\s*0(\.0+)?\s*\)$/.test(c) || /\/\s*0(\.0+)?\s*\)$/.test(c); }
      // Painted over by something clicks pass through (pointer-events: none): the middle-of-the-box test can't see it,
      // as clicks and that test both go straight through, and the password filled into a box you couldn't see.
      // Looked for everywhere one can hide: anything positioned (whatever its z-index or place in the page), the top
      // layer (dialogs, popovers), ::before and ::after, open shadow roots, and the field's own label. Too many
      // elements to look through counts as covered (a page padded past the limit hid its cover beyond it).
      function solid(cs) { return parseFloat(cs.opacity) >= 0.3 && cs.visibility === 'visible' && (!clear(cs.backgroundColor) || cs.backgroundImage !== 'none'); }
      function paintedOver(el) {
        var r = el.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2;
        var looked = 0;
        function over(o) {
          var b = o.getBoundingClientRect();
          return !(x < b.left || x > b.right || y < b.top || y > b.bottom);
        }
        function pseudoCover(o) {
          for (var k = 0; k < 2; k++) {
            var ps = getComputedStyle(o, k ? '::after' : '::before');
            if (ps.content === 'none' || ps.content === 'normal' || ps.pointerEvents !== 'none' || !solid(ps) || parseInt(ps.zIndex, 10) < 0) continue;
            // An ::before in what the field is in paints under it unless raised (a card's own background).
            if (!k && o.contains(el) && !(parseInt(ps.zIndex, 10) > 0)) continue;
            // Its box can't be measured: fixed (the window) or absolute (its element) and big enough to hide the field.
            if (ps.position === 'fixed') return true;
            if (ps.position === 'absolute' && (o === el.parentElement || o.contains(el) || over(o))) return true;
          }
          return false;
        }
        function walk(root) {
          var all = root.querySelectorAll('*');
          for (var i = 0; i < all.length; i++) {
            if (++looked > 20000) return true;
            var o = all[i];
            if (o.shadowRoot && walk(o.shadowRoot)) return true;
            if (o === el || el.contains(o)) continue;
            var cs = getComputedStyle(o);
            if (cs.display === 'none') continue;
            if (pseudoCover(o)) return true;
            if (o.contains(el) || cs.pointerEvents !== 'none' || !over(o)) continue;
            var later = el.compareDocumentPosition(o) & Node.DOCUMENT_POSITION_FOLLOWING;
            if (parseInt(cs.zIndex, 10) < 0) continue;   // put behind the page
            var raised = cs.position !== 'static' || (o.matches && (o.matches(':modal') || (function () { try { return o.matches(':popover-open'); } catch (_) { return false; } })()));
            if (!later && !raised && !(o.getRootNode() instanceof ShadowRoot)) continue;
            // Only something filled hides it: words alone over it (the field's own floating label, a hint) don't, and are how
            // many sign-in pages look. The field's own label counts like anything else (it was let through, filled or not).
            if (solid(cs) || /^(IMG|SVG|CANVAS|VIDEO|IFRAME|OBJECT|EMBED)$/i.test(o.tagName)) return true;
          }
          return false;
        }
        return walk(document);
      }
      function inView(el) { var r = el.getBoundingClientRect(); return r.bottom > 0 && r.right > 0 && r.top < window.innerHeight && r.left < window.innerWidth; }
      function smaller(a, b) { return a.width * a.height < b.width * b.height * 0.8; }
      // Only a drop shadow is let through (some sites put one round a whole form).
      function masked(cs) {
        var f = cs.filter || 'none', m = cs.mixBlendMode || 'normal';
        if (m !== 'normal') return true;
        if (cs.mask && cs.mask !== 'none' || cs.webkitMaskImage && cs.webkitMaskImage !== 'none') return true;
        return f !== 'none' && !/^(drop-shadow\([^()]*(\([^()]*\)[^()]*)*\)\s*)+$/.test(f);
      }
      function onScreen(el) {
        var r = el.getBoundingClientRect();
        if (r.width < 24 || r.height < 12) return false;
        // Off the page itself, measured on the page: measured in the window, every box scrolled up out of sight counted
        // as off-screen, and a long address form filled from lower down left its name and email boxes empty.
        var px = r.left + window.scrollX, py = r.top + window.scrollY;
        if (px + r.width <= 0 || py + r.height <= 0 || px >= document.documentElement.scrollWidth || py >= document.documentElement.scrollHeight) return false;
        if (typeof el.checkVisibility === 'function' &&
            !el.checkVisibility({ opacityProperty: true, visibilityProperty: true, contentVisibilityAuto: true })) return false;
        var cs = getComputedStyle(el);
        if (parseFloat(cs.opacity) < 0.1 || cs.visibility !== 'visible' || cs.clipPath && cs.clipPath !== 'none') return false;
        // Nor a box whose writing can't be seen: see-through text, the box itself see-through and borderless round it.
        if (clear(cs.color) || clear(cs.webkitTextFillColor || cs.color)) return false;
        // Or a box with nothing to show where it is: no fill, no edge, no shadow, and no words in it.
        if (clear(cs.backgroundColor) && cs.backgroundImage === 'none' && cs.boxShadow === 'none' && !el.placeholder &&
            !['Top', 'Right', 'Bottom', 'Left'].some(function (side) { return parseFloat(cs['border' + side + 'Width']) > 0 && !clear(cs['border' + side + 'Color']) && cs['border' + side + 'Style'] !== 'none'; }) &&
            !(parseFloat(cs.outlineWidth) > 0 && cs.outlineStyle !== 'none' && !clear(cs.outlineColor))) return false;
        // Nor faded out by what it's in: each faint (0.3 inside 0.3) passed on its own, and the box was all but invisible.
        // Nor drawn over by a filter or a blend (opacity(0), brightness(0), a blend that wipes it out against the page)
        // on it or anything it's in: checkVisibility and opacity both said yes, and the box filled unseen.
        if (masked(cs)) return false;
        var seen = 1;
        for (var up = el.parentElement, n = 0; up && n < 40; up = up.parentElement, n++) {
          var ucs = getComputedStyle(up);
          seen *= parseFloat(ucs.opacity);
          if (seen < 0.1 || masked(ucs)) return false;
        }
        // Something on top of it (a box hidden under the page): the middle of it must be the field.
        var x = r.left + r.width / 2, y = r.top + r.height / 2;
        if (x >= 0 && y >= 0 && x < window.innerWidth && y < window.innerHeight) {
          var top = document.elementFromPoint(x, y);
          if (top && top !== el && !el.contains(top) && top.control !== el && !(top.closest && (function (l) { return l && (l.control === el || l.contains(el)); })(top.closest('label'))) &&
              !(top.parentElement && top.parentElement.contains(el) && smaller(top.getBoundingClientRect(), r))) return false;
        }
        return true;
      }
      function words(el) { return [el.name, el.id, el.placeholder, el.getAttribute('aria-label'), el.getAttribute('autocomplete')].join(' ').toLowerCase(); }
      function ac(el) { return (el.getAttribute('autocomplete') || '').toLowerCase().replace(/^section-\S+\s+/, '').replace(/^(shipping|billing)\s+/, '').trim(); }
      // No prototype: a box marked autocomplete="constructor" (or "toString") counted as a contact field, and was
      // filled with the text of a built-in function.
      var CONTACT = Object.assign(Object.create(null), {'name':1,'given-name':1,'additional-name':1,'family-name':1,'email':1,'tel':1,'tel-national':1,'organization':1,
                     'street-address':1,'address-line1':1,'address-line2':1,'address-level1':1,'address-level2':1,'postal-code':1,'country':1,'country-name':1});
      function isTextInput(el) { return el instanceof HTMLInputElement && /^(text|email|tel|search|url)?$/.test((el.getAttribute('type') || '').toLowerCase()); }
      function scopeOf(el) { return el.form || document; }
      // Which part of a card's expiry a box takes. A box for one part is often named after the date too
      // ("expiration_date_month"): taken for the whole date, it was given "12/27".
      function expiryPart(a, w) {
        if (a === 'cc-exp') return 'exp';
        if (a === 'cc-exp-month') return 'month';
        if (a === 'cc-exp-year') return 'year';
        var month = /exp.*month|cc.?month/.test(w), year = /exp.*year|cc.?year/.test(w);
        if (month !== year) return month ? 'month' : 'year';
        return month || /exp(iry|iration)?.?date|mm.?\/?.?yy/.test(w) ? 'exp' : null;
      }
      // A form for making an account: two password boxes (one to confirm), one marked new-password,
      // or a password box with sign-up words about it.
      function isSignUp(scope) {
        var pws = scope.querySelectorAll('input[type=password]');
        if (!pws.length) return false;
        if (pws.length >= 2 || scope.querySelector('input[autocomplete~="new-password"]')) return true;
        // The form's own attributes: a field named "name" or "id" stands in for form.name and form.id, and the form's
        // own sign-up name was lost.
        var label = scope === document ? '' : [scope.getAttribute('id'), scope.getAttribute('name'), scope.getAttribute('action'), scope.getAttribute('class')].join(' ').toLowerCase();
        return /sign.?up|register|create|join/.test(label + ' ' + words(pws[0]));
      }

      function kindOf(el) {
        if (el instanceof HTMLSelectElement) { var s = ac(el); return s.indexOf('cc-') === 0 ? 'card' : (CONTACT[s] ? 'contact' : null); }
        if (!(el instanceof HTMLInputElement)) return null;
        var t = (el.type || 'text').toLowerCase(), a = ac(el), w = words(el);
        if (t === 'password') {
          // The box for the password you have now, on a change-password form: your saved one, not a new one.
          if (/\bcurrent-password\b/.test(a)) return 'login';
          // Sign-up and change-password forms: offer a strong new password instead.
          var pwCount = scopeOf(el).querySelectorAll('input[type=password]').length;
          if (a === 'new-password' || pwCount >= 2 || /new|create|confirm|repeat|sign.?up|register/.test(w)) return 'newpassword';
          return 'login';
        }
        if (a.indexOf('cc-') === 0 || /card.?num|cc.?num|cardnumber|ccnumber|credit.?card/.test(w)) return 'card';
        // The box for the six-digit code a site asks for after your password (never a card's security code).
        if ((isTextInput(el) || t === 'number') && !/cvv|cvc|card|postal|zip|phone/.test(w) &&
            (a === 'one-time-code' || /(^|[^a-z])(otp|totp|mfa|2fa)([^a-z]|$)|otp.?code|one.?time|two.?factor|verification.?code|auth(entication|enticator)?.?code|security.?code/.test(w))) return 'onetimecode';
        if (!isTextInput(el)) return null;
        // The email box on a sign-up form: a throwaway address can go there instead of yours.
        if ((a === 'email' || t === 'email' || /e.?mail/.test(w)) && isSignUp(scopeOf(el))) return 'signupemail';
        if ((a === 'username' || a === 'email' || t === 'email' || /user|login|e.?mail|account/.test(w)) &&
            scopeOf(el).querySelector('input[type=password]')) return 'login';
        if (CONTACT[a]) return 'contact';
        if (t === 'email' || t === 'tel' || /first.?name|last.?name|full.?name|surname|phone|mobile|address|post.?code|zip|city|town/.test(w)) return 'contact';
        return null;
      }

      // A sign-in form on the page: Ufolio fills your saved username in straight away (once per
      // field, only visible empty ones); the password waits for you (see `held` below). Forms that
      // appear a moment later (web apps, two-step sign-ins) are noticed for the first fifteen seconds.
      var asked = [];
      // The first step's box: a username, or an email box with sign-in words (not a newsletter's).
      function isNameStep(el) { return /\b(username|webauthn)\b/.test(ac(el)) || (el.type === 'email' && /user|login|sign|account|identifier/.test(words(el))); }
      // The username already in a password's form ('' if none), and whether it's the one a password is for.
      function nameIn(pw) {
        var box = Array.prototype.filter.call(scopeOf(pw).querySelectorAll('input'), function (el) {
          return el !== pw && isTextInput(el) && el.value && kindOf(el) === 'login';
        })[0];
        return box ? box.value.trim().slice(0, 256) : '';
      }
      // The first step's username, kept in a hidden box on the second (type=hidden, so nameIn doesn't count it).
      function hiddenName(pw) {
        var box = scopeOf(pw).querySelector('input[type=hidden][autocomplete~="username"], input[type=hidden][name="identifier"], input[type=hidden][name="username"]');
        return box ? box.value.trim().slice(0, 256) : '';
      }
      function sameName(a, b) {
        function bare(s) { return String(s || '').toLowerCase().replace(/[\s()-]/g, ''); }   // a phone number the site spaced out
        return !a || bare(a) === bare(b);
      }
      function lookForSignIn() {
        // The cheap tests first: onScreen works out styles up the whole tree and what's on top, for every box on the page.
        var pw = Array.prototype.filter.call(document.querySelectorAll('input[type=password]'), function (el) {
          return !el.value && kindOf(el) === 'login' && onScreen(el);
        })[0];
        var user = null;
        if (!pw) {
          // The first step of a two-step sign-in: just a username or email box.
          user = Array.prototype.filter.call(document.querySelectorAll('input'), function (el) {
            return isTextInput(el) && !el.value && isNameStep(el) && onScreen(el);
          })[0];
        }
        var target = pw || user;
        if (!target || asked.indexOf(target) !== -1) return;
        asked.push(target);
        post({ type: 'signInForm', step: pw ? 'password' : 'username', username: pw ? nameIn(pw) : '', hint: pw ? hiddenName(pw) : '' });
      }
      var started = 0;
      // Only for a site you have a saved login for: Ufolio says so (see autoFillCheck). Busy
      // pages elsewhere used to be watched for their first fifteen seconds for nothing.
      window.__hushWatchSignIn = function () {
        if (started) return;
        started = Date.now();
        watchForSignIn();
      };
      function watchForSignIn() {
        lookForSignIn();
        var timer = null;
        var observer = new MutationObserver(function () {
          if (Date.now() - started > 15000) { observer.disconnect(); return; }
          if (!timer) timer = setTimeout(function () { timer = null; lookForSignIn(); }, 300);
        });
        observer.observe(document.documentElement, { childList: true, subtree: true });
        setTimeout(function () { observer.disconnect(); }, 15000);
      }
      // Asks once whether this site has a saved login (cheap), and only then starts watching.
      if (document.querySelector('input[type=password], input[type=email], input[autocomplete~=username]') || document.forms.length) {
        post({ type: 'signInCheck' });
      } else {
        // No form yet: a sign-in box can still appear (web apps); ask the first time one does,
        // with a light check a few times early on rather than watching every change.
        var tries = 0;
        var poll = setInterval(function () {
          tries++;
          if (document.querySelector('input[type=password], input[type=email], input[autocomplete~=username]')) { clearInterval(poll); post({ type: 'signInCheck' }); }
          else if (tries >= 6) clearInterval(poll);
        }, 1000);
      }

      // The same field focused again (the suggestions closing hands focus back to it) once it's
      // filled in: not offered again (it came back over and over).
      var lastOffered = null, filling = false;
      // Your card and your details are offered only over a box you clicked or tabbed into yourself. Focused by the page's
      // own script (focus() counts as a real event), any site could put "Fill with …" under your pointer mid-click (a
      // game, a button pressed over and over), and your next click sent it your card or address.
      var GATED = Object.assign(Object.create(null), { card: 1, contact: 1, signupemail: 1 });
      var pressed = null, pressedAt = 0;
      function labelOf(el) { var l = el && el.closest && el.closest('label'); return l ? l.control : null; }
      function byYourHand(t) {
        if (Date.now() - lastTab < 1000) return true;
        return !!pressed && Date.now() - pressedAt < 1000 && (pressed === t || t.contains(pressed) || labelOf(pressed) === t);
      }
      function offerBox(t, k) {
        lastOffered = t;
        var r = t.getBoundingClientRect();
        // A new password's box says what the site accepts (Apple's passwordrules, and its own maxlength).
        var extra = k === 'newpassword' ? { rules: t.getAttribute('passwordrules') || '', maxLength: t.maxLength > 0 ? t.maxLength : 0 } : {};
        post({ type: 'focus', kind: k, rect: [r.left, r.top, r.width, r.height], rules: extra.rules, maxLength: extra.maxLength });
      }
      window.addEventListener('pointerdown', function (e) {
        if (!e.isTrusted) return;
        pressed = e.target; pressedAt = Date.now();
        // A box the page focused as it loaded, clicked: no focus event follows, so its suggestions come now.
        var t = document.activeElement;
        if (filling || !t || t === lastOffered || (t !== e.target && labelOf(e.target) !== t)) return;
        var k = kindOf(t);
        if (k && GATED[k] && onScreen(t) && inView(t)) offerBox(t, k);
      }, true);
      document.addEventListener('focusin', function (e) {
        if (filling) return;
        // Tabbing into the waiting password box fills it (before it's offered as an empty box).
        if (held && e.isTrusted && e.target === held.el && Date.now() - lastTab < 1000) release(e.target);
        var k = kindOf(e.target);
        if (!k) return;
        // Suggestions only over a box you can see (a hidden one focused by the page's script put them, and a click
        // meant for the page, on whatever the page chose).
        if (!onScreen(e.target) || !inView(e.target)) return;
        if (e.target === lastOffered && e.target.value) return;
        if (GATED[k] && !byYourHand(e.target)) return;
        offerBox(e.target, k);
      }, true);

      // Offer to save a password when a login form is sent, by you: a click or a key press of yours
      // (isTrusted) in the last few seconds. A page sending its own form by script, with values of its
      // choosing, made Ufolio offer to save them.
      var lastSent = '', lastInput = 0;
      window.addEventListener('pointerdown', function (e) { if (e.isTrusted) lastInput = Date.now(); }, true);
      window.addEventListener('keydown', function (e) { if (e.isTrusted) lastInput = Date.now(); }, true);
      function byYou() { return Date.now() - lastInput < 3000; }
      function capture(scope) {
        if (!byYou()) return;
        captureDetails(scope || document);
        // Only a password you typed or Ufolio filled, as it still is: a page's script changing the box after your click
        // got its own value offered as "Update your saved password?", and one click put it in place of yours.
        var pws = Array.prototype.filter.call((scope || document).querySelectorAll('input[type=password]'), function (p) {
          return p.value && (p.value === p.__ufolioYours || p.value === p.__ufolioFilled);
        });
        if (!pws.length) return;
        var pw = pws[pws.length - 1];
        var form = pw.form || document;
        var users = Array.prototype.filter.call(form.querySelectorAll('input'), function (i) {
          return i !== pw && isTextInput(i) && i.value && (i.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING);
        });
        var hinted = form.querySelector('input[autocomplete~="username"], input[name="identifier"], input[name="username"], input[type="email"]');
        var user = users.length ? users[users.length - 1].value : (hinted && hinted !== pw ? hinted.value || '' : '');
        var key = user + '\u0000' + pw.value;
        // Sent now, so not again as the page goes: with an email and a username box, that one picked the other, and a
        // second login was offered for the same sign-up.
        if (typed.pw === pw.value) typed.pw = '';
        if (key === lastSent) return;
        lastSent = key;
        post({ type: 'submit', username: user.slice(0, 256), password: pw.value.slice(0, 512) });
      }
      document.addEventListener('submit', function (e) { capture(e.target); }, true);
      document.addEventListener('click', function (e) {
        if (!e.isTrusted) return;   // a script's own button.click() isn't you sending the form
        var b = e.target && e.target.closest && e.target.closest('button, input[type=submit], [role=button]');
        // The eye that shows or hides what's typed isn't sending it (hiding it offered to save a half-typed password).
        if (b && /(show|hide|reveal|toggle|view).{0,12}pass|^\s*(show|hide)\s*$/im.test([b.getAttribute('aria-label'), b.getAttribute('title'), b.getAttribute('id'), (b.textContent || '').slice(0, 40)].join('\n'))) return;
        if (b) { var f = b.form || b.closest('form') || document; setTimeout(function () { capture(f); }, 0); }
      }, true);
      document.addEventListener('keydown', function (e) {
        if (!e.isTrusted) return;
        if (e.key === 'Enter' && e.target && e.target.type === 'password') capture(e.target.form || document);
        // Enter in a checkout or address form sends it too.
        else if (e.key === 'Enter' && e.target && e.target.form) { var f = e.target.form; setTimeout(function () { capture(f); }, 0); }
      }, true);

      // A card or your address and details, typed into a form you send: offered to The Vault (once
      // each; never what Ufolio itself filled in, never from boxes you can't see).
      var sentDetails = '';
      // A list, or a box that holds typed text: not a file to choose, a tick box, a round button or a date.
      function takesText(el) { return el instanceof HTMLSelectElement || /^(text|email|tel|search|url|number|month|password)$/.test(el.type); }
      function filledByUfolio(el) { return el.__ufolioFilled !== undefined && el.__ufolioFilled === el.value; }
      function captureDetails(scope) {
        // Filled boxes only, and no more than 60, before the costlier can-you-see-it check.
        var list = Array.prototype.filter.call(scope.querySelectorAll('input, select'), function (el) {
          return el.value && !el.disabled && takesText(el) && el.type !== 'password' && !filledByUfolio(el);
        }).slice(0, 60).filter(function (el) { return el instanceof HTMLSelectElement ? visible(el) : onScreen(el); });
        var card = {}, details = {}, count = 0;
        list.forEach(function (el) {
          var a = ac(el), w = words(el), v = String(el.value).slice(0, 200), part = expiryPart(a, w);
          if (a === 'cc-number' || /card.?num|cc.?num|cardnumber|ccnumber/.test(w)) card.number = v.replace(/[^0-9]/g, '');
          else if (a === 'cc-name' || /name.?on.?card|card.?holder|cc.?name/.test(w)) card.name = v;
          else if (part) card[part] = v;
          else if (el.type !== 'password' && a.indexOf('cc-') !== 0) {
            var key = contactKey(el);
            if (key && !details[key]) { details[key] = el instanceof HTMLSelectElement ? (el.options[el.selectedIndex] || {}).text || v : v; count++; }
          }
        });
        if (card.number && card.number.length >= 12 && card.number.length <= 19) {
          var k = 'c' + card.number;
          if (k !== sentDetails) { sentDetails = k; post({ type: 'card', card: card }); }
          return;
        }
        // An address: a street or postcode, and a name, and at least four things in all.
        if (count >= 4 && (details['address-line1'] || details['street-address'] || details['postal-code']) &&
            (details['name'] || details['given-name'] || details['family-name'])) {
          var d = 'd' + JSON.stringify(details);
          if (d !== sentDetails) { sentDetails = d; post({ type: 'details', fields: details }); }
        }
      }

      // Sign-ins that never send a form (web apps that check the password in the background,
      // and the password step of two-step sign-ins): remember what's typed in a password box,
      // and offer once the page moves on, the box goes away, or the page closes.
      var typed = { user: '', pw: '', href: location.href };
      function userNear(pw) {
        var scope = pw.form || document;
        // Two-step sign-ins keep the username in a hidden field for password managers.
        var hinted = scope.querySelector('input[autocomplete~="username"], input[name="identifier"], input[name="username"], input[type="email"]');
        if (hinted && hinted !== pw && hinted.value) return hinted.value;
        var users = Array.prototype.filter.call(scope.querySelectorAll('input'), function (i) {
          return i !== pw && isTextInput(i) && i.value && (i.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING);
        });
        return users.length ? users[users.length - 1].value : '';
      }
      var watch = null;
      // Only your own typing (or Ufolio's own fill, `putting`): a script setting a password box and firing
      // "input" itself made Ufolio offer to replace your saved password with the script's.
      var putting = false;
      // Typed means keys pressed (or a paste) in that box: a page's own document.execCommand('insertText') also gives
      // a trusted "input", and planted the page's password in a box you never saw as yours to save.
      function keyed(e) {
        var t = e.target;
        if (!e.isTrusted || !(t instanceof HTMLInputElement) || t.type !== 'password') return;
        if (e.type === 'paste' || e.type === 'compositionend' || (e.key && (e.key.length === 1 || e.key === 'Backspace' || e.key === 'Delete'))) t.__ufolioKeyed = true;
      }
      document.addEventListener('keydown', keyed, true);
      document.addEventListener('paste', keyed, true);
      document.addEventListener('compositionend', keyed, true);
      function remember(e) {
        if (!e.isTrusted && !putting) return;
        var t = e.target;
        if (!(t instanceof HTMLInputElement) || t.type !== 'password' || !t.value) return;
        // Each change needs its own key press or paste (spent here): one real key once let the page then insert its own
        // password with execCommand, and that was offered to save as yours. Typing with an input method counts while it's
        // composing (only the keyboard does that).
        if (!putting && !t.__ufolioKeyed && !(e.isComposing)) return;
        if (e.type === 'input') t.__ufolioKeyed = false;
        t.__ufolioYours = t.value;   // what you typed (kept in Ufolio's own world: the page can't see or set it)
        typed.pw = t.value; typed.user = userNear(t); typed.href = location.href; typed.el = t;
        // Only watched from the moment a password is typed until it's offered (no timer otherwise).
        if (!watch) watch = setInterval(check, 700);
      }
      document.addEventListener('input', remember, true);
      document.addEventListener('change', remember, true);
      function flush() {
        if (!typed.pw) return;
        // Still what was typed (or filled) in that box: never a value set some other way since.
        var el = typed.el;
        if (!el || (typed.pw !== el.__ufolioYours && typed.pw !== el.__ufolioFilled)) { typed.pw = ''; return; }
        var key = typed.user + '\u0000' + typed.pw;
        if (key !== lastSent) {
          lastSent = key;
          post({ type: 'submit', username: typed.user.slice(0, 256), password: typed.pw.slice(0, 512) });
        }
        typed.pw = '';
        if (watch) { clearInterval(watch); watch = null; }
      }
      window.addEventListener('pagehide', flush, true);
      function check() {
        if (!typed.pw) { clearInterval(watch); watch = null; return; }
        var boxes = Array.prototype.filter.call(document.querySelectorAll('input[type=password]'), visible);
        if (location.href !== typed.href || !boxes.length) flush();
      }

      // A password filled in by itself waits until you touch that sign-in form: a real click or
      // key press (isTrusted, which a page can't fake) on one of its fields. Otherwise any script
      // on the site (an injected one, a tracker) could add a login box and read your password
      // out of it without you ever seeing the page. Filling the username at once is fine.
      // Sign-in boxes with no <form> (many single-page sites) count from the nearest box that
      // holds the username and a button, and a "Sign in" can be a link or a div acting as a button.
      var held = null, lastTab = 0;
      var CONTROLS = 'input, select, textarea, button, a, [role=button], [type=submit]';
      // Only ever a sign-in form's own few controls. A box put straight on the page made the whole page its form, so
      // your first click on any link handed its password to the script that put it there; and a form round a whole
      // page (some sites have one) did the same. Then only the boxes themselves release it.
      function small(c) { return c && c.querySelectorAll(CONTROLS).length <= 14; }
      function heldScope(pw, user) {
        if (pw.form) return small(pw.form) ? pw.form : null;
        var top = document.body || document.documentElement;
        for (var c = pw.parentElement; c && c !== top; c = c.parentElement) {
          if ((!user || c.contains(user)) && c.querySelector('button, a, [role=button], [type=submit]')) return small(c) ? c : null;
        }
        return null;
      }
      function heldFor(t) {
        if (!held || !t || !t.closest) return false;
        if (t === held.el || t === held.user) return true;
        if (!held.scope) return false;
        var c = t.closest(CONTROLS);
        if (!c) return false;
        return held.scope.contains(c);
      }
      function release(target) {
        var h = held;
        held = null;
        if (!h) return;
        // Checked again now: a box made invisible and slid under your click afterwards isn't filled.
        if (h.user && h.userWaiting && document.contains(h.user) && !h.user.value && !h.user.disabled && !h.user.readOnly &&
            onScreen(h.user) && inView(h.user)) put(h.user, h.username, true);
        if (!h.el || !h.password || !document.contains(h.el) || h.el.value || h.el.disabled || h.el.readOnly || !onScreen(h.el) || !inView(h.el) || paintedOver(h.el)) return;
        if (!h.any && !sameName(nameIn(h.el), h.username)) return;   // you've typed another username: not this one's password
        put(h.el, h.password, true);
        if (target === h.el) lastOffered = h.el;   // just filled: no suggestions over it
      }
      window.addEventListener('pointerdown', function (e) {
        if (e.isTrusted && heldFor(e.target)) release(e.target);
      }, true);
      window.addEventListener('keydown', function (e) {
        if (!e.isTrusted) return;
        if (e.key === 'Tab') lastTab = Date.now();
        if (!heldFor(e.target)) return;
        // Typing your own password into the box: yours wins, nothing is filled.
        if (e.target === held.el && e.key && e.key.length === 1) { held = null; return; }
        // Typing a username of your own: yours stays, and the password waits for a click (checked against the name then).
        if (e.target === held.user && e.key && e.key.length === 1) { held.userWaiting = false; return; }
        release(e.target);
      }, true);
      window.addEventListener('pagehide', function () { held = null; }, true);

      // Filling, in a way that frameworks like React notice. `quiet`: without moving focus (a
      // waiting password filled as you click elsewhere in the form).
      var setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
      function put(el, values, quiet) {
        values = [].concat(values).filter(function (v) { return v != null && v !== ''; });
        if (!el || !values.length) return false;
        if (el instanceof HTMLSelectElement) {
          for (var j = 0; j < values.length; j++) {
            var want = String(values[j]).toLowerCase();
            for (var i = 0; i < el.options.length; i++) {
              var o = el.options[i];
              if (o.value.toLowerCase() === want || o.text.trim().toLowerCase() === want) {
                el.value = o.value;
                el.__ufolioFilled = el.value;
                el.dispatchEvent(new Event('change', { bubbles: true }));
                return true;
              }
            }
          }
          return false;
        }
        if (!quiet) {
          filling = true;   // focusing it to fill it isn't you clicking into it: no suggestions
          try { el.focus(); } finally { filling = false; }
          lastOffered = el;
        }
        setter.call(el, String(values[0]));
        el.__ufolioFilled = el.value;
        putting = true;
        try {
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
        } finally { putting = false; }
        return true;
      }
      // `strict`: only fields you can really see (onScreen), so a 1x1, see-through or off-screen
      // box can't quietly collect your address, phone or card. New-password boxes keep the
      // looser check: what goes in them is a password Ufolio just made. Lists (<select>) keep it
      // too: sites hide the real one, see-through, under their own drop-down (country, expiry),
      // and a list only ever takes one of its own options.
      function fields(scope, strict) {
        return Array.prototype.filter.call(scope.querySelectorAll('input, select'), function (el) {
          return (strict && !(el instanceof HTMLSelectElement) ? onScreen(el) : visible(el)) && !el.disabled && !el.readOnly;
        });
      }
      function contactKey(el) {
        var a = ac(el), w = words(el);
        if (CONTACT[a]) return a;
        if (/first.?name|given/.test(w)) return 'given-name';
        if (/last.?name|surname|family/.test(w)) return 'family-name';
        if (/full.?name|(^|\s)name(\s|$)/.test(w)) return 'name';
        if (el.type === 'email' || /e.?mail/.test(w)) return 'email';
        if (el.type === 'tel' || /phone|mobile|(^|\s)tel/.test(w)) return 'tel';
        if (/company|organi[sz]ation/.test(w)) return 'organization';
        if (/address.?(line)?.?2|apartment|suite|flat/.test(w)) return 'address-line2';
        // The address's parts before the street: "address[city]" or "shipping_address_zip" is a city or a postcode,
        // and used to be given the street.
        if (/city|town/.test(w)) return 'address-level2';
        if (/state|county|province|region/.test(w)) return 'address-level1';
        if (/zip|post.?code|postal/.test(w)) return 'postal-code';
        if (/country/.test(w)) return 'country-name';
        if (/address|street/.test(w)) return 'address-line1';
        return null;
      }

      window.__hushFill = function (kind, data) {
        var active = document.activeElement;
        // Only the form you're in, when there is one.
        var list = fields((active && active.form) || document, kind !== 'newpassword');
        held = null;   // anything filled now replaces a password still waiting
        if (kind === 'newpassword') {
          // Never the box for the password you have now (a change-password form without autocomplete names it only in
          // words): the new one typed there made the change fail.
          // One already typed in is replaced when it's surely for the new password (the box you're in, one marked new, or
          // the first of a password and its confirmation): left as it was, the two didn't match. Nor a sign-in form's box.
          var pws = list.filter(function (el) { return el.type === 'password'; });
          var pair = pws.length === 2 && /confirm|repeat|again|retype|verify/.test(words(pws[1]));
          var boxes = pws.filter(function (el) {
            return kindOf(el) !== 'login' && !/current|old|existing|present/.test(words(el)) &&
              (!el.value || el === active || pair || /\bnew-password\b/.test(ac(el)) || /new|create|confirm|repeat/.test(words(el)));
          });
          boxes.forEach(function (el) { put(el, data.password); });
          return boxes.length > 0;
        }
        if (kind === 'onetimecode') {
          var box = active instanceof HTMLInputElement ? active : null;
          if (!box || !data.code) return false;
          // One box per digit (a row of six): each digit into its own box, in order.
          if (box.maxLength === 1) {
            var row = Array.prototype.filter.call((box.form || (box.parentElement && box.parentElement.parentElement) || document).querySelectorAll('input'), function (el) {
              return el.maxLength === 1 && !el.disabled && !el.readOnly && onScreen(el);
            });
            var start = row.indexOf(box);
            if (start < 0 || row.length - start < data.code.length) start = 0;
            for (var i = 0; i < data.code.length && start + i < row.length; i++) put(row[start + i], data.code[i]);
            return true;
          }
          return put(box, data.code);
        }
        if (kind === 'email') {
          // The box you're in, and a "confirm email" box beside it that's still empty.
          // Only ever an email box: making the address takes a few seconds, and if you'd gone on to your name or a
          // password meanwhile, what you'd typed there was replaced with it.
          var mails = list.filter(function (el) { return isTextInput(el) && (el === active || !el.value) && /e.?mail/.test(words(el) + ' ' + el.type); });
          mails.forEach(function (el) { put(el, data.email); });
          return mails.length > 0;
        }
        if (kind === 'login') {
          // The box you're in first: with no <form> round them, the first on the page was a sign-up's password or a
          // newsletter's email box.
          var mine = list.indexOf(active) !== -1 && kindOf(active) === 'login' ? active : null;
          var pw = mine && mine.type === 'password' ? mine : list.filter(function (el) { return el.type === 'password' && kindOf(el) === 'login'; })[0] ||
            list.filter(function (el) { return el.type === 'password'; })[0];
          var user = mine && mine.type !== 'password' ? mine : list.filter(function (el) { return el.type !== 'password' && kindOf(el) === 'login'; })[0];
          if (data.auto) {
            // Filled by itself as the page loads: only boxes you can see that are still empty.
            pw = Array.prototype.filter.call(document.querySelectorAll('input[type=password]'), function (el) {
              return !el.disabled && !el.readOnly && !el.value && kindOf(el) === 'login' && onScreen(el);
            })[0] || null;
            user = Array.prototype.filter.call(document.querySelectorAll('input'), function (el) {
              return isTextInput(el) && !el.disabled && !el.readOnly && !el.value &&
                (pw ? (kindOf(el) === 'login' && (!pw.form || el.form === pw.form)) : isNameStep(el)) &&
                onScreen(el);
            })[0] || null;
            // Without taking the keys from a box you're typing in elsewhere (a sign-in box that appeared a few seconds
            // later moved them to itself, and the rest of what you typed went into your username).
            // The username waits too, with the password, for you to click or type in this form (see `held`): put in at
            // once, any page learnt who you were there without you doing a thing.
            // (`any`: the site's only login, saved with no username, goes with whatever name is there.)
            var waitUser = !!(user && data.username);
            var pwOk = !!(pw && data.password && (data.any || waitUser || sameName(nameIn(pw), data.username)));
            if (waitUser || pwOk) held = { el: pwOk ? pw : null, user: user, username: data.username, userWaiting: waitUser, any: !!data.any,
                                           password: pwOk ? data.password : null, scope: heldScope(pw || user, user) };
            return !!(pw || user);
          }
          if (user) put(user, data.username);
          if (pw) put(pw, data.password);
          return !!(user || pw);
        }
        var filled = 0;
        list.forEach(function (el) {
          var values = null;
          // A file box ("proof_of_address") can't be given text: it stopped the rest of the form being filled.
          if (!takesText(el) || (kind !== 'card' && el.type === 'password')) return;
          if (kind === 'card') {
            var a = ac(el), w = words(el), part = expiryPart(a, w);
            if (a === 'cc-number' || /card.?num|cc.?num|cardnumber|ccnumber/.test(w)) values = data.number;
            else if (a === 'cc-name' || /name.?on.?card|card.?holder|cc.?name/.test(w)) values = data.name;
            // A browser's own month box takes only "2027-12" (anything else leaves it empty).
            else if (part === 'exp') values = el.type === 'month' ? (data.year && data.year + '-' + data.month2) : data.exp;
            else if (part === 'month') values = [data.month2, data.month, data.monthName];
            else if (part === 'year') values = el.maxLength === 2 ? [data.year2] : [data.year, data.year2];
          } else {
            var key = contactKey(el);
            // An address from The Vault has only the country's name: lists marked "country" were left unfilled.
            if (key) values = key === 'country-name' ? [data['country-name'], data['country']] : key === 'country' ? [data['country'], data['country-name']] : data[key];
          }
          if (values && (el instanceof HTMLSelectElement || !el.value) && put(el, values)) filled++;
        });
        return filled > 0;
      };
    })();
    """#, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
}
