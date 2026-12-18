/* Minimal Web-API shims so the upstream algorithm worker can run in
   JavaScriptCore. tvOS has no WebKit, so AbortSignal/TextEncoder/atob/etc.
   are absent; the upstream worker is pure computation and only needs these
   at module-load time plus its UTF-8/base64 helpers. */
(function (g) {
  g.__hgResult = null;

  var cryptoObj = {
    getRandomValues: function (a) {
      for (var i = 0; i < a.length; i++) a[i] = Math.floor(Math.random() * 4294967296);
      return a;
    }
  };
  cryptoObj.randomUUID = function () {
    var b = cryptoObj.getRandomValues(new Uint8Array(16));
    b[6] = (b[6] & 15) | 64;
    b[8] = (b[8] & 63) | 128;
    var h = [];
    for (var i = 0; i < 16; i++) h.push(("0" + b[i].toString(16)).slice(-2));
    return h.slice(0, 4).join("") + "-" + h.slice(4, 6).join("") + "-" +
           h.slice(6, 8).join("") + "-" + h.slice(8, 10).join("") + "-" +
           h.slice(10, 16).join("");
  };
  if (typeof g.crypto === "undefined") g.crypto = cryptoObj;
  else {
    if (!g.crypto.getRandomValues) g.crypto.getRandomValues = cryptoObj.getRandomValues;
    if (!g.crypto.randomUUID) g.crypto.randomUUID = cryptoObj.randomUUID;
  }

  g.self = { crypto: cryptoObj, postMessage: function (m) { g.__hgResult = m; } };

  if (typeof g.setTimeout === "undefined") g.setTimeout = function () { return 0; };
  if (typeof g.clearTimeout === "undefined") g.clearTimeout = function () {};
  if (typeof g.setImmediate === "undefined") g.setImmediate = function () { return 0; };

  if (typeof g.DOMException === "undefined") {
    g.DOMException = function (message, name) {
      this.message = String(message || "");
      this.name = String(name || "Error");
    };
    g.DOMException.prototype.toString = function () { return this.name + ": " + this.message; };
  }

  if (typeof g.AbortController === "undefined" || typeof g.AbortSignal === "undefined") {
    function Signal() { this.aborted = false; this.reason = undefined; this.onabort = null; this._listeners = []; }
    Signal.prototype.addEventListener = function (type, fn) { if (type === "abort") this._listeners.push(fn); };
    Signal.prototype.removeEventListener = function (type, fn) {
      var i = this._listeners.indexOf(fn);
      if (i >= 0) this._listeners.splice(i, 1);
    };
    Signal.prototype.throwIfAborted = function () {
      if (this.aborted) throw new g.DOMException("已取消", "AbortError");
    };
    Signal.timeout = function (t) {
      var c = new g.AbortController();
      g.setTimeout(function () { c.abort(new g.DOMException("超时", "TimeoutError")); }, t);
      return c.signal;
    };
    Signal.any = function (signals) {
      var c = new g.AbortController();
      for (var i = 0; i < signals.length; i++) {
        if (signals[i].aborted) { c.abort(); break; }
        signals[i].addEventListener("abort", function () { c.abort(); });
      }
      return c.signal;
    };
    Signal.abort = function (reason) { var c = new g.AbortController(); c.abort(reason); return c.signal; };
    function Controller() { this.signal = new Signal(); }
    Controller.prototype.abort = function (reason) {
      if (this.signal.aborted) return;
      this.signal.aborted = true;
      this.signal.reason = reason;
      if (this.signal.onabort) this.signal.onabort();
      for (var i = 0; i < this.signal._listeners.length; i++) this.signal._listeners[i]();
    };
    g.AbortController = Controller;
    g.AbortSignal = Signal;
  }

  var B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  // JavaScriptCore's built-in atob keeps the '=' padding as NUL bytes
  // ("YQ==" -> 3 bytes), unlike browsers / V8. Override unconditionally.
  if (typeof g.atob !== "function" || g.atob("YQ==").length !== 1) {
    g.atob = function (s) {
      s = String(s || "").replace(/=+$/, "").replace(/\s/g, "");
      var out = "", i = 0, a, b, c, d;
      while (i < s.length) {
        a = B64.indexOf(s.charAt(i++)); b = B64.indexOf(s.charAt(i++));
        // indexOf("") is 0 in JS, so guard the (now padding-free) tail.
        c = i < s.length ? B64.indexOf(s.charAt(i++)) : -1;
        d = i < s.length ? B64.indexOf(s.charAt(i++)) : -1;
        if (a < 0 || b < 0) break;
        out += String.fromCharCode((a << 2) | (b >> 4));
        if (c >= 0) out += String.fromCharCode(((b & 15) << 4) | (c >> 2));
        if (d >= 0) out += String.fromCharCode(((c & 3) << 6) | d);
      }
      return out;
    };
  }
  if (typeof g.btoa === "undefined") {
    g.btoa = function (s) {
      s = String(s); var out = "", i = 0, a, b, c;
      while (i < s.length) {
        a = s.charCodeAt(i++); b = s.charCodeAt(i++); c = s.charCodeAt(i++);
        out += B64.charAt(a >> 2);
        out += B64.charAt(((a & 3) << 4) | ((b || 0) >> 4));
        out += isNaN(b) ? "=" : B64.charAt(((b & 15) << 2) | ((c || 0) >> 6));
        out += isNaN(c) ? "=" : B64.charAt(c & 63);
      }
      return out;
    };
  }

  if (typeof g.TextEncoder === "undefined") {
    g.TextEncoder = function () {};
    g.TextEncoder.prototype.encode = function (s) {
      s = String(s); var out = [];
      for (var i = 0; i < s.length; i++) {
        var c = s.charCodeAt(i), cp;
        if (c < 0x80) out.push(c);
        else if (c < 0x800) out.push(0xc0 | (c >> 6), 0x80 | (c & 63));
        else if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
          cp = 0x10000 + ((c - 0xd800) << 10) + (s.charCodeAt(++i) - 0xdc00);
          out.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 63), 0x80 | ((cp >> 6) & 63), 0x80 | (cp & 63));
        } else out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
      }
      return new Uint8Array(out);
    };
  }
  if (typeof g.TextDecoder === "undefined") {
    g.TextDecoder = function () {};
    g.TextDecoder.prototype.decode = function (a) {
      var arr = (a && a.length != null) ? a : new Uint8Array(0), out = "", i = 0, b, cp;
      while (i < arr.length) {
        b = arr[i++];
        if (b < 0x80) cp = b;
        else if (b < 0xe0) cp = ((b & 31) << 6) | (arr[i++] & 63);
        else if (b < 0xf0) cp = ((b & 15) << 12) | ((arr[i++] & 63) << 6) | (arr[i++] & 63);
        else cp = ((b & 7) << 18) | ((arr[i++] & 63) << 12) | ((arr[i++] & 63) << 6) | (arr[i++] & 63);
        if (cp > 0xffff) { cp -= 0x10000; out += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 1023)); }
        else out += String.fromCharCode(cp);
      }
      return out;
    };
  }
})(typeof globalThis !== "undefined" ? globalThis : this);
