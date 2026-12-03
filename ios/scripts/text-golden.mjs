// 用网页版原函数（Hypher 音节切分、_splitAffixes、splitSents、_rootVariants/splitRoot）
// 生成对照数据，Swift 单元测试逐条比对。用法：node ios/scripts/text-golden.mjs
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..', '..');
const read = f => fs.readFileSync(path.join(root, f), 'utf8');
const ctx = { window: {}, console };
vm.createContext(ctx);
vm.runInContext(read('vendor/hyphenation.en-us.js'), ctx);
vm.runInContext(read('vendor/hypher.js'), ctx);

const script = read('script.js');
const grab = (startMarker, endMarker, src = script) => {
  const s = src.indexOf(startMarker), e = src.indexOf(endMarker, s);
  if (s < 0 || e < 0) throw new Error('marker not found: ' + startMarker);
  return src.slice(s, e);
};
vm.runInContext(grab('function splitSents(txt){', '// Detect chapter heading'), ctx);
vm.runInContext(grab('const _PREFIXES =', '// Syllable split via Hypher'), ctx);
const srs = read('srs.js');
vm.runInContext(grab('const _ROOT_VARIANTS_CACHE', 'const REMOTE_DECKS', srs), ctx);
vm.runInContext('globalThis.__f = { splitSents, _splitAffixes, splitRoot }', ctx);
const { splitSents, _splitAffixes, splitRoot } = ctx.__f;
const hy = new ctx.window.Hypher(ctx.window.hyphenationEnUs);

const words = ['hyphenation', 'beautiful', 'information', 'extraordinary', 'reading', 'commanded', 'unhappiness',
  'international', 'responsibility', 'wonderful', 'rabbit', 'adventure', 'telephone', 'communication', 'remarkable',
  'interesting', 'dangerous', 'uncomfortable', 'disappear', 'misunderstanding', 'cat', 'tea', 'present', 'together',
  'understand', 'computer', 'elephant', 'chocolate', 'impossible', 'transportation', 'overcome', 'preparation',
  'abandonment', 'superstitious', 'counterproductive', 'antibiotic', 'automobile', 'semicircle', 'nonsense',
  'subway', 'outrageous', 'enjoyable', 'exchange', 'cooperation', 'helpless', 'childish', 'realize', 'quickly'];

const sentences = [
  'Mr. Bennet was among the earliest of those who waited on Mr. Bingley. He had always intended to visit him!',
  'It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife; however little known the feelings or views of such a man may be on his first entering a neighbourhood, this truth is so well fixed in the minds of the surrounding families.',
  '"What is the use of a book," thought Alice, "without pictures or conversations?" So she was considering in her own mind.',
  'Dr. Watson arrived on Jan. 3 at St. Paul\'s, etc. and stayed. Really?',
  'No punctuation at the end here',
  'Short. Ok. A sentence that goes on.',
];

const roots = [['province', '-vinc- = -vict-'], ['capture', '-cap(t)-'], ['document', '-doc-，-doct-'],
  ['reform', '-form-'], ['comprehension', '-prehend- = -prehens-'], ['victory', '-vinc- = -vict-']];

const out = {
  syllables: words.map(w => { const p = hy.hyphenate(w.toLowerCase()); return [w, p.length > 1 ? p : null]; }),
  affixes: words.map(w => { const s = _splitAffixes(w); return [w, s.pre, s.stem, s.suf]; }),
  sentences: sentences.map(s => [s, splitSents(s)]),
  roots: roots.map(([w, c]) => { const r = splitRoot(w, c); return [w, c, r ? [r.pre, r.stem, r.post] : null]; }),
};
fs.writeFileSync(path.join(root, 'ios/LinggoCore/Tests/LinggoCoreTests/Resources/text-golden.json'), JSON.stringify(out, null, 1));
console.log('ok', out.syllables.slice(0, 4), out.affixes.slice(0, 4));
