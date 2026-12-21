// Generates the synthetic replay fixtures (exported-session schema 1) and their expected results.
// Coordinates are synthetic, not footage. Run from the repo: node replay/tests/fixtures/make_fixtures.mjs
// The expected values are computed here independently (same least-squares definition as the
// C++ core, applied to the rounded CSV values), so CTest compares two implementations.
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const PX_PER_M = 1000;           // calibration.json for session_basic
const WINDOW = 0.2;

const eventsHeader = 'clip_id,attempt_id,kind,outcome,reason,intended_block,estimated_onset_s,first_motion_s,confirmation_s,' +
  'decision_latency_s,count_corrections,desired_start_s,desired_end_s,available_start_s,available_end_s,' +
  'segment_files,status,failure_reason,missing_pre_s,missing_post_s,impact_window_ok,impact_gaps,frames';
const framesHeader = 'clip_id,attempt_id,source_index,pts_s,pts_value,timescale,segment_id,segment_file,segment_frame_index,' +
  'segment_time_s,gap_before_s,dropped_before,analyzed,ball_x_px,ball_y_px,ball_diameter_px,candidates,crop';
const refsHeader = 'attempt_id,clip_id,mevo_launch_speed,mevo_speed_unit,mevo_launch_direction,mevo_direction_unit,' +
  'mevo_distance,mevo_distance_unit,mevo_no_read,tape_offset,tape_offset_unit,notes';

const f6 = (v) => v.toFixed(6);
const f2 = (v) => v.toFixed(2);

// Deterministic jitter.
let seed = 12345;
const rand = () => { seed = (seed * 1103515245 + 12345) % 2147483648; return seed / 2147483648; };

/**
 * spec: { id, onset, start:[x,y], speedMps, angleDeg (from +x, y down), fps, timescale, jitterS,
 *         lostAfter (samples after onset), duplicateAt (index), noClip }
 */
function makeAttempt(spec) {
  const frames = [];
  const dt = 1 / spec.fps;
  const ang = spec.angleDeg * Math.PI / 180;
  const v = [Math.cos(ang) * spec.speedMps * PX_PER_M, Math.sin(ang) * spec.speedMps * PX_PER_M];
  let idx = 0, afterOnset = 0;
  for (let k = -30; k <= 30; k++) {
    let t = spec.onset + k * dt;
    if (spec.jitterS && k !== 0) t += (rand() * 2 - 1) * spec.jitterS;
    const value = Math.round(t * spec.timescale);
    const tq = value / spec.timescale;
    const moving = tq >= spec.onset - 1e-12;
    const tau = Math.max(0, tq - spec.onset);
    let ball = [spec.start[0] + v[0] * tau, spec.start[1] + v[1] * tau];
    let has = true;
    if (moving) { afterOnset++; if (spec.lostAfter !== undefined && afterOnset > spec.lostAfter) has = false; }
    frames.push({ idx: idx++, value, ts: spec.timescale, t: tq, has, x: Number(f2(ball[0])), y: Number(f2(ball[1])), d: 42.67 });
    if (spec.duplicateAt === k) frames.push({ ...frames[frames.length - 1], idx: idx++ });
  }
  return frames;
}

function lsq(samples) {
  const n = samples.length;
  const tm = samples.reduce((a, s) => a + s.t, 0) / n;
  const xm = samples.reduce((a, s) => a + s.x, 0) / n;
  const ym = samples.reduce((a, s) => a + s.y, 0) / n;
  let stt = 0, stx = 0, sty = 0;
  for (const s of samples) { const d = s.t - tm; stt += d * d; stx += d * (s.x - xm); sty += d * (s.y - ym); }
  return [stx / stt, sty / stt];
}

function expected(spec, frames, target, scale) {
  const base = { attempt_id: spec.id, clip_id: spec.noClip ? '' : `A${spec.id}` };
  if (spec.noClip) return { ...base, status: 'rejected', rejection_reason: 'no_clip_frames' };
  const seen = new Set(); const uniq = [];
  for (const f of frames) { if (seen.has(f.value)) continue; seen.add(f.value); uniq.push(f); }
  const w = uniq.filter((f) => f.has && f.t >= spec.onset - 1e-9 && f.t <= spec.onset + WINDOW + 1e-9);
  if (w.length < 3) return { ...base, status: 'rejected', rejection_reason: 'too_few_samples', valid_samples: w.length };
  const [vx, vy] = lsq(w);
  const speedPx = Math.hypot(vx, vy);
  const cross = target[0] * vy - target[1] * vx, dot = target[0] * vx + target[1] * vy;
  const dir = Math.atan2(cross, dot) * 180 / Math.PI;
  return {
    ...base, status: scale ? 'ok' : 'diagnostic_only', rejection_reason: '',
    interval_speed_mps: scale ? speedPx / PX_PER_M : null, interval_speed_px_s: speedPx,
    direction_deg: dir, valid_samples: w.length,
  };
}

function writeSession(name, specs, { target = { x: 1, y: 0 }, calibrated = true, notes = { calibrationValid: 'yes' } } = {}) {
  const dir = join(here, name);
  mkdirSync(join(dir, 'segments'), { recursive: true });
  const events = [eventsHeader], framesOut = [framesHeader], refs = [refsHeader], exp = [];
  for (const spec of specs) {
    const frames = makeAttempt(spec);
    if (spec.noClip) {
      events.push(['', spec.id, 'confirmed', 'confirmed', 'forward', '', f6(spec.onset), f6(spec.onset + 0.02), f6(spec.onset + 0.15), '0.150000', '',
        '', '', '', '', '', 'no_clip', 'research recording off or not retained', '', '', '', '0', '0'].join(','));
    } else {
      const cid = `A${spec.id}`;
      for (const f of frames) {
        framesOut.push([cid, spec.id, f.idx, f6(f.t), f.value, f.ts, 1, 'segments/seg-00001.mov', f.idx, '', '', 0, 1,
          f.has ? f2(f.x) : '', f.has ? f2(f.y) : '', f.has ? f2(f.d) : '', f.has ? 1 : 0, 'none'].join(','));
      }
      events.push([cid, spec.id, 'confirmed', 'confirmed', 'forward', spec.block ?? '', f6(spec.onset), f6(spec.onset + 0.02), f6(spec.onset + 0.15),
        '0.150000', '', f6(spec.onset - 2), f6(spec.onset + 2), f6(frames[0].t), f6(frames[frames.length - 1].t), 'segments/seg-00001.mov',
        'saved', '', '0.0000', '0.0000', '1', '0', frames.length].join(','));
      refs.push([spec.id, cid, '', '', '', '', '', '', '', '', '', ''].join(','));
    }
    if (spec.duplicateAttemptRow) events.push(events[events.length - 1]);
    exp.push(expected(spec, frames, [target.x, target.y], calibrated));
  }
  const manifest = {
    schemaVersion: 1,
    timing: { units: 'seconds', clock: 'synthetic', ptsValueTimescale: 'pts_s = pts_value / timescale' },
    dataKind: 'SYNTHETIC replay fixture: generated coordinates, no footage',
    counts: { ledgerCount: specs.length, auto: specs.length, manualAdds: 0, manualRemoves: 0, clips: { saved: specs.filter((s) => !s.noClip).length } },
    segments: [{ id: 1, file: 'segments/seg-00001.mov', firstPTS: 0, frames: 0, status: 'finalized' }],
    files: [],
    session: {
      sessionID: name, appVersion: 'fixture', deviceModelIdentifier: 'synthetic',
      geometry: { targetDirectionBuffer: target, displayUnit: 'centimeters', captureModeID: '1920x1080@60', zoomFactor: 1, framingConfirmed: true },
      notes,
    },
  };
  writeFileSync(join(dir, 'manifest.json'), JSON.stringify(manifest, null, 2) + '\n');
  writeFileSync(join(dir, 'events.csv'), events.join('\n') + '\n');
  writeFileSync(join(dir, 'frames.csv'), framesOut.join('\n') + '\n');
  writeFileSync(join(dir, 'references.csv'), refs.join('\n') + '\n');
  writeFileSync(join(dir, 'README.txt'), 'Synthetic replay fixture (schema 1). Generated by make_fixtures.mjs. Not footage.\n');
  writeFileSync(join(dir, 'segments', 'README.txt'), 'No video in fixtures: coordinate replay only.\n');
  if (calibrated) writeFileSync(join(dir, 'calibration.json'), JSON.stringify({ px_per_m: PX_PER_M, source: 'synthetic tape measure' }, null, 2) + '\n');
  const cols = ['attempt_id', 'clip_id', 'status', 'rejection_reason', 'interval_speed_mps', 'direction_deg', 'valid_samples'];
  const fmt = (v, p) => (v === null || v === undefined ? '' : (typeof v === 'number' ? v.toFixed(p) : String(v)));
  const lines = [cols.join(',')].concat(exp.map((e) => [e.attempt_id, e.clip_id, e.status, e.rejection_reason ?? '',
    fmt(e.interval_speed_mps, 6), fmt(e.direction_deg, 6), fmt(e.valid_samples, 0)].join(',')));
  writeFileSync(join(dir, 'expected_results.csv'), lines.join('\n') + '\n');
  console.log(`${name}: ${specs.length} attempts`);
  for (const e of exp) console.log('  ', JSON.stringify(e));
}

// session_basic: calibrated. Straight 2 m/s at 0°, mirrored ±5° starts, irregular timestamps,
// a duplicated frame, ball lost after 2 samples, and a confirmed attempt with no clip.
writeSession('session_basic', [
  { id: 1, onset: 10, start: [400, 600], speedMps: 2, angleDeg: 0, fps: 60, timescale: 600, block: 'medium' },
  { id: 2, onset: 20, start: [400, 560], speedMps: 1.5, angleDeg: 5, fps: 60, timescale: 600, block: 'slow' },
  { id: 3, onset: 30, start: [400, 640], speedMps: 1.5, angleDeg: -5, fps: 60, timescale: 600, block: 'slow' },
  { id: 4, onset: 40, start: [400, 600], speedMps: 2, angleDeg: 0, fps: 120, timescale: 1000000000, jitterS: 0.002, block: 'firm' },
  { id: 5, onset: 50, start: [400, 600], speedMps: 2, angleDeg: 0, fps: 60, timescale: 600, duplicateAt: 3 },
  { id: 6, onset: 60, start: [400, 600], speedMps: 1, angleDeg: 0, fps: 60, timescale: 600, lostAfter: 2 },
  { id: 7, onset: 70, start: [400, 600], speedMps: 1, angleDeg: 0, fps: 60, timescale: 600, noClip: true },
]);

// session_noscale: no calibration file and setup calibration not current -> diagnostics only.
writeSession('session_noscale', [
  { id: 11, onset: 10, start: [400, 600], speedMps: 2, angleDeg: 0, fps: 60, timescale: 600 },
], { calibrated: false, notes: { calibrationValid: 'no' } });
