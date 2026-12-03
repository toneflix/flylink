import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { Assets } from '../android/assets.mjs';

/** The store assets plus the Windows app's Lucide icons, which cover the computer screens. */
export class PromoAssets extends Assets {
  load() {
    const assets = super.load();

    return { ...assets, icons: { ...this.windowsIcons(), ...assets.icons } };
  }

  windowsIcons() {
    const source = readFileSync(join(this.root, 'windows/src/FlyyLink/Icons/Lucide.cs'), 'utf8');
    const icons = {};

    for (const [, name, d] of source.matchAll(/Lucide\.(\w+) => "([^"]+)"/g)) {
      const kebab = name.replace(/([a-z0-9])([A-Z0-9])/g, '$1-$2').toLowerCase();
      icons[kebab] = `<svg viewBox="0 0 24 24" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="${d}" fill="none" stroke="currentColor"/></svg>`;
    }

    return icons;
  }
}
