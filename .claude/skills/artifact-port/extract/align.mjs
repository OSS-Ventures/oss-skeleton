// Content-aligned matching of one DOM state against the state it was reached from:
// per parent, children are matched by (tag, role, name, own_text, visible), so
// content inserted before a sibling never renames the siblings after it.

const MAX_DP_CELLS = 4000000;

// Chromium reports a scrollable wrapper as `generic` or leaves it out of the accessibility tree, and the
// two flip when a side panel opens: `generic` is read as no role, everywhere a role is compared.
export const normRole = (role) => (role === "generic" ? "" : role);

export const sigOf = (n) => [n.tag, normRole(n.role), n.name, n.own_text, n.visible ? 1 : 0].join("\u0000");

const childrenOf = (nodes) => {
  const kids = nodes.map(() => []);
  let root = -1;
  nodes.forEach((n, i) => { if (n.parent === null) root = i; else kids[n.parent].push(i); });
  return { kids, root };
};

// Index pairs of a longest common subsequence, ascending. Common ends are peeled
// first; a middle too big for the table is left unmatched (weak pairing takes it).
export function lcsPairs(a, b) {
  let lo = 0;
  while (lo < a.length && lo < b.length && a[lo] === b[lo]) lo += 1;
  let ea = a.length;
  let eb = b.length;
  while (ea > lo && eb > lo && a[ea - 1] === b[eb - 1]) { ea -= 1; eb -= 1; }
  const head = Array.from({ length: lo }, (_, i) => [i, i]);
  const tail = Array.from({ length: a.length - ea }, (_, k) => [ea + k, eb + k]);
  const m = ea - lo;
  const n = eb - lo;
  if (m === 0 || n === 0 || m * n > MAX_DP_CELLS) return [...head, ...tail];
  const table = Array.from({ length: m + 1 }, () => new Uint32Array(n + 1));
  for (let i = m - 1; i >= 0; i -= 1) {
    for (let j = n - 1; j >= 0; j -= 1) {
      table[i][j] = a[lo + i] === b[lo + j] ? table[i + 1][j + 1] + 1 : Math.max(table[i + 1][j], table[i][j + 1]);
    }
  }
  const middle = [];
  for (let i = 0, j = 0; i < m && j < n;) {
    if (a[lo + i] === b[lo + j]) { middle.push([lo + i, lo + j]); i += 1; j += 1; }
    else if (table[i + 1][j] >= table[i][j + 1]) i += 1;
    else j += 1;
  }
  return [...head, ...middle, ...tail];
}

// match[nextIdx] = {prev, exact} or null. `exact` means the same content; a weak
// match is the same element with changed text or visibility.
export function alignTrees(prev, next) {
  const P = childrenOf(prev);
  const N = childrenOf(next);
  const psig = prev.map(sigOf);
  const nsig = next.map(sigOf);
  const match = new Array(next.length).fill(null);
  const shape = (n) => `${n.tag}\u0000${normRole(n.role)}`;

  const pair = (p, n, exact) => { match[n] = { prev: p, exact }; alignKids(p, n); };
  const weakPair = (as, bs) => {
    let from = 0;
    for (const b of bs) {
      const at = as.findIndex((a, k) => k >= from && shape(prev[a]) === shape(next[b]));
      if (at < 0) continue;
      pair(as[at], b, false);
      from = at + 1;
    }
  };
  const alignKids = (p, n) => {
    const A = P.kids[p];
    const B = N.kids[n];
    const pairs = lcsPairs(A.map((i) => psig[i]), B.map((i) => nsig[i]));
    let a0 = 0;
    let b0 = 0;
    for (const [ai, bi] of [...pairs, [A.length, B.length]]) {
      weakPair(A.slice(a0, ai), B.slice(b0, bi));
      if (ai < A.length) pair(A[ai], B[bi], true);
      a0 = ai + 1;
      b0 = bi + 1;
    }
  };
  if (P.root >= 0 && N.root >= 0) pair(P.root, N.root, psig[P.root] === nsig[N.root]);
  return match;
}
