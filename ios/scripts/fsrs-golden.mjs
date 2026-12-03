// 用网页版同一份 ts-fsrs（vendor/ts-fsrs.umd.js）生成对照数据，
// Swift 版 FSRS 的单元测试逐条比对，保证换平台后调度结果一致。
// 用法（仓库根目录）：node ios/scripts/fsrs-golden.mjs
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..', '..');
const ctx = { console, globalThis: null };
ctx.globalThis = ctx;
vm.createContext(ctx);
vm.runInContext(fs.readFileSync(path.join(root, 'vendor', 'ts-fsrs.umd.js'), 'utf8'), ctx);
const FSRS = ctx.FSRS;
const f = FSRS.fsrs();

// 可复现的伪随机
let seed = 20261201;
const rnd = () => { seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648; };

const cases = [];
const ser = c => ({
  due: +new Date(c.due), stability: c.stability, difficulty: c.difficulty,
  elapsed_days: c.elapsed_days, scheduled_days: c.scheduled_days, reps: c.reps,
  lapses: c.lapses, learning_steps: c.learning_steps, state: c.state,
  last_review: c.last_review ? +new Date(c.last_review) : null,
});
for (let n = 0; n < 60; n++) {
  let now = Date.UTC(2026, 0, 1, 8, 0, 0) + Math.floor(rnd() * 86400000);
  let card = FSRS.createEmptyCard(new Date(now));
  const steps = [];
  const len = 3 + Math.floor(rnd() * 10);
  for (let k = 0; k < len; k++) {
    const rating = 1 + Math.floor(rnd() * 4);
    const preview = f.repeat(card, new Date(now));
    const pv = {};
    for (const g of [1, 2, 3, 4]) pv[g] = +new Date(preview[g].card.due);
    card = f.next(card, new Date(now), rating).card;
    steps.push({ now, rating, preview: pv, card: ser(card) });
    // 下一次复习时间：大多在到期附近，偶尔提前/拖后
    const due = +new Date(card.due);
    const r = rnd();
    const jitter = r < 0.15 ? -(due - now) * rnd() * 0.8 : r < 0.3 ? (due - now) * rnd() * 3 : 0;
    now = Math.max(now + 1000, Math.round(due + jitter));
  }
  cases.push({ start: steps.length ? cases.length : 0, steps });
}
const outFile = path.join(root, 'ios', 'LinggoCore', 'Tests', 'LinggoCoreTests', 'Resources', 'fsrs-golden.json');
fs.writeFileSync(outFile, JSON.stringify(cases));
console.log('wrote', cases.length, 'cases,', cases.reduce((a, c) => a + c.steps.length, 0), 'steps');
