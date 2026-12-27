// Fingerprint farbling: small, stable-per-site-per-session noise on the
// surfaces scripts read to tell machines apart. A JavaScript-level measure:
// workers and engine-level traits (fonts, TLS, GPU timing) are not covered.
//
// Runs before any page script, but its traps run afterwards, among whatever
// the page has redefined since. So everything they use is captured here, and
// they never call through a prototype or iterate. All noise is idempotent
// (it sets bits rather than flipping or scaling), so a realm patched twice
// reads the same as one patched once and nothing has to mark it.
(() => {
  'use strict';
  const apply = Reflect.apply;
  const P = Proxy;
  const imul = Math.imul;
  const min = Math.min;
  const ownDesc = Object.getOwnPropertyDescriptor;
  const define = Object.defineProperty;
  const setProto = Object.setPrototypeOf;
  const protoOf = Object.getPrototypeOf;
  const WS = WeakSet;
  const has = WeakSet.prototype.has;
  const add = WeakSet.prototype.add;
  const U8 = Uint8Array;
  const U16 = Uint16Array;
  const U32 = Uint32Array;
  const getterOf = (proto, name) => ownDesc(proto, name)?.get;
  const typed = protoOf(Uint8Array.prototype);
  const lengthOf = getterOf(typed, 'length');
  const bufferOf = getterOf(typed, 'buffer');
  const offsetOf = getterOf(typed, 'byteOffset');
  const kindOf = getterOf(typed, Symbol.toStringTag);
  const frameCount = getterOf(window, 'length');

  // SECRET is the profile's, new each run; RULES is the public suffix list;
  // OFF the sites with protection turned off.
  const SECRET = '{{SECRET}}';
  const RULES = ' {{RULES}} ';
  const OFF = {{OFF}};
  let host = location.hostname;
  const above = location.ancestorOrigins;
  if (above && above.length) {
    try { host = new URL(above[above.length - 1]).hostname; } catch {}
  }
  if (host.endsWith('.')) host = host.slice(0, -1);
  if (OFF.some((d) => host === d || host.endsWith('.' + d))) return;

  // The registrable domain (eTLD+1): a.github.io and b.github.io are two
  // sites, as are a.co.uk and b.co.uk.
  const siteOf = (name) => {
    if (name.startsWith('[') || /^[\d.]+$/.test(name)) return name;
    const labels = name.split('.');
    const from = (i) => labels.slice(Math.max(i, 0)).join('.');
    const listed = (rule) => RULES.includes(' ' + rule + ' ');
    // Longest suffix first: the first rule that matches is the one.
    for (let i = 0; i < labels.length - 1; i++) {
      if (listed('!' + from(i))) return from(i);
      if (listed(from(i)) || listed('*.' + from(i + 1))) return from(i - 1);
    }
    return from(labels.length - 2);
  };
  // SHA-256 (ASCII in, the first word out), so that a site's seed says
  // nothing about the secret or about any other site's.
  const sha256 = (text) => {
    const primes = [];
    for (let n = 2; primes.length < 64; n++) {
      if (primes.every((p) => n % p)) primes.push(n);
    }
    const frac = (x) => ((x - Math.floor(x)) * 4294967296) >>> 0;
    const k = primes.map((p) => frac(Math.cbrt(p)));
    const h = primes.slice(0, 8).map((p) => frac(Math.sqrt(p)));
    const words = new Uint32Array((((text.length + 8) >> 6) + 1) * 16);
    for (let i = 0; i < text.length; i++) {
      words[i >> 2] |= text.charCodeAt(i) << (24 - (i % 4) * 8);
    }
    words[text.length >> 2] |= 0x80 << (24 - (text.length % 4) * 8);
    words[words.length - 1] = text.length * 8;
    const rot = (x, n) => (x >>> n) | (x << (32 - n));
    const w = new Uint32Array(64);
    for (let block = 0; block < words.length; block += 16) {
      let [a, b, c, d, e, f, g, last] = h;
      for (let i = 0; i < 64; i++) {
        w[i] = i < 16 ? words[block + i]
            : w[i - 16] + w[i - 7] +
              (rot(w[i - 15], 7) ^ rot(w[i - 15], 18) ^ (w[i - 15] >>> 3)) +
              (rot(w[i - 2], 17) ^ rot(w[i - 2], 19) ^ (w[i - 2] >>> 10));
        const t1 = (last + (rot(e, 6) ^ rot(e, 11) ^ rot(e, 25)) +
                    ((e & f) ^ (~e & g)) + k[i] + w[i]) >>> 0;
        const t2 = ((rot(a, 2) ^ rot(a, 13) ^ rot(a, 22)) +
                    ((a & b) ^ (a & c) ^ (b & c))) >>> 0;
        [a, b, c, d, e, f, g, last] =
            [(t1 + t2) >>> 0, a, b, c, (d + t1) >>> 0, e, f, g];
      }
      [a, b, c, d, e, f, g, last].forEach((v, i) => { h[i] = (h[i] + v) >>> 0; });
    }
    return h[0];
  };
  const seed = sha256(SECRET + '|' + siteOf(host));

  const mix = (i) => {
    let h = imul(seed ^ i, 2654435761) >>> 0;
    h = imul(h ^ (h >>> 15), 2246822519) >>> 0;
    return (h ^ (h >>> 13)) >>> 0;
  };
  // Sets the lowest bit of about one colour value in sixteen.
  const noise = (data) => {
    const n = apply(lengthOf, data, []);
    if (apply(kindOf, data, []) === 'Float16Array') {
      // A canvas read in half floats: its own low bits.
      const bits = new U16(apply(bufferOf, data, []), apply(offsetOf, data, []), n);
      for (let i = 0; i < n; i++) {
        if ((i & 3) !== 3 && (bits[i] & 0x7c00) !== 0x7c00 && (bits[i] & 0x7fff)) {
          bits[i] = (bits[i] & ~31) | (mix(i) & 31);
        }
      }
      return;
    }
    for (let i = 0; i < n; i++) {
      const m = mix(i);
      if ((i & 3) !== 3 && (m & 15) === 0) data[i] = (data[i] & 254) | ((m >>> 8) & 1);
    }
  };
  // The same for float samples: the low bits of the mantissa. Silence stays.
  const noiseFloats = (values) => {
    if (apply(kindOf, values, []) !== 'Float32Array') return;
    const n = apply(lengthOf, values, []);
    const bits = new U32(apply(bufferOf, values, []), apply(offsetOf, values, []), n);
    for (let i = 0; i < n; i++) {
      const finite = (bits[i] & 0x7f800000) !== 0x7f800000;
      if (finite && bits[i] << 1) bits[i] = (bits[i] & ~127) | (mix(i) & 127);
    }
  };

  const patched = new WS();
  const patch = (w) => {
    let canvasProto;
    try { canvasProto = w.HTMLCanvasElement.prototype; } catch { return; }
    if (apply(has, patched, [canvasProto])) return;
    apply(add, patched, [canvasProto]);

    // Proxies keep "[native code]", the name and the length. No prototypes on
    // the handler or the descriptor: the page's Object.prototype would be
    // asked for traps and accessors.
    const wrap = (proto, name, trap) => {
      if (!proto) return;
      const d = ownDesc(proto, name);
      if (!d) return;
      setProto(d, null);
      const key = d.value ? 'value' : 'get';
      if (!d[key]) return;
      d[key] = new P(d[key], { __proto__: null, apply: trap });
      define(proto, name, d);
    };
    // Runs `after` on what the native function returned.
    const then = (proto, name, after) => wrap(proto, name, (target, self, args) => {
      const value = apply(target, self, args);
      after(value, args, self);
      return value;
    });
    const proto = (name) => w[name]?.prototype;

    const C2D = proto('CanvasRenderingContext2D');
    const O2D = proto('OffscreenCanvasRenderingContext2D');
    const rawGet = C2D.getImageData;
    const rawPut = C2D.putImageData;
    const rawDraw = C2D.drawImage;
    const offGet = O2D?.getImageData;
    const offPut = O2D?.putImageData;
    const offDraw = O2D?.drawImage;
    const imageData = getterOf(w.ImageData.prototype, 'data');
    const makeElement = w.document.createElement;
    const doc = w.document;
    const context = canvasProto.getContext;
    const width = ownDesc(canvasProto, 'width');
    const height = ownDesc(canvasProto, 'height');
    const noiseImage = (image) => noise(apply(imageData, image, []));
    then(C2D, 'getImageData', noiseImage);
    then(O2D, 'getImageData', noiseImage);

    const copyOf = (canvas) => {
      const x = apply(width.get, canvas, []);
      const y = apply(height.get, canvas, []);
      if (!x || !y) return canvas;
      const copy = apply(makeElement, doc, ['canvas']);
      apply(width.set, copy, [x]);
      apply(height.set, copy, [y]);
      const ctx = apply(context, copy, ['2d']);
      apply(rawDraw, ctx, [canvas, 0, 0]);
      const image = apply(rawGet, ctx, [0, 0, x, y]);
      noiseImage(image);
      apply(rawPut, ctx, [image, 0, 0]);
      return copy;
    };
    const exported = (target, self, args) => apply(target, copyOf(self), args);
    wrap(canvasProto, 'toDataURL', exported);
    wrap(canvasProto, 'toBlob', exported);

    const Off = w.OffscreenCanvas;
    if (Off) {
      const offContext = Off.prototype.getContext;
      const offWidth = getterOf(Off.prototype, 'width');
      const offHeight = getterOf(Off.prototype, 'height');
      wrap(Off.prototype, 'convertToBlob', (target, self, args) => {
        const x = apply(offWidth, self, []);
        const y = apply(offHeight, self, []);
        if (!x || !y) return apply(target, self, args);
        const copy = new Off(x, y);
        const ctx = apply(offContext, copy, ['2d']);
        apply(offDraw, ctx, [self, 0, 0]);
        const image = apply(offGet, ctx, [0, 0, x, y]);
        noiseImage(image);
        apply(offPut, ctx, [image, 0, 0]);
        return apply(target, copy, args);
      });
    }

    const noisePixels = (value, args) => {
      let kind;
      try { kind = apply(kindOf, args[6], []); } catch { return; }
      if (kind === 'Uint8Array') noise(args[6]);
      else if (kind === 'Float32Array') noiseFloats(args[6]);
    };
    const noiseBuffer = (value, args) => {
      let kind;
      try { kind = apply(kindOf, args[2], []); } catch { return; }
      if (kind === 'Uint8Array') noise(args[2]);
      else if (kind === 'Float32Array') noiseFloats(args[2]);
    };
    const gpu = (target, self, args) => {
      // Read once ('37445' works too, and an object can answer differently the
      // second time), then handed to the engine as that number.
      const what = +args[0];
      args[0] = what;
      const value = apply(target, self, args);
      if (value === null) return value;
      // UNMASKED_VENDOR_WEBGL and UNMASKED_RENDERER_WEBGL name the GPU.
      if (what === 0x9245) return 'Google Inc.';
      if (what === 0x9246) return 'ANGLE (Generic GPU)';
      return value;
    };
    const gl1 = proto('WebGLRenderingContext');
    const gl2 = proto('WebGL2RenderingContext');
    then(gl1, 'readPixels', noisePixels);
    then(gl2, 'readPixels', noisePixels);
    then(gl2, 'getBufferSubData', noiseBuffer);
    wrap(gl1, 'getParameter', gpu);
    wrap(gl2, 'getParameter', gpu);

    const AB = proto('AudioBuffer');
    then(AB, 'getChannelData', (samples) => noiseFloats(samples));
    then(AB, 'copyFromChannel', (value, args) => noiseFloats(args[0]));
    const AN = proto('AnalyserNode');
    then(AN, 'getFloatFrequencyData', (value, args) => noiseFloats(args[0]));
    then(AN, 'getFloatTimeDomainData', (value, args) => noiseFloats(args[0]));
    const noiseBytes = (value, args) => {
      let n;
      try { n = apply(lengthOf, args[0], []); } catch { return; }
      for (let i = 0; i < n; i++) {
        const m = mix(i);
        if ((m & 15) === 0) args[0][i] = (args[0][i] & 254) | ((m >>> 8) & 1);
      }
    };
    then(AN, 'getByteFrequencyData', noiseBytes);
    then(AN, 'getByteTimeDomainData', noiseBytes);

    // Caps, not replacements: capping twice changes nothing.
    const cores = [2, 4, 8][mix(2) % 3];
    const memory = [2, 4, 8][mix(3) % 3];
    const nav = proto('Navigator');
    wrap(nav, 'hardwareConcurrency', (target, self, args) => min(apply(target, self, args), cores));
    wrap(nav, 'deviceMemory', (target, self, args) => min(apply(target, self, args), memory));

    // Reduce high-entropy Client Hints exposure (without leaking prototype hooks).
    const uaData = proto('NavigatorUAData');
    const pThen = ownDesc(w.Promise?.prototype || {}, 'then')?.value;
    if (uaData && pThen) {
      wrap(uaData, 'getHighEntropyValues', (target, self, args) => {
        const res = apply(target, self, args);
        if (!res) return res;
        try {
          return apply(pThen, res, [(v) => {
            if (!v || typeof v !== 'object') return v;
            const out = { __proto__: null };
            const copy = (k) => { const d = ownDesc(v, k); if (d) out[k] = d.value; };
            copy('brands'); copy('mobile'); copy('platform');
            const blank = (k, val) => { if (ownDesc(v, k)) out[k] = val; };
            blank('architecture', '');
            blank('bitness', '');
            blank('model', '');
            blank('platformVersion', '');
            blank('uaFullVersion', '');
            blank('fullVersionList', []);
            blank('wow64', false);
            return out;
          }]);
        } catch { return res; }
      });
    }

    // New windows and frames must not be a way to the untouched functions:
    // patch them before the code that made them gets to look.
    const sweep = () => {
      let n;
      try { n = apply(frameCount, w, []); } catch { return; }
      for (let i = 0; i < n; i++) {
        try { patch(w[i]); } catch {}
      }
    };
    const reach = (name, of) => then(proto(name), of, (value) => {
      try { patch(of === 'contentWindow' ? value : value?.defaultView); } catch {}
    });
    reach('HTMLIFrameElement', 'contentWindow');
    reach('HTMLIFrameElement', 'contentDocument');
    reach('HTMLFrameElement', 'contentWindow');
    reach('HTMLFrameElement', 'contentDocument');
    reach('HTMLObjectElement', 'contentWindow');
    reach('HTMLObjectElement', 'contentDocument');
    then(w, 'open', (value) => { try { patch(value); } catch {} });

    // Every way of putting a frame into a document makes window[n] work at
    // once.
    const swept = (name, methods) => {
      const p = proto(name);
      for (let i = 0; i < methods.length; i++) then(p, methods[i], sweep);
    };
    const parent = ['append', 'prepend', 'replaceChildren', 'moveBefore'];
    const sibling = ['after', 'before', 'replaceWith'];
    swept('Node', ['appendChild', 'insertBefore', 'replaceChild']);
    swept('Element', ['insertAdjacentElement', 'insertAdjacentHTML', 'setHTMLUnsafe', 'setHTML']);
    swept('Element', parent);
    swept('Element', sibling);
    swept('CharacterData', sibling);
    swept('DocumentType', sibling);
    swept('Document', parent);
    swept('DocumentFragment', parent);
    swept('Document', ['write', 'writeln', 'execCommand']);
    swept('Range', ['insertNode', 'surroundContents']);
    const setters = (name, properties) => {
      const p = proto(name);
      if (!p) return;
      for (let i = 0; i < properties.length; i++) {
        const d = ownDesc(p, properties[i]);
        if (!d || !d.set) continue;
        setProto(d, null);
        d.set = new P(d.set, { __proto__: null, apply: (target, self, args) => {
          apply(target, self, args);
          sweep();
        } });
        define(p, properties[i], d);
      }
    };
    setters('Element', ['innerHTML', 'outerHTML']);
    setters('ShadowRoot', ['innerHTML']);
    // Frames the parser made: observers run before its next script does.
    try {
      new w.MutationObserver(sweep).observe(w.document, { childList: true, subtree: true });
    } catch {}
    sweep();
  };
  patch(window);
})();
