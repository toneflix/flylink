// Writes the reel's mock screens to mocks/ from the promo scenes, with fonts inlined so each page stands alone.
// Run from store/android after npm install there: npm run reel:mocks
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { PromoAssets } from '../promo/assets.mjs';
import { FRAME_CSS, FRAME_SCRIPT, SCENES } from './scenes.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = join(HERE, '../..');
const PROMO = join(HERE, '../promo/page');
const { chromium } = createRequire(join(HERE, '../android/package.json'))('playwright');

/** The promo page's stylesheets in order, with every font turned into a data URL. */
class Styles {
  static FILES = ['../../android/page/store.css', '../../android/page/app.css', '../../android/page/tv.css', 'promo.css'];

  read() {
    return Styles.FILES.map((file) => this.inline(join(PROMO, file))).join('\n');
  }

  inline(path) {
    return readFileSync(path, 'utf8').replace(/url\(([^)]+\.woff2)\)/g, (_, font) => {
      const data = readFileSync(resolve(dirname(path), font)).toString('base64');

      return `url(data:font/woff2;base64,${data})`;
    });
  }
}

const assets = new PromoAssets(ROOT).load();
const styles = new Styles().read();
const browser = await chromium.launch();
const page = await browser.newPage();

await page.addInitScript((value) => { window.ASSETS = value; }, assets);
await page.goto(pathToFileURL(join(PROMO, 'index.html')).href);
mkdirSync(join(HERE, 'mocks'), { recursive: true });

for (const scene of SCENES) {
  const stage = await page.evaluate((id) => THEMES.find((theme) => theme.id === id).stage(ASSETS), scene.theme);
  const html = `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>${styles}</style>
<style>${FRAME_CSS}${scene.css}</style>
</head>
<body>
${stage}
<script>
${scene.script ? `addEventListener('load', () => {\n${FRAME_SCRIPT}\n${scene.script}\n});` : ''}
</script>
</body>
</html>
`;

  writeFileSync(join(HERE, scene.file), html);
  console.log(`wrote ${scene.file}`);
}

await browser.close();
