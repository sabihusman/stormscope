# Decisions

The choices that shaped StormScope, newest first, each with its reason. `BUILD_LOG.md` has the web app's full history; this file is the short version someone needs before changing either app.

## 2026-12-29 — TestFlight build 3

- **Version 1.0 (build 3) is on App Store Connect**: My day, its widget and plan notifications, and the buttons coloured by the weather. It was made from 0a81a79 (`main` at c4b2bef has the same files) and stops working on 2027-03-29. The internal group gets it by itself.
- **The web app was not promoted with it**: its forecast fixes are on `main` but not on the live site.

## 2026-12-29 — My day (iPhone)

- **The app opens on the person's day, not on a place.** Plans come from the phone's calendar or are typed. Each is checked where it is, with the drive or walk to it, and each moment says one thing to do. My day replaces the Now tab; what Now showed is the forecast page behind "7 days".
- **It never says safe or clear.** The best it says is what the forecast shows. What could not be read is named ("Not checked: …"), and so is what is still being read ("Still checking …"). Road sensors are used only for a drive about to start.
- **Moving a plan always takes a tap and a confirmation, and can be undone.** Only one's own event, with no guests, on a calendar that can be written to, and one occurrence of a series only. Everything else opens in Apple's own event editor.
- **A move is put forward only where it is the person's to make**: typed plans, outdoor events and events with no place, within four hours, and never into the hours of an official alert. Moving the calendar's entry does not move a dentist.
- **One occurrence of a repeating event gets a new identifier when it is moved.** `CalendarStore.move` returns it. Undo failed without it, and the person's corrections were lost.
- **"Find a time" looks up to six days ahead** when the day has no good stretch, and says why today has none. A walk is offered down to a feels-like of -7 °C: "too cold" at freezing would say no all winter.
- **What leaves the phone**: positions rounded to about a kilometre to the weather services, start and end points to the routing service, and the address of an event with no position of its own to Apple's lookup. Titles, guests and notes stay.
- **The scene is a Metal shader kept as a Swift string and compiled when it is first shown**, because Xcode's Metal toolchain is a separate download the project does not need otherwise. A plain sky shows until it is ready. It is drawn from the forecast and the sun's height, at 30 frames a second, 60 while it moves fast and 24 in Low Power Mode; it is a still picture with Reduce Motion, and it stops when it is off the screen.
- **The buttons take their colour from the weather in the picture** (`SkyTone`): gold for a clear day, slate for cloud, silver for fog, teal for rain, ice blue for snow or ice, purple for a storm, indigo for the night, plain grey without a forecast. Red stays for weather in the way of a plan. The colour is never the only sign: the words say it too. For right now the picture uses the current reading, as the line above it does.
- **The widget is given its lines by the app** through the App Group and reads no calendar itself. After three hours without a new forecast it stops showing the advice and asks to be opened; the plan and when to leave stay. A change of plans reaches it at once, without advice, while their weather is still being read: it said "Nothing more planned" after a plan was added and the app left within seconds.
- **Plan notifications are off until asked for**: plans in the next 18 hours, between 7 AM and 9 PM, once each and once more if the weather turns severe. Something already seen in the app is not announced. They come from the same background refresh as the alerts, so they can be late.

## 2026-12-29 — Missing values and the hour rain belongs to (both apps)

- **A missing value is "No forecast", never "Fair".** `Journey.classify` treated a forecast without a rain amount as dry. It now returns the condition `unknown` ("No forecast", shown as a caution) whenever the rain amount is missing and nothing worse is known. The trip headline says how much of the drive has no forecast, and a departure with a gap is never recommended as the better one.
- **Rain belongs to the hour before its time.** Open-Meteo's precipitation, chance, gusts and wet weather codes describe the hour (or 15 minutes) that ends at the time given; temperature, cloud and wind are for that instant. Both apps showed rain an hour late. Hour *i* now takes those values from row *i + 1*, so requests ask for one more hour (49 for the place, one more for the grid).
- Fifteen-minute data is used only where it has a rain amount; otherwise the hourly value is used.
- Web checks that could not settle this here: `blocks` and `nowmap` fail the same way on unchanged `main` on this Mac (the headless map never draws), so the shifted map grid is covered by the package tests, not by a picture.

## 2026-12-25 — Both temperatures, on the web

- **The same choice as on the iPhone**: a main scale and "Show both °F and °C", off by default, in More → Settings. `src/lib/temps.ts` writes every temperature; it and the iPhone's `TempStyle` are one rule, checked against the same values (`temps-check.mjs`): change both together.
- **The °C / °F chip on Now still changes every unit with one tap**, until someone picks the main temperature apart from the units (°C with miles). Then it changes the temperature only, so a tap there and back never loses the miles. Picking units again joins the two.
- **On the web the first figure of a pair keeps its letter** ("70 °F to 79 °F", then "21° to 26 °C" under it), as it had before.

## 2026-12-25 — TestFlight build 2

- **Version 1.0 (build 2) is on App Store Connect**, the same day as build 1, so that friends start with both temperatures. It is `main` at 1ee0399 with the build number raised, and stops working on 2027-03-25.
- **Friends are to be invited to build 2**, not build 1: outside testers need Apple's review, and one review is enough.

## 2026-12-25 — Both temperatures, on the iPhone

- **One main temperature, the other smaller beside it.** Settings has a main scale (°F or °C) and a switch, "Show both °F and °C", off by default. The second figure always carries its letter; the main one keeps its place and size.
- **The main scale is its own choice**, so °C can go with miles. Changing Units still sets it, so one tap is enough for most people.
- **`TempStyle` (`StormScopeKit/Logic/Temperature.swift`) writes every temperature**, in the app and the widget; `Units` no longer does. Each scale rounds on its own from the stored °C, so "68° to 69° (20 °C)" is right.
- **The chart's axis shows the main scale only**; the line above the chart gives both.

## 2026-12-25 — First TestFlight build

- **Version 1.0 (build 1) is on App Store Connect**, uploaded from `main` at 7d77861 on the owner's word. It stops working on 2027-03-25, 90 days later.
- **The membership is active.** Xcode shows the team as "Developer Team" with the role "Admin", not the "Account Holder" we expected; exporting and uploading both work with it.
- **MapLibre's crash symbols are not uploaded**: the pinned package ships none, and Apple only warns about it. A crash inside MapLibre will show addresses instead of function names; crashes in the app's own code are not affected.

## 2026-12-24 — "None" has to hold, on the iPhone too

- **An earlier "no alerts" stops counting** once a later check fails, once it is older than two checks (6 minutes), or when it was saved on an earlier run. The line then says the alerts could not be checked, or are being checked, and the "No active NWS alerts" row loses its green tick. `NowLogic.known` and the web's `src/lib/alertsKnown.ts` are now the same rule: change both together.
- **Coming back to the app checks the alerts again** if they are more than 3 minutes old, so "Checking official alerts…" is true when it is said.

## 2026-12-24 — The same trust rule on the web

- **"All clear for now." needs a good alert check**, as on the iPhone and in the same words. The web app also stops counting "none" once the last check failed, the connection is gone, or the answer is older than two refreshes (6 minutes). Alerts already found stay on screen whatever happens to later checks. The rule is `src/lib/alertsKnown.ts`.
- **Alert answers are never kept for offline use.** The offline worker's cache could return one up to a day old, which the app then showed as "checked just now". Offline, the app now says alerts are unavailable, on Now and in Trip. Both the worker (`vite.config.ts`) and the first-visit copy (`src/lib/fetch.ts`) leave them out.
- **One place's alerts are never shown for another**: a change of place starts from "not checked".

## 2026-12-23 — Alerts the app can be trusted on (iPhone)

- **"All clear for now." is said only when the alerts were checked.** With the check failed, still running, or impossible (a place outside the US), the line says "No rain expected" and why the alerts are not known. Rain is still reported either way; it claims nothing about alerts.
- **A warning found while the app is open is shown**, with its banner and sound. iOS delivers a notification silently when its app is in front unless the app says otherwise, and the alert was then remembered as already notified.

## 2026-12-23 — Getting the iPhone app ready for TestFlight

- **Bundle id is `com.sabihusman.StormScope`** (it was `app.stormscope.ios`). The owner's apps all use `com.sabihusman.<AppName>`. The widget (`.widget`) and the App Group (`group.` in front) follow it. Changed before any release, because a bundle id cannot change once an app is on App Store Connect; a phone treats the renamed app as a new one.
- **`ITSAppUsesNonExemptEncryption` is NO.** The app's only encryption is HTTPS through the system, which is exempt, so uploads do not stop to ask.
- **Privacy manifests** (`PrivacyInfo.xcprivacy`) in the app and the widget declare the one required-reason API used: `UserDefaults`, for the app's own settings (CA92.1) and for what the app and its widget share through the App Group (1C8F.1). No tracking and no collected data: coordinates go to the weather services only to answer the request in hand.
- **Settings says what is sent where.** The air-quality layers ask the app's own small service for monitor readings around the place, so the text no longer says nothing is sent to a StormScope server.
- **No SwiftData.** The app keeps a place, a few settings and cached forecasts, all replaceable; there is nothing relational to model. `UserDefaults` and files in Caches do the job, and the widget reads the same values through the App Group.
- **The Vercel build is skipped for commits that touch only `ios/`** (`ignoreCommand` in `vercel.json`), so iPhone work does not queue web previews.
- **Version 1.0, build 1**, set once in `ios/project.yml` (`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`) and read by both the app and the widget, which must agree. The build number goes up with every upload.
- **A Release archive builds and signs** with the new ids (checked 2026-12-23 with the free team, which signs it for development). Exporting it for App Store Connect is the step that needs the paid membership.
- **The upload waits for the owner's word** that the Apple Developer Program membership is active. Until then the team is a free Personal Team: installs on the owner's phone last 7 days.

## 2026-12-23 — Trip alerts and map layers (iPhone)

- **An alert says where on the route it applies**: the towns at its two ends, the road, the times. The route keeps Valhalla's road names for this; the backup router gives none, so rows then show towns only.
- **Storm outlooks are one line under the drive**, with only the highest level of each kind. SPC's areas are nested, so listing each produced five rows for one trip. An outlook is a forecast, not an alert, and does not count as one.
- **An alert whose area only partly loaded is "not checked"**, never "no alert".
- **Map layers are grouped by what they are**: "Happening now", "Forecast · one at a time", "Measured near <place>". One Air quality switch turns on the monitors and their discs together. A key for the layer on top stays on the map.

## 2026-12-23 — Wind (both apps)

- **Wind is a light drift**: a few short, faint streaks moving at a steady speed on screen (16 to 72 points a second by wind speed), the same at every zoom, with the wind for the place in words beside the playback control. The iPhone's lattice of arrows hid the radar; the web's streaks moved by real distance and filled the screen at street zoom.

## 2026-12-21 — Trip, answer first (iPhone, then web)

- **Trip opens with one sentence about the drive**, then a few stretches of one kind of weather each, then the alerts, the route and "How this was checked". Short breaks in bad weather fold into it, but only into weather at least as bad, so nothing worse is ever hidden.
- **"Compare times"** shows the same drive at other departure times from one hourly request. The trip itself uses 15-minute data where it exists, so the two can differ slightly.
- **Weather and alerts loaded for another departure are never shown as the answer.** The screen says it is checking until the new forecast lands.

## 2026-12-21 — Widget and on-phone alerts, not push

- **Alerts come from the phone**: a background refresh task and the widget's refreshes check NWS and post local notifications. Server push (APNs) needs a paid developer membership, which the owner did not have. It can be added once the membership is active; the web app's push service already stores only NWS zone codes.

## 2026-12-20 — A native iPhone app

- **A SwiftUI rewrite, not a wrapper around the web app**, for native feel and for the widget and notifications. It lives in `ios/` beside the web app.
- **MapLibre Native, not MapKit**: the same basemap style, raster radar and satellite frames as the web map. Pinned at 6.31.0, which has shaded relief but no 3D terrain mesh.
- **Logic in a Swift package** (`StormScopeKit`) so it is tested without a simulator, against the web app's own results.
- **The signing team id stays out of git** (`ios/Config/Local.xcconfig`).

## Web deployment

- **Production is promoted by hand** (see `ROLLBACK.md`), only after the checks are green. Merging to `main` does not deploy.
