/* Suffe — Piper sesli okuma işçisi (deneme).
   Metni espeak-ng ile fonemlere çevirir, Piper (VITS) modelini onnxruntime-web ile çalıştırır.
   İndirilen dosyalar tarayıcının Cache Storage'ında ('suffe-piper-v1') saklanır. */
let O = null, sess = null, cfg = null, phonMod = null, phonData = null, voiceKey = null, B = null;
const CACHE = 'suffe-piper-v1';

async function get(url, label) {
  let c = null;
  try { c = await caches.open(CACHE); const hit = await c.match(url); if (hit) return await hit.arrayBuffer(); } catch (e) { c = null; }
  const res = await fetch(url);
  if (!res.ok) throw new Error(label + ' indirilemedi (' + res.status + ')');
  const total = +(res.headers.get('content-length') || 0);
  const rd = res.body.getReader(); const parts = []; let got = 0, last = 0;
  for (;;) {
    const { done, value } = await rd.read(); if (done) break;
    parts.push(value); got += value.length;
    const now = Date.now(); if (now - last > 200) { last = now; postMessage({ type: 'prog', label, got, total }); }
  }
  postMessage({ type: 'prog', label, got, total: total || got });
  const buf = new Uint8Array(got); let o = 0; for (const p of parts) { buf.set(p, o); o += p.length; }
  if (c) { try { await c.put(url, new Response(buf.slice().buffer)); } catch (e) {} }
  return buf.buffer;
}
async function getFirst(urls, label) {
  let err; for (const u of urls) { try { return await get(u, label); } catch (e) { err = e; } } throw err;
}

async function init(m) {
  B = m;
  if (!O) {
    importScripts(m.ortBase + 'ort.wasm.min.js'); O = self.ort;
    O.env.wasm.numThreads = 1; ort.env.wasm.proxy = false;
    const w = await get(m.ortBase + 'ort-wasm-simd.wasm', 'Motor');
    const url = URL.createObjectURL(new Blob([w], { type: 'application/wasm' }));
    O.env.wasm.wasmPaths = { 'ort-wasm-simd.wasm': url, 'ort-wasm.wasm': url };
  }
  if (!phonMod) {
    importScripts(m.phonJs);
    const [wasm, data] = await Promise.all([get(m.pwBase + '.wasm', 'Fonetik'), get(m.pwBase + '.data', 'Sözlük')]);
    phonMod = await WebAssembly.compile(wasm); phonData = data;
  }
  if (voiceKey !== m.voice.key) {
    sess = null; cfg = null;
    cfg = JSON.parse(new TextDecoder().decode(await getFirst(m.voice.json, 'Ayar')));
    const model = await getFirst(m.voice.onnx, 'Ses modeli');
    sess = await O.InferenceSession.create(model, { executionProviders: ['wasm'] });
    voiceKey = m.voice.key;
  }
  postMessage({ type: 'ready', sr: cfg.audio.sample_rate, ls: cfg.inference.length_scale });
}

function phonemize(text, voice) {
  // espeak-ng ile fonemlere çevirir; her cümle ayrı satır olarak gelir, hepsi toplanır
  return new Promise((res, rej) => {
    const lines = [];
    self.createPiperPhonemize({
      print: l => { try { lines.push(JSON.parse(l).phoneme_ids); } catch (e) {} },
      printErr: () => {},
      instantiateWasm: (imp, cb) => { WebAssembly.instantiate(phonMod, imp).then(i => cb(i, phonMod)); return {}; },
      getPreloadedPackage: () => phonData,
      locateFile: f => f,
    }).then(M => {
      try { M.callMain(['-l', voice || cfg.espeak.voice, '--input', JSON.stringify([{ text }]), '--espeak_data', '/espeak-ng-data']); } catch (e) {}
      lines.length ? res(lines) : rej(new Error('fonem üretilemedi'));
    }, rej);
  });
}
// Yabancı dilin Türkçe seste olmayan sesleri en yakın Türkçe seslere çevrilir (Türk spikerin yabancı adı söyleyişi gibi)
const FIX = {'ð':['d'],'θ':['t'],'ɐ':['a'],'ɑ':['a'],'ə':['ɛ'],'ɚ':['ɛ','ɾ'],'ɝ':['œ','ɾ'],'ɜ':['œ'],'ʲ':[],'x':['h'],'ʁ':['ɾ'],'̃':['n'],'ɒ':['ɔ'],'ʌ':['a'],'ç':['h'],'ŋ':['n','ɡ'],'ʏ':['y'],'ɵ':['ø'],'ɨ':['ɯ'],'ʔ':[],'ɬ':['l'],'ɕ':['ʃ'],'ʎ':['l','j'],'ɲ':['n','j'],'ɥ':['y'],'ʰ':[],'ˑ':[],'ɘ':['ɛ'],'ɞ':['œ'],'ɤ':['ɯ'],'ʉ':['y'],'ʍ':['w'],'ɱ':['m'],'ɣ':['ɡ'],'β':['v'],'ʋ':['v'],'ɦ':['h'],'ɹ':['ɾ']};
let ID2 = null;
const memo = new Map();
async function symbols(seg) {
  const key = seg.l + '|' + seg.t;
  if (seg.l !== 'tr' && memo.has(key)) return memo.get(key);
  const lines = await phonemize(seg.t, seg.l === 'tr' ? cfg.espeak.voice : seg.l);
  const out = [];
  lines.forEach((ids, n) => {
    if (n) out.push(' ');
    for (const id of ids) {
      const s = ID2[id]; if (s == null || s === '^' || s === '$' || s === '_') continue;
      if (seg.l !== 'tr' && FIX[s]) out.push(...FIX[s]); else out.push(s);
    }
  });
  if (seg.l !== 'tr') { if (memo.size > 500) memo.clear(); memo.set(key, out); }
  return out;
}
async function idsOf(part) {
  const M = cfg.phoneme_id_map;
  if (!ID2) { ID2 = {}; for (const [k, v] of Object.entries(M)) ID2[v[0]] = k; }
  const segs = typeof part === 'string' ? [{ l: 'tr', t: part }] : part;
  const syms = [];
  for (const sg of segs) {
    if (!sg.t || !sg.t.trim()) continue;
    const s = await symbols(sg);
    if (syms.length && !sg.j) syms.push(' ');
    syms.push(...s);
  }
  const ids = [...M['^'], ...M['_']];
  for (const s of syms) { const v = M[s]; if (v) ids.push(...v, ...M['_']); }
  ids.push(...M['$']);
  return ids;
}

async function synth(m) {
  const sr = cfg.audio.sample_rate, gap = new Float32Array(Math.round(sr * 0.12));
  const outs = [];
  for (const t of m.parts) {
    const ids = await idsOf(t);
    const inf = cfg.inference;
    const feeds = {
      input: new O.Tensor('int64', BigInt64Array.from(ids, BigInt), [1, ids.length]),
      input_lengths: new O.Tensor('int64', BigInt64Array.from([BigInt(ids.length)]), [1]),
      scales: new O.Tensor('float32', Float32Array.from([inf.noise_scale, m.ls, inf.noise_w]), [3]),
    };
    if (cfg.num_speakers > 1) feeds.sid = new O.Tensor('int64', BigInt64Array.from([0n]), [1]);
    const r = await sess.run(feeds);
    outs.push(r.output.data, gap);
  }
  const n = outs.reduce((a, x) => a + x.length, 0), pcm = new Float32Array(n); let o = 0;
  for (const x of outs) { pcm.set(x, o); o += x.length; }
  return pcm;
}

self.onmessage = async e => {
  const m = e.data;
  try {
    if (m.type === 'init') await init(m);
    else if (m.type === 'synth') { const t0 = Date.now(); const pcm = await synth(m); postMessage({ type: 'audio', id: m.id, key: m.key, pcm, sr: cfg.audio.sample_rate, ms: Date.now() - t0 }, [pcm.buffer]); }
    else if (m.type === 'flush') { try { await caches.delete(CACHE); } catch (x) {} voiceKey = null; postMessage({ type: 'flushed' }); }
  } catch (err) { postMessage({ type: 'error', id: m.id, msg: String(err && err.message || err) }); }
};
