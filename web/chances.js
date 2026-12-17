// ---------------------------------------------------------------- Win / place chances and confidence tiers
// Place chance from our win chances: Harville, with 2nd and 3rd discounted the
// way Benter did (exponents 0.81 and 0.65). On our resulted races every place
// band landed within ~2.5 points of the real place rate. Same maths as the
// public.edge_tier_runners view (sql/tier_record.sql), which grades the tiers.

const TIER = {
  BANKER: { icon: '🔒', label: 'Banker', cls: 'bg-[#ff6600] text-black border-[#ff6600]',
            tip: 'Our win chance is 40% or more. The most likely winners on the card.' },
  STRONG: { icon: '★', label: 'Strong', cls: 'border-emerald-500/60 text-emerald-300 bg-emerald-500/10',
            tip: 'Our win chance is 30-40%.' },
  PLACE:  { icon: '◎', label: 'Place', cls: 'border-sky-500/60 text-sky-300 bg-sky-500/10',
            tip: 'Place chance 60%+ but win chance under 30%: better as a place or each-way bet.' },
};

// Place take price = fair x 1.10. On every Victorian race of 2025-26 (Betfair
// win SP -> place chance, against the place SP): runners with a 45%+ place
// chance whose place SP was 10%+ over fair placed 8% more often than the place
// market priced (A/E 1.08 both years, about +3.5% after commission each year);
// at fair to 10% over they only broke even.
const PLACE_BUFFER = 1.10;

// Australian rule: 8+ starters pay 3 places, 5-7 pay 2, 4 or fewer no place betting.
function placesPaid(n) { return n >= 8 ? 3 : n >= 5 ? 2 : 0; }

function placeChances(active) {
  const rows = active.filter(r => r._p > 0);
  const n = rows.length, paid = placesPaid(n);
  active.forEach(r => { r._place = null; r._paid = paid; });
  if (!paid) return;
  const tot = rows.reduce((a, r) => a + r._p, 0);
  const p = rows.map(r => r._p / tot);
  const powNorm = k => { const v = p.map(x => Math.pow(x, k)); const s = v.reduce((a, b) => a + b, 0); return v.map(x => x / s); };
  const q = powNorm(0.81), s = powNorm(0.65);
  rows.forEach((r, i) => {
    let p2 = 0, p3 = 0;
    for (let j = 0; j < n; j++) {
      if (j === i) continue;
      p2 += p[j] * q[i] / (1 - q[j]);
      if (paid === 3) for (let k = 0; k < n; k++) {
        if (k === i || k === j) continue;
        const d = 1 - s[j] - s[k];
        if (d > 1e-9) p3 += p[j] * (q[k] / (1 - q[j])) * (s[i] / d);
      }
    }
    r._place = Math.min(1, p[i] + p2 + p3);
  });
}

function tierOf(r) {
  if (!r || r._scratched || r.scratched || !(r._p > 0)) return null;
  if (r._p >= 0.40) return 'BANKER';
  if (r._p >= 0.30) return 'STRONG';
  if ((r._place || 0) >= 0.60) return 'PLACE';
  return null;
}

function tierBadge(r, size = 'sm') {
  const t = tierOf(r); if (!t) return '';
  const T = TIER[t], pad = size === 'xs' ? 'px-1.5 py-0 text-[9px]' : 'px-2 py-0.5 text-[10px]';
  return `<span class="inline-block align-middle rounded-md border font-black uppercase tracking-wide ${pad} ${T.cls}" data-tip="${esc(T.tip)}" title="${esc(T.tip)}">${T.icon} ${T.label}</span>`;
}

function sgn(v) { return v === null || v === undefined ? '–' : (v >= 0 ? '+' : '') + v + '%'; }

function pct(v) { return v === null || v === undefined ? '–' : Math.round(v * 100) + '%'; }

// "Win 52% · Place 84%" (place shown only where place betting exists).
function chanceLine(r, cls = 'text-[11px]') {
  if (!(r._p > 0)) return '';
  return `<span class="${cls} font-mono-numbers text-gray-300" title="Our chance to win, and to finish in the paid places">` +
    `Win <b class="text-white">${pct(r._p)}</b>${r._place !== null && r._place !== undefined ? ` · Place <b class="text-white">${pct(r._place)}</b>` : ''}</span>`;
}

// Edge is only worth colouring inside the odds band the app bets: a big "edge"
// on a $50+ roughie is noise (every one of those shown green lost).
function edgeCls(r) {
  return r._edge > 0 && r._market && r._market <= VALUE_ODDS[1] ? 'text-emerald-400' : 'text-gray-500';
}

// ---------------------------------------------------------------- tier record (graded in the database)
async function loadTierRecord(force = false) {
  if (S.tierRec && !force) return S.tierRec;
  const { data, error } = await sb.from('edge_tier_record').select('*').order('sort');
  S.tierRec = error ? [] : (data || []);
  return S.tierRec;
}

function tierRecordTiles(compact = false) {
  const rec = S.tierRec || [];
  if (!rec.length) return '';
  const since = rec.map(x => x.first_date).sort()[0];
  const tile = x => {
    const T = TIER[x.tier] || {};
    const main = x.tier === 'PLACE'
      ? `placed <b class="text-white">${x.places}</b> of ${x.n} (${Math.round(x.place_pct)}%)`
      : `won <b class="text-white">${x.wins}</b> of ${x.n} (${Math.round(x.win_pct)}%) · placed ${Math.round(x.place_pct)}%`;
    return `<div class="bg-[#0d1117] border border-[#1e2638] rounded-lg px-3 py-2">
      <div class="text-[11px] font-black uppercase tracking-wide ${x.tier === 'BANKER' ? 'text-[#ff6600]' : x.tier === 'STRONG' ? 'text-emerald-300' : 'text-sky-300'}">${T.icon || ''} ${T.label || x.tier}s</div>
      <div class="text-xs text-gray-300">${main}</div>
      ${compact ? '' : `<div class="text-[10px] text-gray-500 mt-0.5">we expected ${Math.round(x.tier === 'PLACE' ? x.pred_place_pct : x.pred_win_pct)}%${x.tier === 'PLACE'
        ? '' : ` · win bets at Betfair SP ${sgn(x.roi_bsp_net)}`}</div>
        <div class="text-[10px] text-gray-500">${x.place_priced
          ? `place bets at Betfair place SP ${sgn(x.place_roi_net)} (${x.place_priced} priced)${x.place_value_n ? ` · <span class="text-gray-300">at our place take price ${sgn(x.place_value_roi)} (${x.place_value_n})</span>` : ''}`
          : 'place returns appear once Betfair publishes the month'}</div>`}
    </div>`;
  };
  return `<div class="grid grid-cols-1 sm:grid-cols-3 gap-2">${rec.map(tile).join('')}</div>
    <p class="text-[10px] text-gray-500 mt-1.5">Every race we have priced since ${esc(fmtDay(since))}, graded automatically. Small samples move around: judge a tier on hundreds of races, not a week.</p>`;
}

function fmtDay(d) {
  if (!d) return '';
  const [y, m, dd] = String(d).split('-').map(Number);
  return new Date(y, m - 1, dd).toLocaleDateString('en-AU', { day: 'numeric', month: 'short' });
}

// ---------------------------------------------------------------- Best chances board (meeting page)
function bestChanceRow(race, r) {
  const t = tierOf(r), resulted = race.result_in && r.finish_pos;
  const take = r._fair, now = r._market;
  const priceOk = take && now ? now >= take : null;
  let outcome = '';
  if (resulted) {
    const placed = r._paid && r.finish_pos <= r._paid;
    outcome = r.finish_pos === 1 ? '<span class="pill sect-green">WON</span>'
      : placed ? `<span class="pill" style="background:rgba(56,189,248,.15);color:#7dd3fc;border:1px solid rgba(56,189,248,.35)">${r.finish_pos === 2 ? '2ND' : '3RD'}</span>`
      : `<span class="pill bg-[#1e2638] text-gray-400">${r.finish_pos}TH</span>`;
  }
  return `
    <div class="flex items-center gap-3 py-2.5 border-t border-[#1e2638] cursor-pointer hover:bg-white/[.02] ${resulted ? 'opacity-60' : ''}" onclick="selectView('${race.race_id}')">
      <div class="w-12 shrink-0 text-center">
        <div class="text-[#ff6600] font-black leading-none">R${race.race_number}</div>
        <div class="text-[10px] text-gray-500 mt-0.5">${melbTime(race.jump_time)}</div>
      </div>
      ${typeof silkMarkup === 'function' ? silkMarkup(r, 28) : ''}
      <div class="min-w-0 flex-1">
        <div class="flex flex-wrap items-center gap-x-2 gap-y-1">
          <span class="text-white font-bold truncate">${r.saddlecloth ?? ''}. ${esc(r.horse_name)}</span>
          ${tierBadge(r)} ${outcome}
        </div>
        <div class="flex flex-wrap items-center gap-x-3 gap-y-0.5 mt-0.5">
          ${chanceLine(r)}
          ${take && t !== 'PLACE' ? `<span class="text-[11px] font-mono-numbers text-gray-400" title="Our fair win price. Below this the win bet is not worth it.">Win: take <b class="text-[#ffa366]">${money(take)}+</b></span>` : ''}
          ${r._place > 0 ? `<span class="text-[11px] font-mono-numbers text-gray-400" title="Our fair place price plus a 10% buffer. On 2025-26 Betfair data, strong place chances returned a profit only when the place price was at least 10% over fair. Bet the place (Betfair place market) at this price or better.">Place: take <b class="text-sky-300">${money(PLACE_BUFFER / r._place)}+</b></span>` : ''}
          ${now && !resulted && t !== 'PLACE' ? `<span class="text-[11px] font-mono-numbers text-gray-500" title="Average bookmaker price now. It carries the bookies' margin, so it usually sits under our price; Betfair SP is usually better.">bookies ${money(now)}${priceOk ? ' <span class="text-emerald-400">✓</span>' : ''}</span>` : ''}
        </div>
      </div>
    </div>`;
}

function renderBestChances() {
  const box = document.getElementById('bestChances'); if (!box) return;
  const picks = [];
  S.races.forEach(race => {
    (S.runners[race.race_id] || []).forEach(r => { const t = tierOf(r); if (t) picks.push({ race, r, t }); });
  });
  const order = { BANKER: 1, STRONG: 2, PLACE: 3 };
  picks.sort((a, b) => (a.race.race_number - b.race.race_number) || (order[a.t] - order[b.t]) || ((b.r._p || 0) - (a.r._p || 0)));
  const counts = { BANKER: 0, STRONG: 0, PLACE: 0 };
  picks.forEach(x => { if (!x.race.result_in) counts[x.t]++; });
  const summary = Object.entries(counts).filter(([, c]) => c).map(([k, c]) => `${TIER[k].icon} ${c} ${TIER[k].label.toLowerCase()}${c > 1 ? 's' : ''}`).join(' · ');
  box.innerHTML = `
    <div class="bg-[#11151d] border border-[#ff6600]/40 rounded-xl p-4 md:p-5 shadow-2xl">
      <div class="flex flex-wrap items-baseline justify-between gap-2">
        <h3 class="text-white font-black text-xl">Best chances today</h3>
        <span class="text-xs text-gray-400">${summary || 'no tiered runners left today'}</span>
      </div>
      <p class="text-[11px] text-gray-500 mt-1 mb-2">The horses most likely to win or place, by our numbers. Only bet at our <b class="text-gray-300">take</b> price or better: <span class="text-[#ffa366]">win</span> at the Betfair SP (on our records it beats the bookies), <span class="text-sky-300">place</span> on the Betfair place market.</p>
      ${picks.map(x => bestChanceRow(x.race, x.r)).join('') || '<div class="text-gray-500 text-sm py-3 border-t border-[#1e2638]">No banker, strong or place chances on this card.</div>'}
      <div id="tierRecordBox" class="mt-3 pt-3 border-t border-[#1e2638]">${tierRecordTiles(true)}</div>
    </div>`;
  if (!S.tierRec) loadTierRecord().then(() => { const el = document.getElementById('tierRecordBox'); if (el) el.innerHTML = tierRecordTiles(true); });
}

// Race header chip: the race's top tiered runner, so the answer is at the top.
function raceTierChip(race, rows) {
  const best = rows.filter(r => tierOf(r)).sort((a, b) => (b._p || 0) - (a._p || 0))[0];
  if (!best) return '';
  const T = TIER[tierOf(best)];
  return `<span class="pill border ${T.cls} text-[11px] py-1" title="${esc(T.tip)}">${T.icon} ${T.label}: ${best.saddlecloth ?? ''}. ${esc(best.horse_name)} · win ${pct(best._p)}${best._place !== null && best._place !== undefined ? ` · place ${pct(best._place)}` : ''}</span>`;
}
