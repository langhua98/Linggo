// 从网页版的 JS 数据文件里抽出 iOS 应用要打包的 JSON 资源。
// 用法（仓库根目录）：node ios/scripts/extract-data.mjs
// 网页版改了书目/词表后重跑一次即可；产物在 ios/Linggo/Resources/Data/。
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..', '..');
const out = path.join(root, 'ios', 'Linggo', 'Resources', 'Data');
fs.mkdirSync(out, { recursive: true });

function evalGlobals(code, names) {
  const ctx = { window: {}, console };
  vm.createContext(ctx);
  // const 声明不会挂到上下文对象上，末尾补一句把它们导出来
  vm.runInContext(code + `\n;globalThis.__out = {${names.map(n => `${n}: typeof ${n} !== 'undefined' ? ${n} : undefined`).join(',')}};`, ctx);
  return ctx.__out;
}

function write(name, data) {
  fs.writeFileSync(path.join(out, name), JSON.stringify(data));
  console.log(name, Array.isArray(data) ? data.length : Object.keys(data).length);
}

// ── 书目：只截取 script.js 里 BOOK DATA 那一段（其余代码依赖 DOM）
const script = fs.readFileSync(path.join(root, 'script.js'), 'utf8');
const start = script.indexOf('const BOOKS = [');
const end = script.indexOf('// Category labels');
if (start < 0 || end < 0) throw new Error('script.js 里找不到 BOOKS / Category labels');
const books = evalGlobals(script.slice(start, end), ['BOOKS', 'CATALOG', 'SE_BOOKS']);

write('books.json', books.BOOKS.map((level, li) => level.map(b => ({
  t: b.t, a: b.a, y: b.y, cat: b.cat, url: b.url, mark: b.mark, isbn: b.isbn || null, pal: b.pal, level: li,
}))).flat());
write('catalog.json', books.CATALOG.map(([id, t, a, y, cat, mark]) => ({ id, t, a, y, cat, mark: mark || '' })));
write('se_books.json', books.SE_BOOKS.map(b => ({ t: b.t, a: b.a, y: b.y, level: b.level, cat: b.cat, slug: b.slug, mark: b.mark, pal: b.pal })));

// ── 词表
for (const [file, name, outName] of [
  ['cet4.js', 'CET4', 'cet4.json'],
  ['cet6.js', 'CET6', 'cet6.json'],
  ['ogden850.js', 'OGDEN850', 'ogden850.json'],
  ['ecdict.js', 'ECDICT', 'ecdict.json'],
]) {
  const g = evalGlobals(fs.readFileSync(path.join(root, file), 'utf8'), [name]);
  write(outName, g[name].map(e => {
    const o = { w: e.w, cn: e.cn };
    if (e.ph) o.ph = e.ph;
    return o;
  }));
}

// 词根词书 + 词根元数据：原样复制（已经是 JSON）
fs.copyFileSync(path.join(root, '词霸一.json'), path.join(out, 'song1.json'));
fs.copyFileSync(path.join(root, '词根.json'), path.join(out, 'roots.json'));
console.log('song1.json / roots.json copied');

// ── 音节切分模式表（TeX en-US hyphenation patterns）
const ctx = { window: {} };
vm.createContext(ctx);
vm.runInContext(fs.readFileSync(path.join(root, 'vendor', 'hyphenation.en-us.js'), 'utf8'), ctx);
const lang = ctx.window.hyphenationEnUs;
write('hyphenation-en-us.json', {
  leftmin: lang.leftmin, rightmin: lang.rightmin, patterns: lang.patterns, exceptions: lang.exceptions || '',
});
