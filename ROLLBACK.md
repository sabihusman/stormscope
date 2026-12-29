# Rollback target

Recorded 2026-12-29, when the web app on `main` at 942b894 (two forecast fixes, a7d2d6e: a missing forecast never reads as fair, and rain is shown in the right hour) was made live on the owner's word.

| | Deployment |
|---|---|
| Rollback target (live until then) | `dpl_A8wvFdSKGbyvobfRur2hhPCKxcvx` |
| URL | https://stormscope-wc4egl3x8-sabihusman-4178s-projects.vercel.app |
| Bundle | `index-D_5ErMOx.js` (commit 299d2ef, promoted on 2026-12-25) |
| Promoted over it | production build `dpl_3GNS3chsmqZyLfHPs1qrEmbgZxa1` (stormscope-o5e810rhy) of preview `dpl_AgdrieAACCuEvYiXXLdMYW3XgnvP` (stormscope-qu2e00xif), bundle `index-BWjPYVyx.js` |

One-line rollback (needs `vercel login` first):

```bash
npx vercel rollback dpl_A8wvFdSKGbyvobfRur2hhPCKxcvx --yes --scope sabihusman-4178s-projects
```

Verify after rolling back:

```bash
curl -s https://stormscope-two.vercel.app/ | grep -o 'assets/index-[A-Za-z0-9_-]*\.js'
```

Expected output: `assets/index-D_5ErMOx.js`.

Checked before promoting, on a local build whose files are the same as the preview's: `temps` 17/17, `allclear` 10/10, `firstrun` 32/32, `pwa` 8/8, `alerts` 17/17, `freshness` 14/14, `summary` 3/3, `units` 12/12, `departure` 15/15, `trip` 14/14, `flows` 25/25. `allclear`, `departure` and `flows` had failed while the Mac was overloaded (load averages from 35 to several hundred) and passed when rerun; with the load near 5, `allclear` and `flows` passed the first time.

## Evening of 2026-12-25

Recorded 2026-12-25 (evening), when `main` at 299d2ef (PR #39: both °F and °C) was made live on the owner's word.

| | Deployment |
|---|---|
| Rollback target (live until then) | `dpl_2yFAUf44NDwgYHAYWEf5YCFBpUW6` |
| URL | https://stormscope-6tyta45fb-sabihusman-4178s-projects.vercel.app |
| Bundle | `index-BQj21I2K.js` (commit 8cd1543, promoted late on 2026-12-24) |
| Promoted over it | production build `dpl_A8wvFdSKGbyvobfRur2hhPCKxcvx` (stormscope-wc4egl3x8) of preview `dpl_Emo6CW3boydGeyAbETda1jsEKYxJ` (stormscope-k3dc4fm3z), bundle `index-D_5ErMOx.js` |

One-line rollback (needs `vercel login` first):

```bash
npx vercel rollback dpl_2yFAUf44NDwgYHAYWEf5YCFBpUW6 --yes --scope sabihusman-4178s-projects
```

Verify after rolling back:

```bash
curl -s https://stormscope-two.vercel.app/ | grep -o 'assets/index-[A-Za-z0-9_-]*\.js'
```

Expected output: `assets/index-BQj21I2K.js`.

Checked before promoting, on a local build with the preview's bundle name: `temps` 17/17, `allclear` 10/10, `firstrun` 32/32, `pwa` 8/8, `alerts` 17/17, `freshness` 14/14, `summary` 3/3, `units` 12/12, `departure` 15/15, `trip` 14/14, `flows` 25/25.

## Late evening of 2026-12-24

Recorded 2026-12-24 (late evening), when `main` at 8cd1543 (PR #33: "All clear" only when the alerts were really checked) was made live on the owner's word.

| | Deployment |
|---|---|
| Rollback target (live until then) | `dpl_2nDDExjnnkukPe7yB8XWi8Fi4BPV` |
| URL | https://stormscope-1falcv3oc-sabihusman-4178s-projects.vercel.app |
| Bundle | `index-CpWyrC7w.js` (commit 9951007, promoted earlier on 2026-12-24). It still says "All clear" when the alert check failed. |
| Promoted over it | production build `dpl_2yFAUf44NDwgYHAYWEf5YCFBpUW6` (stormscope-6tyta45fb) of preview `dpl_EUzxJq6afVK2QbxoypuooSGEZgL2` (stormscope-23rk1h6iz), bundle `index-BQj21I2K.js` |

One-line rollback (needs `vercel login` first):

```bash
npx vercel rollback dpl_2nDDExjnnkukPe7yB8XWi8Fi4BPV --yes --scope sabihusman-4178s-projects
```

Verify after rolling back:

```bash
curl -s https://stormscope-two.vercel.app/ | grep -o 'assets/index-[A-Za-z0-9_-]*\.js'
```

Expected output: `assets/index-CpWyrC7w.js`.

Checked before promoting, on a local build with the preview's bundle name: `allclear` 10/10, `firstrun` 32/32, `pwa` 8/8, `alerts` 17/17, `freshness` 14/14, `summary` 3/3, `units` 12/12, `departure` 15/15 (after its Escape check was made to wait for the dialog), `trip` 14/14, `flows` 25/25.

## Earlier on 2026-12-24

Recorded 2026-12-24, when `main` at 9951007 (bundle `index-CpWyrC7w.js`: everything merged since October 31, up to PR #32 and PR #29) was made live on the owner's word.

| | Deployment |
|---|---|
| Rollback target (live until then) | `dpl_6vtcLbpfazXkmFHSTgyEXS2pU4NJ` |
| URL | https://stormscope-7xxkzpiq0-sabihusman-4178s-projects.vercel.app |
| Bundle | `index-DjJbrY6r.js` (commit 3d2c056, promoted 2026-10-31) |
| Promoted over it (2026-12-24) | production build `dpl_2nDDExjnnkukPe7yB8XWi8Fi4BPV` (stormscope-1falcv3oc) of preview `dpl_7G2S9HjidzZLziq8HkJaEeakBBa6` (stormscope-jdxh15iec), bundle `index-CpWyrC7w.js` |

One-line rollback (points stormscope-two.vercel.app back at the October 31 build; needs `vercel login` first):

```bash
npx vercel rollback dpl_6vtcLbpfazXkmFHSTgyEXS2pU4NJ --yes --scope sabihusman-4178s-projects
```

Verify after rolling back:

```bash
curl -s https://stormscope-two.vercel.app/ | grep -o 'assets/index-[A-Za-z0-9_-]*\.js'
```

Expected output: `assets/index-DjJbrY6r.js`.

How it was deployed: a clean export of `main` without `ios/`, linked to the `stormscope` project, then `vercel deploy` for the preview and `vercel promote` for production. The preview's bundle had the same name as the local build, so the check scripts were run against the local one: `pwa` 8/8, `firstrun` 32/32, `alerts` 17/17, `freshness` 14/14, `units` 12/12, `flows` 25/25. About twenty other scripts fail on the development Mac, on this build and on older ones alike, mostly where they wait for the map to draw.

## Earlier: 2026-10-31

Recorded 2026-10-31, before promoting preview d383nfb6j (bundle `index-DjJbrY6r.js`, commit 3d2c056: audit round 2, the re-audit fixes, redesign prompts 1–12, the mockup polish A and desktop layout B, the playback horizon fix and the rain summary fix) to production, on the user's explicit word.

| | Deployment |
|---|---|
| Rollback target (current production) | `dpl_6sQJK4VFb1uHpYgSXzGtKd85ML6H` |
| URL | https://stormscope-qdnv9ijn6-sabihusman-4178s-projects.vercel.app |
| Bundle | `index-BdpcQM6R.js` (commit baa17b5, promoted 2026-10-19 06:09 UTC) |
| Promoted over it (2026-10-31) | production build `dpl_6vtcLbpfazXkmFHSTgyEXS2pU4NJ` (stormscope-7xxkzpiq0) of preview `dpl_5TDdcrbkgibYk9huacqVn9fSi46j` (stormscope-d383nfb6j), bundle `index-DjJbrY6r.js` — its last mocked dry run was red on timing checks only (42/43 suites; the Now-map redraw check and a throttled walkthrough), stated to the user before the go-ahead |

One-line rollback (points the production alias stormscope-two.vercel.app back at BdpcQM6R):

```bash
MSYS_NO_PATHCONV=1 NODE_OPTIONS=--use-system-ca vercel rollback dpl_6sQJK4VFb1uHpYgSXzGtKd85ML6H --yes
```

Verify after rolling back:

```bash
curl -s https://stormscope-two.vercel.app/ | grep -o 'assets/index-[A-Za-z0-9_-]*\.js'
```

Expected output: `assets/index-BdpcQM6R.js`.

Older targets: `dpl_8EHnQnEkpLossbE6Dg6qgJQiTz5e` (stormscope-g80xgd0ca, bundle g3zzlN7J, 2026-10-18 19:58 UTC); `dpl_2Xz3uB1tyqsTNcGC1XYTvrGyTA2Q` (stormscope-or160hty9, bundle 5t87xqC4, 2026-10-18 06:38 UTC); `dpl_EMspJRJQUDRgcttK5pVbb5QwxxdD` (stormscope-ctx32h446, bundle Lx2BNpwE, the Oct 17 dashboard redeploy); `dpl_G572sG4NTXhyRwGev96gr5aWwxmr` (stormscope-79kjt7706, bundle Lx2BNpwE, promoted 2026-10-17 19:21 UTC); `dpl_3q7czgd88z2Be7g77mDWJj36u5dg` (stormscope-24k84utfa, bundle CVzWpx2B, 2026-10-10); `dpl_46XGr4Tbtzpzou6MDJZ1XatVySqB` (stormscope-ab2udsek5, bundle DyDvRSBo, 2026-10-09); `dpl_8idjCSZ89DbsaF8RUnq8UbQDaYX4` (stormscope-3o42yesqx, bundle DT2bjBmp, 2026-10-05); `dpl_BD1Wwak4xAv22cVSBHDUUtziVVHa` (stormscope-j4cfe6ksb, bundle CZGMyuEV, 2026-10-01).
