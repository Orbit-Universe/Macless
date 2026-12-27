// expo-icon.mjs <projectDir> — print the absolute path of a PNG app icon for the project, or nothing.
// Order: expo.ios.icon (if a PNG, or the {light,dark} object's light) -> expo.icon -> assets/images/icon.png.
// Icon Composer `.icon` bundles are skipped (no Linux compiler); we fall back to the flat PNG.
import { existsSync, readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { execFileSync } from 'node:child_process';

const dir = resolve(process.argv[2] ?? '.');
let cfg = null;
try {
  // Resolved config (handles app.config.js / app.config.ts).
  const out = execFileSync('npx', ['expo', 'config', '--json', '--type', 'public'], {
    cwd: dir, stdio: ['ignore', 'pipe', 'ignore'], env: { ...process.env, CI: '1', EXPO_NO_TELEMETRY: '1' },
  });
  cfg = JSON.parse(out.toString());
} catch {
  try { cfg = JSON.parse(readFileSync(join(dir, 'app.json'), 'utf8')).expo; } catch { cfg = {}; }
}

const candidates = [];
const iosIcon = cfg?.ios?.icon;
if (typeof iosIcon === 'string') candidates.push(iosIcon);
else if (iosIcon && typeof iosIcon === 'object') candidates.push(iosIcon.light, iosIcon.any, iosIcon.dark);
candidates.push(cfg?.icon, './assets/images/icon.png', './assets/icon.png');

for (const c of candidates) {
  if (typeof c !== 'string' || !c.toLowerCase().endsWith('.png')) continue;
  const p = resolve(dir, c);
  if (existsSync(p)) { console.log(p); process.exit(0); }
}
