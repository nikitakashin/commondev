/*! @trycua/cursor-motion 0.1.0 · planMove
https://github.com/trycua/cua/tree/65c84a97cd518173aab66e9f4b4189cd1a353f92/libs/typescript/cursor-motion
MIT License

Copyright (c) 2025 Cua AI, Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/
//#region cursor-motion/src/dubins.ts
const TAU$1 = 2 * Math.PI;
function mod2pi(x) {
	const r = x - TAU$1 * Math.floor(x / TAU$1);
	return r < 0 ? r + TAU$1 : r;
}
function lsl(d, a, b) {
	const tmp0 = d + Math.sin(a) - Math.sin(b);
	const p2 = 2 + d * d - 2 * Math.cos(a - b) + 2 * d * (Math.sin(a) - Math.sin(b));
	if (p2 < 0) return null;
	const tmp1 = Math.atan2(Math.cos(b) - Math.cos(a), tmp0);
	return {
		t: mod2pi(-a + tmp1),
		p: Math.sqrt(p2),
		q: mod2pi(b - tmp1),
		types: [
			"L",
			"S",
			"L"
		]
	};
}
function rsr(d, a, b) {
	const tmp0 = d - Math.sin(a) + Math.sin(b);
	const p2 = 2 + d * d - 2 * Math.cos(a - b) + 2 * d * (Math.sin(b) - Math.sin(a));
	if (p2 < 0) return null;
	const tmp1 = Math.atan2(Math.cos(a) - Math.cos(b), tmp0);
	return {
		t: mod2pi(a - tmp1),
		p: Math.sqrt(p2),
		q: mod2pi(-b + tmp1),
		types: [
			"R",
			"S",
			"R"
		]
	};
}
function lsr(d, a, b) {
	const p2 = -2 + d * d + 2 * Math.cos(a - b) + 2 * d * (Math.sin(a) + Math.sin(b));
	if (p2 < 0) return null;
	const p = Math.sqrt(p2);
	const tmp1 = Math.atan2(-(Math.cos(a) + Math.cos(b)), d + Math.sin(a) + Math.sin(b)) - Math.atan2(-2, p);
	return {
		t: mod2pi(-a + tmp1),
		p,
		q: mod2pi(-mod2pi(b) + tmp1),
		types: [
			"L",
			"S",
			"R"
		]
	};
}
function rsl(d, a, b) {
	const p2 = d * d - 2 + 2 * Math.cos(a - b) - 2 * d * (Math.sin(a) + Math.sin(b));
	if (p2 < 0) return null;
	const p = Math.sqrt(p2);
	const tmp1 = Math.atan2(Math.cos(a) + Math.cos(b), d - Math.sin(a) - Math.sin(b)) - Math.atan2(2, p);
	return {
		t: mod2pi(a - tmp1),
		p,
		q: mod2pi(b - tmp1),
		types: [
			"R",
			"S",
			"L"
		]
	};
}
function rlr(d, a, b) {
	const tmp = (6 - d * d + 2 * Math.cos(a - b) + 2 * d * (Math.sin(a) - Math.sin(b))) / 8;
	if (Math.abs(tmp) > 1) return null;
	const p = mod2pi(TAU$1 - Math.acos(tmp));
	const t = mod2pi(a - Math.atan2(Math.cos(a) - Math.cos(b), d - Math.sin(a) + Math.sin(b)) + p / 2);
	return {
		t,
		p,
		q: mod2pi(a - b - t + p),
		types: [
			"R",
			"L",
			"R"
		]
	};
}
function lrl(d, a, b) {
	const tmp = (6 - d * d + 2 * Math.cos(a - b) + 2 * d * (Math.sin(b) - Math.sin(a))) / 8;
	if (Math.abs(tmp) > 1) return null;
	const p = mod2pi(TAU$1 - Math.acos(tmp));
	const t = mod2pi(-a + Math.atan2(-Math.cos(a) + Math.cos(b), d + Math.sin(a) - Math.sin(b)) + p / 2);
	return {
		t,
		p,
		q: mod2pi(mod2pi(b) - a - t + p),
		types: [
			"L",
			"R",
			"L"
		]
	};
}
/** Plan a Dubins path from `(x0, y0)` heading `th0` to `(x1, y1)` heading `th1`. */
function planDubins(x0, y0, th0, x1, y1, th1, turnRadius) {
	const r = Math.max(turnRadius, 1);
	const dx = x1 - x0;
	const dy = y1 - y0;
	const dd = Math.hypot(dx, dy);
	let best = null;
	if (dd >= .5) {
		const d = dd / r;
		const theta = mod2pi(Math.atan2(dy, dx));
		const a = mod2pi(th0 - theta);
		const b = mod2pi(th1 - theta);
		let bestLen = 1e400;
		for (const solver of [
			lsl,
			rsr,
			lsr,
			rsl,
			rlr,
			lrl
		]) {
			const sol = solver(d, a, b);
			if (!sol) continue;
			const len = sol.t + sol.p + sol.q;
			if (Number.isFinite(len) && len >= 0 && len < bestLen) {
				bestLen = len;
				best = sol;
			}
		}
	}
	if (!best) {
		const length = Math.max(dd, 1);
		return {
			length,
			sample(s) {
				const u = Math.min(Math.max(s / Math.max(length, 1), 0), 1);
				let diff = th1 - th0;
				while (diff > Math.PI) diff -= TAU$1;
				while (diff < -Math.PI) diff += TAU$1;
				return {
					x: x0 + (x1 - x0) * u,
					y: y0 + (y1 - y0) * u,
					heading: th0 + diff * u
				};
			}
		};
	}
	const sol = best;
	const l1 = sol.t * r;
	const l2 = sol.p * r;
	const l3 = sol.q * r;
	return {
		length: (sol.t + sol.p + sol.q) * r,
		sample(sIn) {
			if (sIn <= 0) return {
				x: x0,
				y: y0,
				heading: th0
			};
			const s = Math.min(sIn, l1 + l2 + l3);
			let x = x0;
			let y = y0;
			let th = th0;
			const advance = (len, seg) => {
				if (seg === "S") {
					x += Math.cos(th) * len;
					y += Math.sin(th) * len;
				} else {
					const dth = len / r * (seg === "L" ? 1 : -1);
					const side = seg === "L" ? Math.PI / 2 : -Math.PI / 2;
					const cx = x + Math.cos(th + side) * r;
					const cy = y + Math.sin(th + side) * r;
					const ang = Math.atan2(y - cy, x - cx);
					x = cx + Math.cos(ang + dth) * r;
					y = cy + Math.sin(ang + dth) * r;
					th += dth;
				}
			};
			if (s <= l1) {
				advance(s, sol.types[0]);
				return {
					x,
					y,
					heading: th
				};
			}
			advance(l1, sol.types[0]);
			if (s <= l1 + l2) {
				advance(s - l1, sol.types[1]);
				return {
					x,
					y,
					heading: th
				};
			}
			advance(l2, sol.types[1]);
			advance(s - l1 - l2, sol.types[2]);
			return {
				x,
				y,
				heading: th
			};
		}
	};
}
//#region cursor-motion/src/ease.ts
const linear = (t) => t;
/** Minimum-jerk: the profile of a relaxed human reach. */
const minJerk = (t) => t * t * t * (10 - 15 * t + 6 * t * t);
const smootherstep = (t) => t * t * t * (t * (6 * t - 15) + 10);
const inOutCubic = (t) => t < .5 ? 4 * t * t * t : 1 - (-2 * t + 2) ** 3 / 2;
const inOutSine = (t) => .5 - .5 * Math.cos(Math.PI * t);
const outCubic = (t) => 1 - (1 - t) ** 3;
/** CSS-style `cubic-bezier(x1, y1, x2, y2)`. */
function cubicBezier(x1, y1, x2, y2, t) {
	if (t <= 0) return 0;
	if (t >= 1) return 1;
	const cx1 = Math.min(Math.max(x1, 0), 1);
	const cx2 = Math.min(Math.max(x2, 0), 1);
	const coord = (a, b, u) => {
		const v = 1 - u;
		return 3 * v * v * u * a + 3 * v * u * u * b + u * u * u;
	};
	let lo = 0;
	let hi = 1;
	for (let i = 0; i < 52; i++) {
		const mid = .5 * (lo + hi);
		if (coord(cx1, cx2, mid) < t) lo = mid;
		else hi = mid;
	}
	return coord(y1, y2, .5 * (lo + hi));
}
const NAMED = {
	linear,
	min_jerk: minJerk,
	smootherstep,
	in_out_cubic: inOutCubic,
	in_out_sine: inOutSine,
	out_cubic: outCubic
};
/** The function behind an `Ease` value. */
function easeFn(ease) {
	if (typeof ease === "string") return NAMED[ease];
	if (ease.type === "cubic_bezier") {
		const { x1, y1, x2, y2 } = ease;
		return (t) => cubicBezier(x1, y1, x2, y2, t);
	}
	return NAMED[ease.type];
}
/** Base plus a smooth bump that pushes `over` past the end, peaking at `overAt`. */
function bumpProfile(base, over, overAt) {
	const a = Math.max(overAt * 10, 1.5);
	const b = Math.max((1 - overAt) * 10, 1.5);
	const peak = (a / (a + b)) ** a * (b / (a + b)) ** b;
	return (tau) => base(tau) + over * (tau ** a * (1 - tau) ** b / peak);
}
/** Damped wobble around the end from `start` on. */
function wobbleProfile(base, amp, cycles, decay, start) {
	return (tau) => {
		if (tau <= start) return base(tau);
		const u = (tau - start) / (1 - start);
		const ramp = smootherstep(Math.min(u / .18, 1));
		return base(tau) + amp * ramp * Math.exp(-decay * u) * Math.sin(2 * Math.PI * cycles * u) * (1 - u) ** 2 / Math.max(Math.exp(-decay * .12) * .77, 1e-6);
	};
}
//#region cursor-motion/src/geom.ts
const pt = (x, y) => ({
	x,
	y
});
const dist = (a, b) => Math.hypot(b.x - a.x, b.y - a.y);
const lerp = (a, b, t) => a + (b - a) * t;
const lerpPt = (a, b, t) => pt(lerp(a.x, b.x, t), lerp(a.y, b.y, t));
function unit(a, b) {
	let d = dist(a, b);
	if (d === 0) d = 1;
	return pt((b.x - a.x) / d, (b.y - a.y) / d);
}
/** 90 degrees counter-clockwise in screen space (y down). */
const perp = (u) => pt(-u.y, u.x);
const TAU = 2 * Math.PI;
/** Wrap an angle into `(-PI, PI]`. */
function wrapAngle(a) {
	let r = a % TAU;
	if (r > Math.PI) r -= TAU;
	if (r < -Math.PI) r += TAU;
	return r;
}
/** Anchor (body point) that places the hotspot on `(x, y)` at `heading`. */
function anchorForPointer(x, y, heading) {
	return [x + Math.cos(heading) * 16, y + Math.sin(heading) * 16];
}
/** Hotspot for an anchor at `heading`. */
function pointerForAnchor(x, y, heading) {
	return [x - Math.cos(heading) * 16, y - Math.sin(heading) * 16];
}
//#region cursor-motion/src/effects.ts
/**
* Geometry of the motion effects at a moment of a move: comet trail, speed
* glow, magnet glow, click ripple and click squish. The renderer paints it.
*/
const DEFAULT_TRAIL = Object.freeze({
	secs: .18,
	fadeLen: 60,
	steps: 26,
	tailWidth: 2,
	headWidth: 12,
	alpha: .38,
	anchorOffset: 16
});
//#region cursor-motion/src/style.ts
/** Minimum move time of the floor timings, or `null`. */
function timingFloorMs(timing) {
	switch (timing) {
		case "relaxed": return 450;
		case "steady": return 600;
		case "calm": return 750;
		default: return null;
	}
}
const EFFECT_NAMES = [
	"trail",
	"glow",
	"magnet",
	"ripple",
	"squish"
];
const NO_EFFECTS = {
	trail: false,
	glow: false,
	magnet: false,
	ripple: false,
	squish: false
};
/** Effects a style turns on when the caller leaves them unset. */
function defaultEffects(style) {
	const on = (...names) => {
		const out = { ...NO_EFFECTS };
		for (const n of names) out[n] = true;
		return out;
	};
	switch (style) {
		case "signature_arc": return on();
		case "spring_settle": return on("glow", "squish");
		case "magnetic": return on("magnet", "ripple");
		case "comet_swoop": return on("trail", "ripple");
		case "adaptive": return on("squish");
		case "classic": return on();
	}
}
function resolveEffects(overrides, base) {
	const out = { ...base };
	for (const n of EFFECT_NAMES) {
		const v = overrides?.[n];
		if (v !== void 0 && v !== null) out[n] = v;
	}
	return out;
}
/** Fixed-timing duration when `glideDurationMs` is 0. */
const DEFAULT_FIXED_MS = 1430;
//#region cursor-motion/src/params.ts
const DEFAULT_PARAMS = Object.freeze({
	style: "signature_arc",
	timing: "steady",
	effects: {},
	startHandle: .3,
	endHandle: .3,
	arcSize: .25,
	arcFlow: 0,
	spring: .72,
	glideDurationMs: 0,
	peakSpeed: 900,
	minStartSpeed: 300,
	minEndSpeed: 200,
	turnRadius: 80
});
const motionParams = (p = {}) => ({
	...DEFAULT_PARAMS,
	...p,
	effects: { ...p.effects ?? {} }
});
const resolvedEffects = (p) => resolveEffects(p.effects, defaultEffects(p.style));
//#region cursor-motion/src/path.ts
/** A parametric path with an arc-length table, so speed curves act on distance. */
var Path = class {
	f;
	length;
	us;
	ss;
	p0;
	p1;
	t0;
	t1;
	constructor(f, n) {
		this.f = f;
		this.us = new Float64Array(n + 1);
		this.ss = new Float64Array(n + 1);
		let prev = f(0);
		let total = 0;
		for (let i = 1; i <= n; i++) {
			const u = i / n;
			const p = f(u);
			total += Math.hypot(p.x - prev.x, p.y - prev.y);
			this.us[i] = u;
			this.ss[i] = total;
			prev = p;
		}
		this.length = total;
		this.p0 = f(0);
		this.p1 = f(1);
		this.t0 = unit(f(.001), this.p0);
		this.t1 = unit(f(.999), this.p1);
	}
	/** The point `frac` of the way along by distance; extrapolates past the ends. */
	atFraction(frac) {
		const len = this.length;
		if (len < 1e-9) return this.f(Math.min(Math.max(frac, 0), 1));
		if (frac > 1) return pt(this.p1.x + this.t1.x * (frac - 1) * len, this.p1.y + this.t1.y * (frac - 1) * len);
		if (frac < 0) return pt(this.p0.x + this.t0.x * -frac * len, this.p0.y + this.t0.y * -frac * len);
		const target = frac * len;
		let lo = 0;
		let hi = this.ss.length - 1;
		while (hi - lo > 1) {
			const mid = lo + hi >> 1;
			if (this.ss[mid] < target) lo = mid;
			else hi = mid;
		}
		let span = this.ss[hi] - this.ss[lo];
		if (span === 0) span = 1;
		return this.f(lerp(this.us[lo], this.us[hi], (target - this.ss[lo]) / span));
	}
};
const cubic = (p0, p1, p2, p3) => (u) => {
	const v = 1 - u;
	const a = v * v * v;
	const b = 3 * v * v * u;
	const c = 3 * v * u * u;
	const d = u * u * u;
	return pt(a * p0.x + b * p1.x + c * p2.x + d * p3.x, a * p0.y + b * p1.y + c * p2.y + d * p3.y);
};
const quad = (p0, p1, p2) => (u) => {
	const v = 1 - u;
	return pt(v * v * p0.x + 2 * v * u * p1.x + u * u * p2.x, v * v * p0.y + 2 * v * u * p1.y + u * u * p2.y);
};
/** The Cua bezier as a path. */
function cuaPath(a, b, shape) {
	const dx = b.x - a.x;
	const dy = b.y - a.y;
	const len = Math.max(Math.hypot(dx, dy), 1);
	const px = -dy / len;
	const py = dx / len;
	const deflection = len * shape.arcSize;
	const flow = (shape.arcFlow + 1) / 2;
	const c1d = deflection * (1 - .5 * flow);
	const c2d = deflection * (1 - .5 * (1 - flow));
	const c1 = pt(a.x + dx * shape.startHandle + px * c1d, a.y + dy * shape.startHandle + py * c1d);
	const c2 = pt(b.x - dx * shape.endHandle + px * c2d, b.y - dy * shape.endHandle + py * c2d);
	return new Path(cubic(a, c1, c2, b), 256);
}
/** Gentle single-sided quadratic curve. */
function bowPath(a, b, amount) {
	const d = dist(a, b);
	const n = perp(unit(a, b));
	const m = lerpPt(a, b, .5);
	return new Path(quad(a, pt(m.x + n.x * amount * d, m.y + n.y * amount * d), b), 256);
}
const straightPath = (a, b) => new Path((u) => lerpPt(a, b, u), 8);
/** Chord side that bends paths upward for horizontal moves. */
const naturalSide = (a, b) => unit(a, b).x >= 0 ? -1 : 1;
//#region cursor-motion/src/rng.ts
/** FNV-1a over UTF-16 code units. */
function hashString(text) {
	let h = 0x811c9dc5;
	for (let i = 0; i < text.length; i++) {
		h ^= text.charCodeAt(i);
		h = Math.imul(h, 16777619);
	}
	return h >>> 0;
}
/** mulberry32, bit-identical to the Rust crate and the motion lab. */
var Rng = class {
	state;
	constructor(seed) {
		this.state = hashString(seed) || 1;
	}
	next() {
		let t = this.state = this.state + 0x6d2b79f5 >>> 0;
		t = Math.imul(t ^ t >>> 15, t | 1);
		t ^= t + Math.imul(t ^ t >>> 7, t | 61);
		return ((t ^ t >>> 14) >>> 0) / 4294967296;
	}
	range(lo, hi) {
		return lo + (hi - lo) * this.next();
	}
};
//#region cursor-motion/src/spec.ts
/** The Fitts model the director's-cut styles share. */
const fittsDuration = (scale) => ({
	type: "fitts",
	a: 150,
	b: 120,
	minMs: 300,
	maxMs: 1e3,
	scale
});
function durationMs(d, distance, width) {
	const clamp = (v, lo, hi) => Math.min(Math.max(v, lo), hi);
	switch (d.type) {
		case "fixed": return d.ms;
		case "fitts": return clamp(d.a + d.b * Math.log2(distance / Math.max(width, 4) + 1), d.minMs, d.maxMs) * d.scale;
		case "distance": return clamp(d.baseMs + d.msPerPt * distance, d.minMs, d.maxMs);
	}
}
/** Scale a style's own arc by the `arcSize` knob and shift its flow by `arcFlow`. */
function knobShape(params, arcSize, arcFlow) {
	return {
		startHandle: params.startHandle,
		endHandle: params.endHandle,
		arcSize: arcSize * (params.arcSize / DEFAULT_PARAMS.arcSize),
		arcFlow: Math.min(Math.max(arcFlow + params.arcFlow, -1), 1)
	};
}
/**
* The spec behind a built-in style. `magnetic`, `adaptive` and `classic` are
* simulations rather than specs and return `null`.
*/
function specForStyle(style, params = {}) {
	const p = motionParams({
		...params,
		style
	});
	const base = (path, ease, settle, duration) => ({
		path,
		ease,
		settle,
		duration,
		heading: "tangent",
		effects: resolvedEffects(p),
		trail: { ...DEFAULT_TRAIL }
	});
	switch (style) {
		case "signature_arc": return base({
			type: "arc",
			...knobShape(p, .16, .15)
		}, "min_jerk", {
			type: "follow_through",
			amount: .018,
			maxPt: 8,
			at: .82
		}, fittsDuration(1.1));
		case "spring_settle": return base({
			type: "arc",
			...knobShape(p, .12, 0)
		}, "min_jerk", {
			type: "spring",
			amount: .05,
			maxPt: 6,
			cycles: 1.3,
			decay: 2.6,
			start: .55,
			glideEnd: .68
		}, fittsDuration(1.35));
		case "comet_swoop": return base({
			type: "arc",
			...knobShape(p, .24, .2)
		}, "in_out_cubic", { type: "none" }, fittsDuration(1.15));
		default: return null;
	}
}
//#region cursor-motion/src/plan.ts
/** Sample period of every planned trajectory, ms (120 Hz). */
const DT_MS = 1e3 / 120;
/** The arrow's rest heading: pointing up and to the left. */
const REST_HEADING = Math.PI / 4;
const ARRIVAL_TOLERANCE_PT = 1;
const REDUCED_MOTION_MS = 120;
function sampleTimed(pos, ms) {
	const c = Math.ceil(ms / DT_MS);
	const n = Math.max(Number.isFinite(c) && c > 0 ? c : 0, 2);
	const out = [];
	for (let i = 0; i <= n; i++) {
		const tau = i / n;
		const p = pos(tau);
		out.push({
			t: tau * ms,
			x: p.x,
			y: p.y
		});
	}
	return out;
}
function pinEnds(samples, from, aim) {
	if (samples.length) {
		samples[0].x = from.x;
		samples[0].y = from.y;
		samples[samples.length - 1].x = aim.x;
		samples[samples.length - 1].y = aim.y;
	}
	return samples;
}
const glide = (from, aim, path, profile, ms) => pinEnds(sampleTimed((tau) => path.atFraction(profile(tau)), ms), from, aim);
function speedShaped(from, aim, path, shape, ms) {
	const N = 600;
	const ts = /* @__PURE__ */ new Float64Array(601);
	for (let i = 1; i <= N; i++) ts[i] = ts[i - 1] + 1 / Math.max(shape((i - .5) / N), .001);
	const total = ts[N];
	return pinEnds(sampleTimed((tau) => {
		const target = tau * total;
		let lo = 0;
		let hi = N;
		while (hi - lo > 1) {
			const mid = lo + hi >> 1;
			if (ts[mid] < target) lo = mid;
			else hi = mid;
		}
		const f = (target - ts[lo]) / Math.max(ts[hi] - ts[lo], 1e-9);
		return path.atFraction((lo + f) / N);
	}, ms), from, aim);
}
const ctxD = (c) => dist(c.from, c.aim);
const targetWidth = (c) => Math.max(Math.min(c.target[2], c.target[3]), 4);
const side = (c) => naturalSide(c.from, c.aim);
/** Global Fitts timing: `150 + 120 log2(D / W + 1)` ms, 300..1000. */
function fittsTimingMs(d, w) {
	return Math.min(Math.max(150 + 120 * Math.log2(d / Math.max(w, 4) + 1), 300), 1e3);
}
/** `deliberate` timing: `400 + 120 log2(D / W + 1)` ms, 450..1300. */
function deliberateTimingMs(d, w) {
	return Math.min(Math.max(400 + 120 * Math.log2(d / Math.max(w, 4) + 1), 450), 1300);
}
function generateSpec(spec, c) {
	const s = side(c);
	const sp = spec.path;
	const path = sp.type === "straight" ? straightPath(c.from, c.aim) : sp.type === "arc" ? cuaPath(c.from, c.aim, {
		...sp,
		arcSize: sp.arcSize * s
	}) : bowPath(c.from, c.aim, sp.amount * s);
	const ease = easeFn(spec.ease);
	const ms = durationMs(spec.duration, ctxD(c), targetWidth(c));
	const st = spec.settle;
	switch (st.type) {
		case "none": return glide(c.from, c.aim, path, ease, ms);
		case "follow_through": {
			const over = Math.min(st.amount, st.maxPt / Math.max(ctxD(c), 1));
			return glide(c.from, c.aim, path, bumpProfile(ease, over, st.at), ms);
		}
		case "spring": {
			const amp = Math.min(st.amount, st.maxPt / Math.max(ctxD(c), 1));
			const glideEnd = st.glideEnd;
			const profile = wobbleProfile((t) => ease(Math.min(t / glideEnd, 1)), amp, st.cycles, st.decay, st.start);
			return glide(c.from, c.aim, path, profile, ms);
		}
	}
}
function magnetic(c) {
	const path = bowPath(c.from, c.aim, .04 * side(c));
	const len = path.length;
	const radius = Math.min(40, len * .5);
	const pull = .45;
	const enterSpeed = 300;
	const out = [{
		t: 0,
		x: c.from.x,
		y: c.from.y
	}];
	let s = 0;
	let v = 0;
	let t = 0;
	let snap = null;
	const dt = DT_MS / 1e3;
	while (s < len && t < 4) {
		const rem = len - s;
		if (rem > radius) v = Math.min(1500, v + 7e3 * dt, enterSpeed + 5.5 * (rem - radius));
		else {
			if (snap === null) snap = t * 1e3;
			v += 26e3 * pull * (radius / Math.max(rem, 6)) * dt;
		}
		s = Math.min(len, s + v * dt);
		t += dt;
		const q = path.atFraction(s / len);
		out.push({
			t: t * 1e3,
			x: q.x,
			y: q.y
		});
	}
	return [pinEnds(out, c.from, c.aim), snap ?? t * 1e3];
}
const plain = (path, ease, duration) => ({
	path,
	ease,
	settle: { type: "none" },
	duration,
	heading: "tangent",
	effects: { ...NO_EFFECTS },
	trail: { ...DEFAULT_TRAIL }
});
const FITTS_MS = {
	type: "fitts",
	a: 50,
	b: 150,
	minMs: 180,
	maxMs: 1400,
	scale: 1
};
const fittsMinjerk = (c) => generateSpec(plain({
	type: "bow",
	amount: .02
}, "min_jerk", FITTS_MS), c);
function keynoteSwoop(c, rng) {
	const arc = rng.range(.25, .35);
	return generateSpec(plain({
		type: "arc",
		startHandle: .3,
		endHandle: .3,
		arcSize: arc,
		arcFlow: .2
	}, "in_out_cubic", {
		type: "distance",
		baseMs: 350,
		msPerPt: .35,
		minMs: 450,
		maxMs: 1100
	}), c);
}
function preciseClick(c) {
	const fp = .15;
	const fs = .35;
	const shape = (s) => s < .4 ? .04 + Math.sin(Math.PI * s / .8) : s < .85 ? 1 - .65 * inOutSine((s - .4) / .44999999999999996) : .02 + fs * Math.sqrt(Math.max((1 - s) / fp, 0));
	const path = bowPath(c.from, c.aim, .03 * side(c));
	return speedShaped(c.from, c.aim, path, shape, durationMs(FITTS_MS, ctxD(c), targetWidth(c)) * 1.2);
}
/** Which generator `adaptive` picks for a move. */
function adaptivePick(c) {
	if (targetWidth(c) < 16) return "precise_click";
	if (ctxD(c) > 900) return "keynote_swoop";
	return "fitts_minjerk";
}
function retime(samples, targetMs) {
	const total = samples.length ? samples[samples.length - 1].t : 0;
	if (Number.isNaN(total) || total <= 0 || samples.length < 3) return;
	const k = targetMs / total;
	for (const s of samples) s.t *= k;
}
function applyTiming(samples, events, c, timing, fixedMs) {
	const total = samples.length ? samples[samples.length - 1].t : 0;
	let want;
	const last = samples.length ? samples[samples.length - 1] : c.aim;
	const d = dist(c.from, pt(last.x, last.y));
	const w = Math.min(c.target[2], c.target[3]);
	const floor = timingFloorMs(timing);
	if (timing === "native") return;
	if (timing === "fixed") want = fixedMs;
	else if (timing === "fitts") want = fittsTimingMs(d, w);
	else if (timing === "deliberate") want = deliberateTimingMs(d, w);
	else {
		if (floor === null || total >= floor) return;
		want = floor;
	}
	if (total > 0) {
		retime(samples, want);
		for (let i = 0; i < events.length; i++) events[i] = events[i] * want / total;
	}
}
/** A planned move, played back by time. */
var Trajectory = class {
	samples;
	arrivalT;
	snapT;
	target;
	targetKnown;
	effects;
	trail;
	style;
	constructor(samples, arrivalT, snapT, target, targetKnown, effects, trail, style) {
		this.samples = samples;
		this.arrivalT = arrivalT;
		this.snapT = snapT;
		this.target = target;
		this.targetKnown = targetKnown;
		this.effects = effects;
		this.trail = trail;
		this.style = style;
	}
	duration() {
		return this.samples.length ? this.samples[this.samples.length - 1].t : 0;
	}
	end() {
		return this.samples[this.samples.length - 1];
	}
	/** Interpolated sample at `t` seconds, clamped to the ends. */
	sampleAt(t) {
		const first = this.samples[0];
		if (t <= first.t) return first;
		const last = this.end();
		if (t >= last.t) return last;
		let lo = 0;
		let hi = this.samples.length;
		while (lo < hi) {
			const mid = lo + hi >> 1;
			if (this.samples[mid].t <= t) lo = mid + 1;
			else hi = mid;
		}
		const a = this.samples[lo - 1];
		const b = this.samples[lo];
		const f = (t - a.t) / (b.t - a.t);
		return {
			t,
			x: lerp(a.x, b.x, f),
			y: lerp(a.y, b.y, f),
			heading: a.heading + wrapAngle(b.heading - a.heading) * f
		};
	}
	/** Hotspot velocity at `t`, pt/s. */
	velocityAt(t) {
		const h = .008;
		if (t > this.duration() + h) return [0, 0];
		const a = this.sampleAt(t - h);
		const b = this.sampleAt(t + h);
		return [(b.x - a.x) / (2 * h), (b.y - a.y) / (2 * h)];
	}
};
const TIP_ANGLE = -.75 * Math.PI;
function resolve(req) {
	const r = req.target;
	const known = !!r && r.every((v) => Number.isFinite(v)) && r[2] > 0 && r[3] > 0;
	const h = 12;
	return {
		from: req.from,
		to: req.to,
		fromHeading: req.fromHeading ?? REST_HEADING,
		endHeading: req.endHeading ?? REST_HEADING,
		target: known ? r : [
			req.to.x - h,
			req.to.y - h,
			24,
			24
		],
		targetKnown: known,
		seed: req.seed ?? ""
	};
}
function finish(rawIn, snapMs, q, effects, trail, style, mode) {
	const raw = rawIn.length ? rawIn : [{
		t: 0,
		x: q.to.x,
		y: q.to.y
	}];
	const n = raw.length;
	let rot = wrapAngle(q.fromHeading - q.endHeading);
	const samples = [];
	for (let i = 0; i < n; i++) {
		const a = raw[Math.max(i - 2, 0)];
		const b = raw[Math.min(i + 2, n - 1)];
		const dt = Math.max((b.t - a.t) / 1e3, .001);
		const vx = (b.x - a.x) / dt;
		const vy = (b.y - a.y) / dt;
		const speed = Math.hypot(vx, vy);
		let want = 0;
		if (mode === "tangent") {
			const w = Math.min(Math.max((speed - 40) / 260, 0), 1);
			want = wrapAngle(Math.atan2(vy, vx) - TIP_ANGLE) * w;
		}
		const step = i > 0 ? (raw[i].t - raw[i - 1].t) / 1e3 : 0;
		const k = 1 - Math.exp(-step * 22);
		rot += wrapAngle(want - rot) * k;
		samples.push({
			t: raw[i].t / 1e3,
			x: raw[i].x,
			y: raw[i].y,
			heading: q.endHeading + rot
		});
	}
	const end = samples[samples.length - 1];
	let t = end.t;
	const dt = DT_MS / 1e3;
	for (let i = 0; i < 36; i++) {
		if (Math.abs(rot) < .002) break;
		t += dt;
		rot -= rot * (1 - Math.exp(-.18333333333333332));
		samples.push({
			...end,
			t,
			heading: q.endHeading + rot
		});
	}
	samples[samples.length - 1] = {
		...samples[samples.length - 1],
		heading: q.endHeading
	};
	const hit = samples.find((s) => Math.hypot(s.x - q.to.x, s.y - q.to.y) <= ARRIVAL_TOLERANCE_PT);
	return new Trajectory(samples, hit ? hit.t : samples[samples.length - 1].t, snapMs === null ? null : snapMs / 1e3, q.target, q.targetKnown, effects, trail, style);
}
function reduced(q, style) {
	return finish(glide(q.from, q.to, straightPath(q.from, q.to), minJerk, REDUCED_MOTION_MS), null, q, { ...NO_EFFECTS }, { ...DEFAULT_TRAIL }, style, "fixed");
}
/** Plan one move for a built-in style. Unset params take Cua Driver's defaults. */
function planMove(params, req) {
	const p = motionParams(params);
	const q = resolve(req);
	const c = {
		from: q.from,
		aim: q.to,
		target: q.target
	};
	const fixedMs = p.glideDurationMs > 0 ? p.glideDurationMs : DEFAULT_FIXED_MS;
	const timing = (p.timing === "native" || p.timing === DEFAULT_PARAMS.timing) && p.glideDurationMs > 0 ? "fixed" : p.timing;
	if (req.reducedMotion) return reduced(q, p.style);
	if (p.style === "classic") return planClassic(p, q, timing, fixedMs);
	let spec = specForStyle(p.style, p);
	const floor = timingFloorMs(timing);
	if (spec && floor !== null) {
		const ms = durationMs(spec.duration, ctxD(c), targetWidth(c));
		spec = {
			...spec,
			duration: {
				type: "fixed",
				ms: Math.max(ms, floor)
			},
			ease: "in_out_sine"
		};
	}
	let raw;
	let snap = null;
	if (spec) raw = generateSpec(spec, c);
	else if (p.style === "magnetic") [raw, snap] = magnetic(c);
	else {
		const rng = new Rng(q.seed);
		const pick = adaptivePick(c);
		raw = pick === "precise_click" ? preciseClick(c) : pick === "keynote_swoop" ? keynoteSwoop(c, rng) : fittsMinjerk(c);
	}
	const events = snap === null ? [] : [snap];
	applyTiming(raw, events, c, timing, fixedMs);
	return finish(raw, events.length ? events[0] : null, q, resolvedEffects(p), { ...DEFAULT_TRAIL }, p.style, p.style === "magnetic" ? "fixed" : "tangent");
}
function planClassic(p, q, timing, fixedMs) {
	const OVERSHOOT = .8;
	const springC = 17 * p.spring / .72;
	const dt = DT_MS / 1e3;
	const [ax, ay] = anchorForPointer(q.from.x, q.from.y, q.fromHeading);
	const [tx, ty] = anchorForPointer(q.to.x, q.to.y, q.endHeading);
	const path = planDubins(ax, ay, q.fromHeading + Math.PI, tx, ty, q.endHeading + Math.PI, p.turnRadius);
	const pathLen = Math.max(path.length, 1);
	const fixed = timing === "fixed";
	const out = [];
	const push = (t, x, y, heading) => {
		const [px, py] = pointerForAnchor(x, y, heading);
		out.push({
			t,
			x: px,
			y: py,
			heading
		});
	};
	push(0, ax, ay, q.fromHeading);
	let d = 0;
	let t = 0;
	let speed = 0;
	let guard = 0;
	while (d < pathLen && guard < 2e4) {
		guard++;
		const u = Math.min(d / pathLen, 1);
		const profile = 30 * u * u * (1 - u) * (1 - u) / 1.875;
		const floor = u < .5 ? p.minStartSpeed : p.minEndSpeed;
		speed = fixed ? pathLen / (fixedMs / 1e3) : floor + (p.peakSpeed - floor) * profile;
		d += speed * dt;
		t += dt;
		if (d >= pathLen) break;
		const s = path.sample(d);
		push(t, s.x, s.y, s.heading + Math.PI);
	}
	const end = path.sample(pathLen);
	push(t, tx, ty, q.endHeading);
	let arrival = t;
	const impulse = fixed ? p.minEndSpeed : speed;
	let ox = 0;
	let oy = 0;
	let vx = impulse * OVERSHOOT * Math.cos(end.heading);
	let vy = impulse * OVERSHOOT * Math.sin(end.heading);
	for (let i = 0; i < 600; i++) {
		const sdt = dt / 4;
		for (let j = 0; j < 4; j++) {
			vx += (-400 * ox - springC * vx) * sdt;
			vy += (-400 * oy - springC * vy) * sdt;
			ox += vx * sdt;
			oy += vy * sdt;
		}
		t += dt;
		if (Math.hypot(ox, oy) < .3 && Math.hypot(vx, vy) < 2) break;
		push(t, tx + ox, ty + oy, q.endHeading);
	}
	push(t + dt, tx, ty, q.endHeading);
	if (timing === "fitts") {
		const total = out[out.length - 1].t;
		if (total > 0) {
			const k = fittsTimingMs(dist(q.from, q.to), Math.min(q.target[2], q.target[3])) / 1e3 / total;
			for (const s of out) s.t *= k;
			arrival *= k;
		}
	}
	return new Trajectory(out, arrival, null, q.target, q.targetKnown, resolvedEffects(p), { ...DEFAULT_TRAIL }, "classic");
}
