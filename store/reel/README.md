# Product reel

A 54 second video of FlyyLink: the website, then texts, calls, files and mirroring on a computer, a fast montage and the end card. It is cut on a 120 BPM grid with an original score by [reelly](https://www.npmjs.com/package/reelly), from `storyboard.json`.

The app screens are mock pages built from the promo scenes in `../promo/page` (`scenes.mjs` adds what moves on each one). The website is filmed from its static build.

To make it, with ffmpeg and Python 3 installed:

```sh
cd web && npm ci && npx next build && cd ..
cd store/android && npm install && npm run reel:mocks && cd ../reel
npx -y reelly@0.3.0 doctor
npx -y reelly@0.3.0 capture .
npx -y reelly@0.3.0 titles .
npx -y reelly@0.3.0 score .
npx -y reelly@0.3.0 compose .
```

That writes `reel.mp4` and `poster.jpg` here. `npx -y reelly@0.3.0 review .` checks the frames and writes `review/report.md`.
