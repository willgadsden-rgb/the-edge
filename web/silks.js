/* The Edge — colour-coded silk markers per horse.
 * A VISUAL ID only: Form King supplies no registered racing colours, so each
 * horse gets a deterministic, always-identical jersey from its name. Ported from
 * silks_engine.py. Exposes window.silkSvg(name, size) -> inline <svg> string, and
 * window.silkPrimary(name) -> the body colour.
 */
(function () {
  const PALETTE = ["#e11d48", "#2563eb", "#059669", "#f59e0b", "#7c3aed", "#0ea5e9",
                   "#111827", "#e5e7eb", "#db2777", "#15803d", "#ea580c", "#facc15"];
  const PATTERNS = ["solid", "halves", "stripes", "hoops", "sash", "quarters", "spots", "chevron"];

  // Deterministic 53-bit hash (cyrb53) so a horse always gets the same silk.
  function hash(str) {
    let h1 = 0xdeadbeef, h2 = 0x41c6ce57;
    for (let i = 0; i < str.length; i++) {
      const ch = str.charCodeAt(i);
      h1 = Math.imul(h1 ^ ch, 2654435761);
      h2 = Math.imul(h2 ^ ch, 1597334677);
    }
    h1 = Math.imul(h1 ^ (h1 >>> 16), 2246822507) ^ Math.imul(h2 ^ (h2 >>> 13), 3266489909);
    h2 = Math.imul(h2 ^ (h2 >>> 16), 2246822507) ^ Math.imul(h1 ^ (h1 >>> 13), 3266489909);
    return 4294967296 * (2097151 & h2) + (h1 >>> 0);
  }

  function spec(name) {
    const h = hash("silk:" + (name || ""));
    const body = PALETTE[h % PALETTE.length];
    let sec = PALETTE[Math.floor(h / 7) % PALETTE.length];
    if (sec === body) sec = PALETTE[(Math.floor(h / 7) + 3) % PALETTE.length];
    const sleeves = PALETTE[Math.floor(h / 13) % PALETTE.length];
    const cap = PALETTE[Math.floor(h / 17) % PALETTE.length];
    const pattern = PATTERNS[Math.floor(h / 23) % PATTERNS.length];
    return { body: body, secondary: sec, sleeves: sleeves, cap: cap, pattern: pattern };
  }

  const TX = 34, TY = 22, TW = 32, TH = 60;      // torso geometry (viewBox 100x100)

  function patternSvg(s, cid) {
    const x = TX, y = TY, w = TW, h = TH, body = s.body, sec = s.secondary, pat = s.pattern;
    const base = `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="4" fill="${body}"/>`;
    let extra = "";
    if (pat === "halves") extra = `<rect x="${x + w / 2}" y="${y}" width="${w / 2}" height="${h}" fill="${sec}"/>`;
    else if (pat === "stripes") for (let i = 0; i < w; i += 8) extra += `<rect x="${x + i}" y="${y}" width="4" height="${h}" fill="${sec}"/>`;
    else if (pat === "hoops") for (let i = 0; i < h; i += 10) extra += `<rect x="${x}" y="${y + i}" width="${w}" height="5" fill="${sec}"/>`;
    else if (pat === "sash") extra = `<polygon points="${x},${y + h - 10} ${x + 10},${y + h} ${x + w},${y + 10} ${x + w - 10},${y}" fill="${sec}"/>`;
    else if (pat === "quarters") extra = `<rect x="${x}" y="${y}" width="${w / 2}" height="${h / 2}" fill="${sec}"/><rect x="${x + w / 2}" y="${y + h / 2}" width="${w / 2}" height="${h / 2}" fill="${sec}"/>`;
    else if (pat === "spots") [[x + 10, y + 14], [x + 22, y + 26], [x + 12, y + 40], [x + 24, y + 50]].forEach(p => extra += `<circle cx="${p[0]}" cy="${p[1]}" r="3.5" fill="${sec}"/>`);
    else if (pat === "chevron") for (let i = 0; i < h; i += 14) extra += `<polyline points="${x},${y + i + 10} ${x + w / 2},${y + i} ${x + w},${y + i + 10}" fill="none" stroke="${sec}" stroke-width="4"/>`;
    return `<clipPath id="${cid}"><rect x="${x}" y="${y}" width="${w}" height="${h}" rx="4"/></clipPath><g clip-path="url(#${cid})">${base}${extra}</g>`;
  }

  // Inline <svg> string for a horse's silk. Unique clip id per instance so many
  // silks can coexist in one DOM without colliding.
  window.silkSvg = function (name, size) {
    size = size || 22;
    const s = spec(name);
    const cid = "sk" + Math.random().toString(36).slice(2, 9);
    const left = `<polygon points="34,24 19,33 25,53 36,46" fill="${s.sleeves}" stroke="#0b1220" stroke-width="1"/>`;
    const right = `<polygon points="66,24 81,33 75,53 64,46" fill="${s.sleeves}" stroke="#0b1220" stroke-width="1"/>`;
    const torso = patternSvg(s, cid);
    const outline = `<rect x="${TX}" y="${TY}" width="${TW}" height="${TH}" rx="4" fill="none" stroke="#0b1220" stroke-width="1.5"/>`;
    const collar = `<polygon points="44,22 56,22 50,31" fill="#0b1220"/>`;
    const cap = `<circle cx="50" cy="12" r="7" fill="${s.cap}" stroke="#0b1220" stroke-width="1"/>`;
    return `<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}" viewBox="0 0 100 100" class="silk inline-block align-middle shrink-0" aria-hidden="true">${left}${right}${torso}${outline}${collar}${cap}</svg>`;
  };

  window.silkPrimary = function (name) { return spec(name).body; };

  // Real silk image (racing.com) when a runner has silk_url, else the colour
  // marker. On image load failure, swap in the marker so nothing shows broken.
  window.silkMarkup = function (r, size) {
    size = size || 22;
    const name = r ? (r.horse_name || "") : "";
    if (r && r.silk_url) {
      const u = String(r.silk_url).replace(/"/g, "&quot;");
      const h = String(name).replace(/"/g, "&quot;");
      // On load failure, swap in the colour marker by calling silkSvg with the
      // horse name from data-h (no inlined SVG in the attribute -> no quote leaks).
      return `<img src="${u}" width="${size}" height="${size}" class="inline-block align-middle shrink-0 rounded-sm" alt="" loading="lazy" data-h="${h}" onerror="this.outerHTML=silkSvg(this.getAttribute('data-h'),${size})">`;
    }
    return window.silkSvg(name, size);
  };
})();
