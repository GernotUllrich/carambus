// Karambol-Physik für die Scoreboard-Spiele — JavaScript-Port des pooltool-Kerns (Apache-2.0,
// github.com/ekiefl/pooltool, v0.6) in der Einstellung, die carom_sim als Standard benutzt
// (TableSetup.preset("heimtisch_gu_v_kamera"), am Heimtisch per Kamera geeicht):
//   - Bewegung: Gleiten → Rollen → Drehen auf der Stelle, analytisch (pooltool physics/evolve)
//   - Queue-Stoß: InstantaneousPoint mit Squirt (Alciatore TP A-30/A-31)
//   - Ball–Ball: FrictionalInelastic mit Alciatore-Reibungskurve (Throw)
//   - Bande: Mathavan 2010, Rückprall und Reibung abhängig vom Normaltempo (carom_sim core.py)
// Anders als pooltool (exakte Ereigniszeiten über Polynomwurzeln) sucht dieser Port Ereignisse
// schrittweise (2 ms) und halbiert dann das Intervall auf der analytischen Bahn — gleiche Physik,
// Zeiten auf Nanosekunden genau.
// Koordinaten: x nach rechts, y nach oben, z aus dem Tisch; Meter, Sekunden. Tisch [0,X] × [0,Y].
(function (root) {
  'use strict';

  const PARAMS = {
    m: 0.21, R: 0.03075, g: 9.81,
    u_s: 0.21, u_r: 0.0044, u_sp: 0.897 * 0.03075,
    e_b: 0.93,
    e_c: 0.84, f_c: 0.20, f_slope: 0.09, e_slope: 0.10,   // Bande bei 1 m/s Normaltempo
    h: 0.037,                                              // Bandenhöhe (Nase)
    cueM: 0.567, cueEndMass: 0.0056699,
    kickLimit: 0.55                                        // Kicks-Grenze, in Ballradien
  };

  const STATIONARY = 0, SPINNING = 1, SLIDING = 2, ROLLING = 3;
  const EPS = 1e-12;

  // ---------- Vektorhilfen (3D als Arrays) ----------
  const rot = (v, a) => {        // Drehung um z
    const c = Math.cos(a), s = Math.sin(a);
    return [v[0] * c - v[1] * s, v[0] * s + v[1] * c, v[2]];
  };
  const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
  const norm = v => Math.hypot(v[0], v[1], v[2]);
  const unit = v => { const n = norm(v); return n === 0 ? [0, 0, 0] : [v[0] / n, v[1] / n, v[2] / n]; };
  const add = (a, b) => [a[0] + b[0], a[1] + b[1], a[2] + b[2]];
  const sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
  const mul = (a, k) => [a[0] * k, a[1] * k, a[2] * k];
  const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
  const angle = v => { const a = Math.atan2(v[1], v[0]); return a < 0 ? a + 2 * Math.PI : a; };

  const relVelocity = (b, P) => [b.v[0] - P.R * b.w[1], b.v[1] + P.R * b.w[0], 0];
  const clone = b => ({ r: b.r.slice(), v: b.v.slice(), w: b.w.slice(), s: b.s });

  // ---------- Bewegung (pooltool physics/evolve) ----------
  function spinZ(wz, P, t) {
    if (t === 0 || Math.abs(wz) < EPS) return wz;
    const alpha = 5 * P.u_sp * P.g / (2 * P.R);
    if (t > Math.abs(wz) / alpha) t = Math.abs(wz) / alpha;
    return wz - Math.sign(wz) * alpha * t;
  }

  function slide(b, P, t) {
    if (t === 0) return clone(b);
    const phi = angle(b.v);
    const v0 = rot(b.v, -phi), w0 = rot(b.w, -phi);
    const u0 = rot(unit(relVelocity(b, P)), -phi);
    const k = P.u_s * P.g;
    const rB = [v0[0] * t - 0.5 * k * t * t * u0[0], -0.5 * k * t * t * u0[1], 0];
    const vB = [v0[0] - k * t * u0[0], v0[1] - k * t * u0[1], v0[2] - k * t * u0[2]];
    const f = 5 / 2 / P.R * k * t;                        // u0 × z = (u0y, −u0x, 0)
    const wB = [w0[0] - f * u0[1], w0[1] + f * u0[0], spinZ(w0[2], P, t)];
    const r = rot(rB, phi);
    return { r: [b.r[0] + r[0], b.r[1] + r[1], 0], v: rot(vB, phi), w: rot(wB, phi), s: SLIDING };
  }

  function roll(b, P, t) {
    if (t === 0) return clone(b);
    const vh = unit(b.v), k = P.u_r * P.g;
    const r = [b.r[0] + b.v[0] * t - 0.5 * k * t * t * vh[0], b.r[1] + b.v[1] * t - 0.5 * k * t * t * vh[1], 0];
    const v = [b.v[0] - k * t * vh[0], b.v[1] - k * t * vh[1], 0];
    return { r, v, w: [-v[1] / P.R, v[0] / P.R, spinZ(b.w[2], P, t)], s: ROLLING };
  }

  const slideTime = (b, P) => 2 * norm(relVelocity(b, P)) / (7 * P.u_s * P.g);
  const rollTime = (b, P) => norm(b.v) / (P.u_r * P.g);
  const spinTime = (b, P) => Math.abs(b.w[2]) * 2 / 5 * P.R / P.u_sp / P.g;

  function evolve(b, P, t) {
    let s = b.s;
    if (s === STATIONARY) return clone(b);
    if (s === SLIDING) {
      const ts = slideTime(b, P);
      if (t < ts) return slide(b, P, t);
      b = slide(b, P, ts); b.s = ROLLING; t -= ts;
      // Rollbedingung exakt setzen (gegen Rundungsreste)
      b.w = [-b.v[1] / P.R, b.v[0] / P.R, b.w[2]];
    }
    if (b.s === ROLLING) {
      const tr = rollTime(b, P);
      if (t < tr) return roll(b, P, t);
      b = roll(b, P, tr); t -= tr;
      b.v = [0, 0, 0]; b.w = [0, 0, b.w[2]]; b.s = SPINNING;
    }
    if (b.s === SPINNING) {
      const tsp = spinTime(b, P);
      const out = clone(b);
      if (t < tsp) { out.w[2] = spinZ(b.w[2], P, t); out.s = SPINNING; return out; }
      out.w = [0, 0, 0]; out.s = STATIONARY; return out;
    }
    return clone(b);
  }

  // ---------- Queue-Stoß (InstantaneousPoint + Squirt) ----------
  // phiDeg: Stoßrichtung (Grad, gegen den Uhrzeigersinn ab +x); side: + = rechts, height: + = hoch,
  // beide in Ballradien (Abstand der Queueachse vom Ballmittelpunkt); V0: Queuetempo m/s.
  function strike(b, P, V0, phiDeg, side, height) {
    const a = -side, bb = height;                       // pooltool: a = −1 ist ganz rechts
    const R = P.R, Im = 2 / 5 * R * R;
    const Qa = a * R, Qb = bb * R;
    const v = 2 * V0 / (1 + P.m / P.cueM + (Qa * Qa + Qb * Qb) / Im);
    const vB = [0, -v, 0];
    const wB = mul([Qb, 0, -Qa], v / Im);
    const phi = phiDeg * Math.PI / 180;
    let vT = rot(vB, phi + Math.PI / 2);
    const wT = rot(wB, phi + Math.PI / 2);
    // Squirt: der Ball läuft gegen die Effetseite weg
    const mr = P.m / P.cueEndMass, A = 1 - a * a;
    const squirt = -Math.atan2(5 / 2 * a * Math.sqrt(A), 1 + mr + 5 / 2 * A);
    vT = rot(vT, squirt);
    return { r: b.r.slice(), v: vT, w: wT, s: SLIDING };
  }

  // ---------- Ball–Ball (FrictionalInelastic, Alciatore-Reibung) ----------
  function surfaceVel(b, d, R) { return add(b.v, cross(b.w, mul(d, R))); }
  function tangentSurfaceVel(b, d, R) { return add(sub(b.v, mul(d, dot(b.v, d))), cross(b.w, mul(d, R))); }

  function ballBall(b1, b2, P) {
    const R = P.R;
    const n = unit(sub(b2.r, b1.r));
    const rel = norm(sub(tangentSurfaceVel(b1, n, R), tangentSurfaceVel(b2, mul(n, -1), R)));
    const u_b = 9.951e-3 + 0.108 * Math.exp(-1.088 * rel);
    const e = P.e_b;
    const theta = angle(sub(b2.r, b1.r));
    const r1 = { v: rot(b1.v, -theta), w: rot(b1.w, -theta) };
    const r2 = { v: rot(b2.v, -theta), w: rot(b2.w, -theta) };
    const v1n = 0.5 * ((1 - e) * r1.v[0] + (1 + e) * r2.v[0]);
    const v2n = 0.5 * ((1 + e) * r1.v[0] + (1 - e) * r2.v[0]);
    const dvn = Math.abs(v2n - v1n);
    const w1n = r1.w[0], w2n = r2.w[0];
    r1.v[0] = 0; r2.v[0] = 0; r1.w[0] = 0; r2.w[0] = 0;
    const X = [1, 0, 0], mX = [-1, 0, 0];
    const v12 = sub(surfaceVel(r1, X, R), surfaceVel(r2, mX, R));
    const hasRel = norm(v12) > EPS;
    let f1v, f1w, f2v, f2w, slipOk = false;
    if (hasRel) {
      const dv1 = mul(unit(v12), -u_b * dvn);
      const dw1 = mul(cross(X, dv1), 2.5 / R);
      f1v = add(r1.v, dv1); f1w = add(r1.w, dw1);
      f2v = sub(r2.v, dv1); f2w = add(r2.w, dw1);
      const v12s = sub(surfaceVel({ v: f1v, w: f1w }, X, R), surfaceVel({ v: f2v, w: f2w }, mX, R));
      slipOk = dot(v12, v12s) > 0;
    }
    if (!slipOk) {                                        // Haftbedingung
      const dv1 = mul(add(sub(r1.v, r2.v), mul(cross(add(r1.w, r2.w), X), R)), -1 / 7);
      const dw1 = mul(add(mul(cross(X, sub(r1.v, r2.v)), 1 / R), add(r1.w, r2.w)), -5 / 14);
      f1v = add(r1.v, dv1); f1w = add(r1.w, dw1);
      f2v = sub(r2.v, dv1); f2w = add(r2.w, dw1);
    }
    f1v[0] = v1n; f2v[0] = v2n; f1w[0] = w1n; f2w[0] = w2n;
    const o1v = rot(f1v, theta), o2v = rot(f2v, theta);
    o1v[2] = 0; o2v[2] = 0;
    return [
      { r: b1.r.slice(), v: o1v, w: rot(f1w, theta), s: SLIDING },
      { r: b2.r.slice(), v: o2v, w: rot(f2w, theta), s: SLIDING },
      dvn
    ];
  }

  // ---------- Bande (Mathavan 2010, tempoabhängig) ----------
  function slipAngles(R, st, ct, vx, vy, ox, oy, oz) {
    const vxI = vx + oy * R * st - oz * R * ct, vyI = -vy * st + ox * R;
    const vxC = vx - oy * R, vyC = vy + ox * R;
    let a = Math.atan2(vyI, vxI); if (a < 0) a += 2 * Math.PI;
    let ap = Math.atan2(vyC, vxC); if (ap < 0) ap += 2 * Math.PI;
    return [a, ap];
  }
  function updV(M, ms, mw, st, ct, vx, vy, a, ap, dp) {
    const k = st + mw * Math.sin(a) * ct;
    return [vx - (1 / M) * (mw * Math.cos(a) + ms * Math.cos(ap) * k) * dp,
            vy - (1 / M) * (ct - mw * st * Math.sin(a) + ms * Math.sin(ap) * k) * dp];
  }
  function updW(M, R, ms, mw, st, ct, ox, oy, oz, a, ap, dp) {
    const f = 5 / (2 * M * R), k = st + mw * Math.sin(a) * ct;
    return [ox - f * (mw * Math.sin(a) + ms * Math.sin(ap) * k) * dp,
            oy - f * (mw * Math.cos(a) * st - ms * Math.cos(ap) * k) * dp,
            oz + f * (mw * Math.cos(a) * ct) * dp];
  }

  function mathavan(M, R, h, ee, ms, mw, vx, vy, ox, oy, oz, maxSteps, dp0) {
    const st = (h - R) / R, ct = Math.sqrt(1 - st * st);
    // Kompression
    let W = 0, steps = 0, dp = Math.max(M * vy / maxSteps, dp0);
    let done = false;
    while (vy > 0) {
      const [a, ap] = slipAngles(R, st, ct, vx, vy, ox, oy, oz);
      const [vxn, vyn] = updV(M, ms, mw, st, ct, vx, vy, a, ap, dp);
      if (vyn <= 0) {
        let rvx = vx, rvy = vy, rox = ox, roy = oy, roz = oz, rW = W, rdp = dp;
        for (let i = 0; i < 8; i++) {
          rdp /= 2;
          const [ra, rap] = slipAngles(R, st, ct, rvx, rvy, rox, roy, roz);
          const [tvx, tvy] = updV(M, ms, mw, st, ct, rvx, rvy, ra, rap, rdp);
          if (tvy <= 0) continue;
          rvx = tvx; rvy = tvy;
          [rox, roy, roz] = updW(M, R, ms, mw, st, ct, rox, roy, roz, ra, rap, rdp);
          rW += rdp * Math.abs(rvy) * ct;
        }
        vx = rvx; vy = rvy; ox = rox; oy = roy; oz = roz; W = rW; done = true;
        break;
      }
      vx = vxn; vy = vyn;
      [ox, oy, oz] = updW(M, R, ms, mw, st, ct, ox, oy, oz, a, ap, dp);
      W += dp * Math.abs(vy) * ct;
      if (++steps > 10 * maxSteps) break;
    }
    // Restitution
    const target = ee * ee * W;
    let Wr = 0; steps = 0; dp = Math.max(target / maxSteps, dp0);
    while (Wr < target) {
      const [a, ap] = slipAngles(R, st, ct, vx, vy, ox, oy, oz);
      const next = dp * Math.abs(vy) * ct;
      if (Wr + next > target) {
        const rdp = (target - Wr) / (Math.abs(vy) * ct);
        [vx, vy] = updV(M, ms, mw, st, ct, vx, vy, a, ap, rdp);
        [ox, oy, oz] = updW(M, R, ms, mw, st, ct, ox, oy, oz, a, ap, rdp);
        break;
      }
      [vx, vy] = updV(M, ms, mw, st, ct, vx, vy, a, ap, dp);
      [ox, oy, oz] = updW(M, R, ms, mw, st, ct, ox, oy, oz, a, ap, dp);
      Wr += dp * Math.abs(vy) * ct;
      if (++steps > 10 * maxSteps) break;
    }
    return [vx, vy, ox, oy, oz];
  }

  // normal: Einheitsnormale der Bande (Richtung egal, wird zur Bewegung hin gedreht)
  function ballCushion(b, P, normal) {
    let n = normal.slice();
    if (dot(n, b.v) <= 0) n = mul(n, -1);
    const vn = Math.abs(dot(n, b.v));
    const f_c = Math.min(Math.max(P.f_c + P.f_slope * (vn - 1), 0), 0.6);
    const e_c = Math.min(Math.max(P.e_c - P.e_slope * (vn - 1), 0.4), 0.98);
    const turn = Math.PI / 2 - angle(n);
    const v = rot(b.v, turn), w = rot(b.w, turn);
    const [vx, vy, ox, oy, oz] = mathavan(P.m, P.R, P.h, e_c, P.u_s, f_c, v[0], v[1], w[0], w[1], w[2], 1000, 0.001);
    return { r: b.r.slice(), v: rot([vx, vy, v[2]], -turn), w: rot([ox, oy, oz], -turn), s: SLIDING, vn };
  }

  // ---------- Simulation ----------
  const WALLS = [
    { axis: 0, side: 0, normal: [1, 0, 0], name: 'links' },
    { axis: 0, side: 1, normal: [-1, 0, 0], name: 'rechts' },
    { axis: 1, side: 0, normal: [0, 1, 0], name: 'unten' },
    { axis: 1, side: 1, normal: [0, -1, 0], name: 'oben' }
  ];

  // balls: [{r:[x,y]}] (ruhend); shot: {cue, V0, phi, side, height}; table: {X, Y}
  // → {events:[{t,type,i,j,wall,speed}], snaps:[{t, balls}], duration}
  function simulate(balls, shot, table, P = PARAMS, opts = {}) {
    const R = P.R, X = table.X, Y = table.Y;
    const H = opts.step || 0.002, maxT = opts.maxTime || 60;
    let st = balls.map(b => ({ r: [b.r[0], b.r[1], 0], v: [0, 0, 0], w: [0, 0, 0], s: STATIONARY }));
    st[shot.cue] = strike(st[shot.cue], P, shot.V0, shot.phi, shot.side || 0, shot.height || 0);
    const events = [{ t: 0, type: 'cue', i: shot.cue }];
    const snaps = [{ t: 0, balls: st.map(clone) }];
    let t = 0;
    const lim = [[R, X - R], [R, Y - R]];

    // Abstand − Kontaktabstand für ein Ballpaar nach Zeit tau
    const pairGap = (i, j, tau) => {
      const a = evolve(st[i], P, tau).r, b = evolve(st[j], P, tau).r;
      return Math.hypot(b[0] - a[0], b[1] - a[1]) - 2 * R;
    };
    const wallGap = (i, w, tau) => {
      const p = evolve(st[i], P, tau).r[w.axis];
      return w.side === 0 ? p - lim[w.axis][0] : lim[w.axis][1] - p;
    };
    const bisect = (f, lo, hi) => {      // f(lo) > 0, f(hi) <= 0
      for (let k = 0; k < 48 && hi - lo > 1e-10; k++) {
        const mid = 0.5 * (lo + hi);
        if (f(mid) > 0) lo = mid; else hi = mid;
      }
      return hi;
    };

    while (t < maxT) {
      if (st.every(b => b.s === STATIONARY)) break;
      const end = st.map(b => evolve(b, P, H));
      let best = null;

      for (let i = 0; i < st.length; i++) {
        for (let j = i + 1; j < st.length; j++) {
          if (st[i].s <= SPINNING && st[j].s <= SPINNING) continue;
          const p0 = sub(st[j].r, st[i].r), p1 = sub(end[j].r, end[i].r);
          const d = sub(p1, p0);
          const vr = sub(st[j].v, st[i].v);
          // nähern sie sich? (frisch gestoßene Paare liegen genau auf Kontakt)
          const g0 = Math.hypot(p0[0], p0[1]) - 2 * R;
          if (g0 < 1e-9 && dot(p0, vr) >= 0) continue;
          // lineare Näherung im Schritt: kleinster Abstand
          const dd = d[0] * d[0] + d[1] * d[1];
          let s = dd > 0 ? -(p0[0] * d[0] + p0[1] * d[1]) / dd : 0;
          s = Math.min(1, Math.max(0, s));
          const tau = s * H;
          if (Math.hypot(p0[0] + s * d[0], p0[1] + s * d[1]) > 2 * R + 1e-6) continue;
          if (pairGap(i, j, tau) > 0) continue;
          const tc = g0 <= 0 ? 0 : bisect(x => pairGap(i, j, x), 0, tau);
          if (!best || tc < best.tau) best = { tau: tc, type: 'ball', i, j };
        }
        if (st[i].s <= SPINNING) continue;
        for (const w of WALLS) {
          const q = end[i].r[w.axis];
          const out = w.side === 0 ? q < lim[w.axis][0] : q > lim[w.axis][1];
          if (!out) continue;
          const g0 = wallGap(i, w, 0);
          const tc = g0 <= 0 ? 0 : bisect(x => wallGap(i, w, x), 0, H);
          if (!best || tc < best.tau) best = { tau: tc, type: 'cushion', i, wall: w };
        }
      }

      if (!best) { st = end; t += H; continue; }

      st = st.map(b => evolve(b, P, best.tau));
      t += best.tau;
      if (best.type === 'ball') {
        const [a, b, dvn] = ballBall(st[best.i], st[best.j], P);
        st[best.i] = a; st[best.j] = b;
        events.push({ t, type: 'ball', i: best.i, j: best.j, speed: dvn });
      } else {
        const b = st[best.i];
        if (dot(b.v, best.wall.normal) < 0) {           // nur auf die Bande zu
          const nb = ballCushion(b, P, best.wall.normal);
          st[best.i] = nb;
          events.push({ t, type: 'cushion', i: best.i, wall: best.wall.name, speed: nb.vn });
        }
        // Lage an der Bande festhalten (Rundung)
        const r = st[best.i].r, ax = best.wall.axis;
        r[ax] = Math.min(Math.max(r[ax], lim[ax][0]), lim[ax][1]);
      }
      snaps.push({ t, balls: st.map(clone) });
    }
    snaps.push({ t, balls: st.map(clone) });
    return { events, snaps, duration: t };
  }

  // Lage aller Bälle zur Zeit t (für die Wiedergabe)
  function stateAt(sim, t, P = PARAMS) {
    const sn = sim.snaps;
    let lo = 0, hi = sn.length - 1;
    while (lo < hi) { const mid = (lo + hi + 1) >> 1; if (sn[mid].t <= t) lo = mid; else hi = mid - 1; }
    const s = sn[lo];
    return s.balls.map(b => evolve(b, P, Math.max(0, t - s.t)));
  }

  const api = { PARAMS, simulate, stateAt, strike, evolve, ballBall, ballCushion,
                STATIONARY, SPINNING, SLIDING, ROLLING };
  root.CaromPhysics = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(typeof window !== 'undefined' ? window : globalThis);
