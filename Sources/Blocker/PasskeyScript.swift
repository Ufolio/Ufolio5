import WebKit

/// Passkeys' page script: answers a site's `navigator.credentials.create()` and `.get()` with
/// passkeys kept in The Vault (see PasskeyCenter and Core/Passkeys.swift), the way password
/// managers' extensions do, as WebKit only lets browsers Apple has approved use its own.
///
/// It has to run in the page's own world, as that's where the site calls `navigator.credentials`,
/// so the page can see it and could call the handler itself. That's allowed for: nothing it sends
/// is trusted. The site's origin comes from WebKit, the client data that's signed is made by
/// Ufolio, and nothing is made or signed without you saying yes to Ufolio's own box each time.
enum PasskeyScript {
    static let handlerName = "ufolioPasskey"

    /// With Settings › Passwords' passwords switch, as passkeys are kept with passwords, and only once The Vault is
    /// set up: before that, pages aren't told this Mac can make passkeys (they'd offer, and every try would fail).
    static var isEnabled: Bool { Prefs.bool(Prefs.autofillPasswords) && Vault.isSetUp }

    static let script = WKUserScript(source: #"""
    (function () {
      if (!window.isSecureContext || !navigator.credentials || window.__ufolioPasskeys) return;
      Object.defineProperty(window, '__ufolioPasskeys', { value: true });
      // Ufolio's handler, found when the site asks rather than as the page starts: a page loaded ahead (Head Start)
      // starts before Ufolio listens to it, and once opened in a tab its passkeys were WebKit's own, which never work here.
      function ask(message) {
        var handler = window.webkit && webkit.messageHandlers && webkit.messageHandlers.ufolioPasskey;
        return handler ? handler.postMessage(message) : Promise.resolve({ fallback: true });
      }
      var creds = navigator.credentials;
      var nativeCreate = creds.create.bind(creds), nativeGet = creds.get.bind(creds);

      function bytes(source) {
        if (source instanceof ArrayBuffer) return new Uint8Array(source);
        if (ArrayBuffer.isView(source)) return new Uint8Array(source.buffer, source.byteOffset, source.byteLength);
        return new Uint8Array(0);
      }
      function b64u(source) {
        var b = bytes(source), s = '';
        for (var i = 0; i < b.length; i++) s += String.fromCharCode(b[i]);
        return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
      }
      function buffer(text) {
        var s = String(text || '').replace(/-/g, '+').replace(/_/g, '/');
        while (s.length % 4) s += '=';
        var bin = atob(s), out = new Uint8Array(bin.length);
        for (var i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
        return out.buffer;
      }
      function ids(list) { return (list || []).map(function (c) { return b64u(c.id); }); }
      function fail(name) {
        var messages = { NotAllowedError: 'The operation either timed out or was not allowed.',
                         InvalidStateError: 'A passkey for this account is already saved.',
                         NotSupportedError: 'None of the requested key types are supported.',
                         SecurityError: 'This page may not use passkeys for that site.',
                         AbortError: 'The operation was aborted.' };
        return new DOMException(messages[name] || messages.NotAllowedError, messages[name] ? name : 'NotAllowedError');
      }
      // An object that passes for the browser's own: its prototype's (so `instanceof` holds), with
      // the values as its own properties.
      function shaped(proto, props) {
        var o = Object.create(proto || Object.prototype);
        // Its own values only: in the page's world, anything a site's script added to Object.prototype was copied on too.
        Object.keys(props).forEach(function (k) { Object.defineProperty(o, k, { value: props[k], enumerable: true }); });
        return o;
      }
      function credential(r, registering, wantCredProps) {
        var raw = buffer(r.id);
        var response = registering ? shaped(window.AuthenticatorAttestationResponse && AuthenticatorAttestationResponse.prototype, {
          clientDataJSON: buffer(r.clientDataJSON),
          attestationObject: buffer(r.attestationObject),
          getAuthenticatorData: function () { return buffer(r.authenticatorData); },
          getPublicKey: function () { return buffer(r.publicKey); },
          getPublicKeyAlgorithm: function () { return -7; },
          getTransports: function () { return ['internal']; }
        }) : shaped(window.AuthenticatorAssertionResponse && AuthenticatorAssertionResponse.prototype, {
          clientDataJSON: buffer(r.clientDataJSON),
          authenticatorData: buffer(r.authenticatorData),
          signature: buffer(r.signature),
          userHandle: r.userHandle ? buffer(r.userHandle) : null
        });
        var extensions = wantCredProps ? { credProps: { rk: true } } : {};
        var json = registering ? {
          id: r.id, rawId: r.id, type: 'public-key', authenticatorAttachment: 'platform', clientExtensionResults: extensions,
          response: { clientDataJSON: r.clientDataJSON, attestationObject: r.attestationObject, authenticatorData: r.authenticatorData,
                      publicKey: r.publicKey, publicKeyAlgorithm: -7, transports: ['internal'] }
        } : {
          id: r.id, rawId: r.id, type: 'public-key', authenticatorAttachment: 'platform', clientExtensionResults: {},
          response: { clientDataJSON: r.clientDataJSON, authenticatorData: r.authenticatorData, signature: r.signature, userHandle: r.userHandle || null }
        };
        return shaped(window.PublicKeyCredential && PublicKeyCredential.prototype, {
          id: r.id, rawId: raw, type: 'public-key', authenticatorAttachment: 'platform', response: response,
          getClientExtensionResults: function () { return extensions; },
          toJSON: function () { return json; }
        });
      }
      function run(message, signal, registering, wantCredProps, fallback) {
        if (signal && signal.aborted) return Promise.reject(fail('AbortError'));
        return new Promise(function (resolve, reject) {
          var settled = false;
          // Ufolio is told too (only while it's still asking), so its box goes and the tab can ask again.
          if (signal) signal.addEventListener('abort', function () {
            if (settled) return;
            settled = true;
            reject(fail('AbortError'));
            ask({ type: 'abort' }).then(function () {}, function () {});
          });
          // So does leaving the page: its box stayed up over the next one, and Save or Replace there kept a passkey the
          // site never heard of (and Replace threw away the one that worked).
          window.addEventListener('pagehide', function () {
            if (settled) return;
            settled = true;
            reject(fail('NotAllowedError'));
            ask({ type: 'abort' }).then(function () {}, function () {});
          }, { once: true });
          ask(message).then(function (answer) {
            if (settled) return;
            settled = true;
            if (!answer || answer.fallback) { fallback().then(resolve, reject); return; }
            if (answer.error) { reject(fail(answer.error)); return; }
            // An answer that won't read (a value that isn't base64) is refused: it threw here, and the site's
            // sign-in waited on a promise that never settled.
            try { resolve(credential(answer, registering, wantCredProps)); } catch (e) { reject(fail('NotAllowedError')); }
          }, function () { if (!settled) { settled = true; reject(fail('NotAllowedError')); } });
        });
      }

      creds.create = function (options) {
        var pk = options && options.publicKey;
        // Nor one made quietly after a password sign-in (a "conditional" create): it mustn't show anything, and Ufolio
        // always asks.
        if (!pk || options.mediation === 'conditional') return nativeCreate(options);
        return run({
          type: 'create', rpId: (pk.rp && pk.rp.id) || '', rpName: (pk.rp && pk.rp.name) || '',
          userId: b64u(pk.user && pk.user.id), userName: (pk.user && pk.user.name) || '', displayName: (pk.user && pk.user.displayName) || '',
          challenge: b64u(pk.challenge), algorithms: (pk.pubKeyCredParams || []).map(function (p) { return p.alg; }),
          exclude: ids(pk.excludeCredentials),
          userVerification: (pk.authenticatorSelection && pk.authenticatorSelection.userVerification) || 'preferred'
        }, options.signal, true, !!(pk.extensions && pk.extensions.credProps), function () { return nativeCreate(options); });
      };
      creds.get = function (options) {
        var pk = options && options.publicKey;
        // Passkeys in the address-style list as you type (conditional mediation) aren't offered yet.
        if (!pk || options.mediation === 'conditional') return nativeGet(options);
        return run({ type: 'get', rpId: pk.rpId || '', challenge: b64u(pk.challenge), allow: ids(pk.allowCredentials),
                     userVerification: pk.userVerification || 'preferred' },
                   options.signal, false, false, function () { return nativeGet(options); });
      };

      // Sites ask whether passkeys can be made here before offering to: yes.
      var PKC = window.PublicKeyCredential;
      if (!PKC) {
        PKC = function PublicKeyCredential() { throw new TypeError('Illegal constructor'); };
        Object.defineProperty(window, 'PublicKeyCredential', { value: PKC, configurable: true, writable: true });
      }
      PKC.isUserVerifyingPlatformAuthenticatorAvailable = function () { return Promise.resolve(true); };
      PKC.isConditionalMediationAvailable = function () { return Promise.resolve(false); };
      PKC.getClientCapabilities = function () {
        return Promise.resolve({ passkeyPlatformAuthenticator: true, userVerifyingPlatformAuthenticator: true, conditionalGet: false, conditionalCreate: false, hybridTransport: false });
      };
    })();
    """#, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
}
