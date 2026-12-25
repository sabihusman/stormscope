# StormScope

A conditions-first weather app in two forms that share one set of rules:

- **Web** (`src/`, `api/`, `public/`): React 19, MapLibre GL, Vite, TypeScript; an installable PWA with a Lite and a Full mode.
- **iPhone** (`ios/`): a native SwiftUI app (iOS 18+), with a Home and Lock Screen widget.

`README.md` describes the web app in detail, `BUILD_LOG.md` is its history, and `DECISIONS.md` records the choices that shaped both apps. Add to `DECISIONS.md` when you make a choice someone would otherwise have to rediscover.

## Rules for every change

- Every value shown is real, names its source and says how old it is. There is no mock or demo data.
- A source that failed, or was never asked, must never read as an all-clear. Say what could not be checked.
- Tests never call a real server. The web check scripts run with `--mock`; the iOS package tests are offline. The iOS live tests run only when someone sets `STORMSCOPE_LIVE=1` on purpose.
- The owner's signing team id lives only in `ios/Config/Local.xcconfig`, which git ignores. Never commit it.
- Do not change the timings or the animation maths in `ios/StormScope/Theme/EclipseSwitch.swift`.
- Commit and push only when the owner asks. Open a pull request only when asked, and never turn on auto-merge.
- SonarCloud findings get fixed, except: `EclipseSwitch.swift`, hardcoded public API URLs (S1075), and the two empty marker classes in `ios/StormScope/Map/WeatherMapView.swift`.

## Web

```bash
npm ci
npm run dev        # http://localhost:5173
npm run build      # type-check, then the production build in dist/
npm run lint
```

- State is in `src/state/store.ts`; almost all fetching is in `src/state/DataController.tsx`.
- Check scripts are Playwright programs in `scripts/`. Run one against a build: `node scripts/<name>-check.mjs http://localhost:4173/ <out-dir> --mock` (serve `dist/` with `npx vite preview --port 4173 --strictPort`). They need Playwright's browser: `npx playwright install chromium`.
- On some machines about twenty scripts fail on unchanged `main`, where they wait for the map to draw in the headless browser or hit load-time ceilings. Compare a failure with a build of `main` before blaming a change.
- Several scripts click the button named "Close" (the place picker's). Do not give another button a name that starts with "Close".
- **Deploying:** production (https://stormscope-two.vercel.app) is promoted by hand with the Vercel CLI; `ROLLBACK.md` records each promotion. Merging to `main` does not update the live site. To see what is live: `curl -s https://stormscope-two.vercel.app/ | grep -o 'assets/index-[A-Za-z0-9_-]*\.js'`.
- `vercel.json` has an `ignoreCommand` that skips the Vercel build when a commit changes nothing outside `ios/`.

## iPhone

```
ios/
  project.yml          XcodeGen: generates StormScope.xcodeproj (run `xcodegen generate -q` after changing it or adding files)
  Config/              Signing.xcconfig (committed) and Local.xcconfig (git-ignored: the team id)
  StormScope/          the app: App/, Screens/, Map/, Trip/, More/, Theme/, Shared/, Resources/
  StormScopeWidget/    the WidgetKit extension
  StormScopeKit/       a Swift package: API clients, models and all the logic, with its tests
```

```bash
cd ios/StormScopeKit && swift test                      # offline tests
cd ios && xcodebuild -project StormScope.xcodeproj -scheme StormScope \
  -destination 'platform=iOS Simulator,name=iPhone Air' build
```

- Logic ported from the web app lives in `StormScopeKit` and is tested against the web app's own inputs and results, so both apps agree. Port the logic and its wording, then test the port.
- Bundle id `com.sabihusman.StormScope`; the widget is `.widget` under it and the App Group is `group.` in front of it. All three follow `APP_BUNDLE_ID` in `ios/Config/Signing.xcconfig`.
- Settings, the place and cached forecasts are kept in `UserDefaults` and files in Caches; there is no database (see `DECISIONS.md`).
- Alerts on the phone are local notifications from a background refresh and from widget refreshes. There is no push server yet.
- The map is MapLibre Native, pinned at 6.31.0.
- Other sessions on the same Mac share the simulators: pick one that no other session is using.
- **TestFlight:** the app carries what an upload needs (the encryption declaration and the privacy manifests). The upload itself waits until the owner says their Apple Developer Program membership is active. Before uploading, check in Xcode › Settings › Accounts that the team's role is "Account Holder", not "Personal Team". An export that fails with "Team does not have permission to create iOS App Store provisioning profiles" means the membership is not active yet: do not change signing settings, bundle ids or teams to get round it.
