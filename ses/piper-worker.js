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
  if (!LEX) { try { const j = JSON.parse(new TextDecoder().decode(await get(new URL('tr-lex.json', self.location.href).href, 'Telaffuz sözlüğü'))); LEX = j.lex || {}; } catch (e) { LEX = {}; } }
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
// --- TDK telaffuz sözlüğü: uzun ünlüler (hafıza → ha:fıza) ve ince ünsüzler (hikâye, ilan, lazım) ---
let LEX = null;
const VOW = 'aeıioöuüâîû', VSYM = new Set([...'aeiouyøɯœɛɔɪʊæɑə']);
const SUFS = 'ı i u ü a e ın in un ün nın nin nun nün da de ta te dan den tan ten nda nde ndan nden la le lar ler ya ye yı yi yu yü sı si su sü nı ni nu nü na ne ki ca ce ça çe cı ci cu cü çı çi çu çü lı li lu lü sız siz suz süz lık lik luk lük dır dir dur dür tır tir tur tür mız miz muz müz ken sal sel yla yle ıyla iyle uyla üyle ydı ydi dı di du dü tı ti tu tü ıdır idir'.split(' ').sort((a, b) => b.length - a.length);
const parses = (r, d) => r === '' || (d < 3 && SUFS.some(s => r.startsWith(s) && parses(r.slice(s.length), d + 1)));
const nvow = s => [...s].filter(c => VOW.includes(c)).length;
function specOf(sp){ const u = sp.match(/u([\d.]+)/), p = sp.match(/p([\d.]+)/); const r = sp.replace(/u[\d.]*|p[\d.]*/g, ''); return {L: u ? u[1].split('.').map(Number) : [], P: p ? p[1].split('.').map(Number) : [], l: r.includes('l'), a: r.includes('a'), s: r.endsWith('s')}; }
function lexFind(w){
  if (!LEX) return null;
  if (LEX[w]) return {st: w, sp: specOf(LEX[w]), rest: ''};
  for (let k = w.length - 1; k >= 4; k--){
    const st = w.slice(0, k); if (!LEX[st]) continue;
    const sp = specOf(LEX[st]), nv = nvow(st);
    if (sp.a) continue;   // tarihî/tarih+i gibi karışabilen -î sıfatları yalnız tam eşleşmede
    if (parses(w.slice(k), 0)) return {st, sp, rest: w.slice(k)};
  }
  return null;
}
function lexInfo(tok){
  const w = tok.replace(/['’].*$/, '').replace(/I/g, 'ı').replace(/İ/g, 'i').toLowerCase().replace(/[^a-zçğıöşüâîû]/g, '');
  if (w.length < 3) return null;
  const f = lexFind(w);
  let L = [], P = [], l = false;
  if (f){ const nv = nvow(f.st), vsuf = !!f.rest && VOW.includes(f.rest[0]); L = f.sp.L.filter(k => !f.sp.s || k < nv || vsuf); P = f.sp.P.slice(); l = f.sp.l; }
  // yazıda şapkalı kâ, kû, gâ: önceki ünsüz incelir
  let vi = 0; for (let i = 0; i < w.length; i++){ if (VOW.includes(w[i])){ vi++; if ('âû'.includes(w[i]) && i > 0 && 'kg'.includes(w[i - 1]) && !P.includes(vi)) P.push(vi); } }
  return (L.length || P.length || l) ? {L, P, l} : null;
}
function adjust(syms, info){
  const out = syms.slice(); let vi = 0;
  for (let i = 0; i < out.length; i++){
    if (!VSYM.has(out[i])) continue; vi++;
    if (info.P.includes(vi)){ let j = i - 1; while (j >= 0 && 'ˈˌː'.includes(out[j])) j--; if (j >= 0){ if (out[j] === 'k') out[j] = 'c'; else if (out[j] === 'ɡ') out[j] = 'ɟ'; else if (out[j] === 'ɫ') out[j] = 'l'; } }
    if (info.L.includes(vi) && out[i + 1] !== 'ː'){ out.splice(i + 1, 0, 'ː'); i++; }
  }
  return info.l ? out.map(s => s === 'ɫ' ? 'l' : s) : out;
}
const memo = new Map();
async function symbols(seg) {
  if (seg.l === 'tr' && LEX && !seg.raw) {
    const toks = seg.t.split(/\s+/).filter(Boolean), out = []; let plain = [];
    const flush = async () => { if (plain.length) { const s = await symbols({ l: 'tr', t: plain.join(' '), raw: 1 }); if (out.length) out.push(' '); out.push(...s); plain = []; } };
    for (const tk of toks) {
      const info = lexInfo(tk);
      if (!info) { plain.push(tk); continue; }
      await flush();
      const mk = 'lx|' + tk; let s = memo.get(mk);
      if (!s) { s = adjust(await symbols({ l: 'tr', t: tk, raw: 1 }), info); memo.set(mk, s); }
      if (out.length) out.push(' '); out.push(...s);
    }
    await flush();
    return out;
  }
  const key = seg.l + '|' + seg.t;
  if ((seg.l !== 'tr' || seg.t.length < 40) && memo.has(key)) return memo.get(key);
  const lines = await phonemize(seg.t, seg.l === 'tr' ? cfg.espeak.voice : seg.l);
  const out = [];
  lines.forEach((ids, n) => {
    if (n) out.push(' ');
    for (const id of ids) {
      const s = ID2[id]; if (s == null || s === '^' || s === '$' || s === '_') continue;
      if (seg.l !== 'tr' && FIX[s]) out.push(...FIX[s]); else out.push(s);
    }
  });
  if (seg.l !== 'tr' || seg.t.length < 40) { if (memo.size > 3000) memo.clear(); memo.set(key, out); }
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
  return ids.filter((x, k) => !(x === M[' '][0] && ids[k - 2] === M[' '][0]));
}

async function synth(m) {
  const sr = cfg.audio.sample_rate, gap = new Float32Array(Math.round(sr * 0.12)), tail = new Float32Array(Math.round(sr * (m.pad != null ? m.pad : 0.12)));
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
  outs.pop(); outs.push(tail);
  const n = outs.reduce((a, x) => a + x.length, 0), pcm = new Float32Array(n); let o = 0;
  for (const x of outs) { pcm.set(x, o); o += x.length; }
  return pcm;
}

self.onmessage = async e => {
  const m = e.data;
  try {
    if (m.type === 'init') await init(m);
    else if (m.type === 'synth') { const t0 = Date.now(); const pcm = await synth(m); postMessage({ type: 'audio', id: m.id, key: m.key, pcm, sr: cfg.audio.sample_rate, ms: Date.now() - t0 }, [pcm.buffer]); }
    else if (m.type === 'phon') { await idsOf([{ l: 'tr', t: '.' }]); const out = []; for (const p of m.parts) out.push((await symbols(p)).join('')); postMessage({ type: 'phon', out }); }
    else if (m.type === 'flush') { try { await caches.delete(CACHE); } catch (x) {} voiceKey = null; postMessage({ type: 'flushed' }); }
  } catch (err) { postMessage({ type: 'error', id: m.id, msg: String(err && err.message || err) }); }
};
