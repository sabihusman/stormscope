// The map library with its one-time setup (the worker; its stylesheet is loaded with the app's, in main.tsx), for Full's map and Lite's small one. Nothing the
// app loads at start imports this file: both maps reach it through import(), so the library (about 1 MB) and its
// worker download only when a map is about to be shown.
import * as maplibregl from 'maplibre-gl'
// MapLibre 6 resolves its worker relative to import.meta.url, which breaks once
// Vite pre-bundles/chunks the library. Hand it a Vite-bundled worker URL instead.
import maplibreWorkerUrl from 'maplibre-gl/dist/maplibre-gl-worker.mjs?worker&url'

maplibregl.setWorkerUrl(maplibreWorkerUrl)

export { maplibregl }
