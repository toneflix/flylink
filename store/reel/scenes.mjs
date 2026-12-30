/**
 * The reel's mock screens: promo scenes from ../promo/page drawn full screen, each with a little script
 * so the windows on them respond while the reel films them.
 */
export class Scene {
  constructor({ id, theme, css = '', script = '' }) {
    this.id = id;
    this.theme = theme;
    this.css = css;
    this.script = script;
  }

  get file() {
    return `mocks/${this.id}.html`;
  }
}

/** Slides an element up into view after `delay` milliseconds. */
export const FRAME_SCRIPT = `
  function arrive(el, delay) {
    el.classList.add('waiting');
    setTimeout(() => el.classList.replace('waiting', 'arrived'), delay);
  }
`;

export const SCENES = [
  new Scene({
    id: 'texts',
    theme: 'texts',
    css: `
      #reply { flex: 1; border: 0; outline: 0; background: none; font: inherit; color: #1c1c1e; }
      #reply::placeholder { color: #8a8a8e; }
      .bubble.new { animation: rise 0.35s ease-out; }
      .stage > .pop { left: 520px !important; top: -20px !important; }`,
    script: `
      const input = Object.assign(document.createElement('input'), { id: 'reply', placeholder: 'Write a message' });
      const bubbles = document.querySelector('.bubbles');

      document.querySelector('.compose span').replaceWith(input);
      document.querySelector('.compose .send').id = 'send';
      arrive(document.querySelector('.stage .pop'), 1600);

      function send() {
        const bubble = Object.assign(document.createElement('div'), { className: 'bubble out new', textContent: input.value });

        bubbles.append(bubble);
        input.value = '';
      }

      input.addEventListener('keydown', (e) => e.key === 'Enter' && send());
      document.querySelector('#send').addEventListener('click', send);`,
  }),
  new Scene({
    id: 'calls',
    theme: 'calls',
    script: `
      const call = document.querySelector('.call');
      const answer = call.querySelector('.answer');

      answer.id = 'answer';
      arrive(call.closest('.at'), 1400);

      answer.addEventListener('click', () => {
        const status = call.querySelector('.who .text');
        const started = Date.now();

        answer.remove();
        setInterval(() => { status.textContent = 'On call · 0:' + String(Math.floor((Date.now() - started) / 1000)).padStart(2, '0'); }, 200);
        status.textContent = 'On call · 0:00';
      });`,
  }),
  new Scene({
    id: 'files',
    theme: 'files',
    script: `
      const bars = [...document.querySelectorAll('[style*="width:64%"], [style*="width: 64%"]')];
      const labels = [...document.querySelectorAll('*')].filter((el) => !el.children.length && el.textContent.trim() === '64%');
      const percent = document.querySelector('.transfers .percent');
      const detail = percent.closest('.row').querySelector('.detail');
      let progress = 12;

      const tick = setInterval(() => {
        progress = Math.min(100, progress + 2);
        bars.forEach((bar) => { bar.style.width = progress + '%'; });
        labels.forEach((label) => { label.textContent = progress + '%'; });
        detail.textContent = Math.round(progress * 12 / 100) + ' of 12 · 41 MB/s';

        if (progress === 100) {
          clearInterval(tick);
          detail.textContent = 'Saved to Downloads';
        }
      }, 90);

      bars.forEach((bar) => { bar.style.width = progress + '%'; });`,
  }),
  new Scene({ id: 'mirror', theme: 'mirror', css: '.mirror .cursor { display: none; }' }),
  new Scene({ id: 'tv', theme: 'tv' }),
  new Scene({ id: 'private', theme: 'private' }),
  new Scene({ id: 'iphone-pc', theme: 'iphone-pc' }),
  new Scene({ id: 'plans', theme: 'plans' }),
  new Scene({ id: 'get', theme: 'get' }),
  new Scene({ id: 'hero', theme: 'hero' }),
  new Scene({ id: 'intro', theme: 'intro' }),
];

/** The page every scene shares: the promo background with the stage scaled up and centred. */
export const FRAME_CSS = `
  html, body { margin: 0; width: 1920px; height: 1080px; overflow: hidden; }
  body {
    background:
      radial-gradient(60% 50% at 50% 85%, rgba(0, 175, 255, 0.22), transparent 70%),
      radial-gradient(40% 40% at 100% 0%, rgba(246, 193, 1, 0.14), transparent 70%),
      var(--night);
  }
  .stage { transform: translate(235px, 50px) scale(1.45); }
  .waiting { opacity: 0; translate: 0 40px; }
  .arrived { animation: rise 0.45s cubic-bezier(0.2, 0.8, 0.2, 1); }
  @keyframes rise { from { opacity: 0; translate: 0 40px; } to { opacity: 1; translate: 0 0; } }
`;
