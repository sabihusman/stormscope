import * as maplibregl from 'maplibre-gl'
import type { Map as MlMap, MapMouseEvent } from 'maplibre-gl'
import 'maplibre-gl/dist/maplibre-gl.css'
// MapLibre 6 resolves its worker relative to import.meta.url, which breaks once
// Vite pre-bundles/chunks the library. Hand it a Vite-bundled worker URL instead.
import maplibreWorkerUrl from 'maplibre-gl/dist/maplibre-gl-worker.mjs?worker&url'

maplibregl.setWorkerUrl(maplibreWorkerUrl)
import { createContext, useContext, useEffect, useRef, useState, type ReactNode } from 'react'
import { store, useApp } from '../state/store'
import { useReducedMotion } from '../hooks/useMisc'
import { haversine } from '../lib/geo'
import { blockKey, blocksForView, levelForZoom, MIN_BLOCK_ZOOM } from '../lib/blocks'

/** Pan further than this from the current data window (at a regional zoom or closer) and the data follows. */
const FOLLOW_DISTANCE_M = 25_000
const FOLLOW_MIN_ZOOM = 6.5

export const BASEMAP_STYLE = 'https://tiles.openfreemap.org/styles/positron'
export const TERRAIN_TILES = 'https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png'

const MapCtx = createContext<MlMap | null>(null)
/** The MapLibre instance, or null until the style has loaded. */
export const useMap = () => useContext(MapCtx)

/**
 * Layer order, bottom to top: basemap → weather overlays (radar, satellite, rain, flood, smoke, wind) → OVERLAY_TOP
 * (an invisible anchor) → point markers (gauges, station, monitors, the trip route) → basemap labels. Overlays are
 * added below the anchor and markers below the labels, so a re-added radar frame never covers a marker, and no
 * marker or line covers a town name (Nov 6 audit: "Co●ax", the route through the city label).
 */
export const OVERLAY_TOP = 'overlay-top'
/** Where a weather overlay goes: below the anchor (below every marker and label). */
export function firstSymbolLayer(map: MlMap): string | undefined {
  return map.getLayer(OVERLAY_TOP) ? OVERLAY_TOP : labelLayer(map)
}
const PLACE_CLEAR = 'place-clear'
/**
 * Keep the basemap's labels out from under the place marker and its name: an invisible box at the place, on top of
 * the style, that MapLibre's label placement treats as taken (150 x 48 px, from 14 px above the point to 34 px below).
 * A town's own label sits exactly on its marker otherwise ("Joh●ton").
 */
function clearLabelsUnder(map: MlMap, at: { lng: number; lat: number }) {
  const data: GeoJSON.Feature = { type: 'Feature', geometry: { type: 'Point', coordinates: [at.lng, at.lat] }, properties: {} }
  const src = map.getSource(PLACE_CLEAR) as maplibregl.GeoJSONSource | undefined
  if (src) return src.setData(data)
  const w = 150
  const h = 48
  if (!map.hasImage(PLACE_CLEAR)) map.addImage(PLACE_CLEAR, { width: w, height: h, data: new Uint8Array(w * h * 4) }, { pixelRatio: 1 })
  map.addSource(PLACE_CLEAR, { type: 'geojson', data })
  map.addLayer({
    id: PLACE_CLEAR,
    type: 'symbol',
    source: PLACE_CLEAR,
    layout: { 'icon-image': PLACE_CLEAR, 'icon-anchor': 'top', 'icon-offset': [0, -14], 'icon-allow-overlap': true, 'icon-ignore-placement': false },
  })
}

/** Where a point marker or line goes: just below the basemap's labels (above every overlay). */
export function labelLayer(map: MlMap): string | undefined {
  return map.getStyle().layers.find((l) => l.type === 'symbol')?.id
}

/** The (i) control under the zoom column: toggles the credits panel (MapLibre places it, so it never overlaps the other controls). */
class CreditsControl {
  private el: HTMLElement | null = null
  onAdd() {
    const el = document.createElement('div')
    el.className = 'maplibregl-ctrl maplibregl-ctrl-group map-credits'
    const btn = document.createElement('button')
    btn.type = 'button'
    btn.className = 'map-credits-btn'
    btn.setAttribute('aria-label', 'Map credits')
    btn.title = 'Map credits'
    btn.textContent = 'i'
    btn.addEventListener('click', () => store.set((s) => ({ creditsOpen: !s.creditsOpen })))
    el.appendChild(btn)
    this.el = el
    return el
  }
  onRemove() {
    this.el?.remove()
    this.el = null
  }
}

/** Plain code-unit order (what a bare .sort() did), so block keys keep the same order and fetch sequence. */
function byCodeUnit(a: string, b: string): number {
  if (a < b) return -1
  return a > b ? 1 : 0
}

export function MapView({ children }: { children: ReactNode }) {
  const container = useRef<HTMLDivElement>(null)
  const scaleRef = useRef<maplibregl.ScaleControl | null>(null)
  const units = useApp((s) => s.units)
  const [map, setMap] = useState<MlMap | null>(null)
  const is3D = useApp((s) => s.is3D)
  const place = useApp((s) => s.place)
  const placeLabel = useApp((s) => s.placeLabel)
  const recenterNonce = useApp((s) => s.recenterNonce)
  const reducedMotion = useReducedMotion()
  const placeMarker = useRef<maplibregl.Marker | null>(null)

  useEffect(() => {
    if (!container.current) return
    const m = new maplibregl.Map({
      container: container.current,
      // (A pixelRatio cap of 2 was measured Oct 6 on the laptop GPU: no frame-time change at DPR 3
      // emulation, so it is not applied; re-test on a real phone GPU before adding it.)
      style: BASEMAP_STYLE,
      center: [-98, 39],
      zoom: 3,
      minZoom: 2,
      maxZoom: 15,
      maxPitch: 70,
      // The credits live behind a small (i) control (below the zoom column) and on the More tab, not in a banner.
      attributionControl: false,
      pitchWithRotate: true,
      touchPitch: true,
      fadeDuration: 0,
      // Radar / satellite frames carry their time in the URL, so a tile never changes: no expiry refetch
      // (it caused re-requests mid-playback). Each frame source keeps up to 20 off-screen tiles, so the
      // imagery stack is bounded at ≈ frames × (tiles in view + 20) × 256 KB — ~60–120 MB for 19 frames.
      refreshExpiredTiles: false,
      maxTileCacheSize: 20,
    })
    // Debug/test handle (used by scripts/qa.mjs and scripts/e2e.mjs).
    ;(window as unknown as { __map: MlMap }).__map = m
    m.addControl(new maplibregl.NavigationControl({ visualizePitch: true, showCompass: true }), 'top-right')
    // The scale bar follows the app's unit setting (M10: it stayed in km under Imperial).
    const scale = new maplibregl.ScaleControl({ maxWidth: 90, unit: store.get().units === 'imperial' ? 'imperial' : 'metric' })
    scaleRef.current = scale
    m.addControl(scale, 'bottom-left')
    m.addControl(new CreditsControl(), 'top-right')
    // Without a listener MapLibre console.errors every failed tile/style fetch. Offline those are
    // expected (the offline banner covers it); online they're worth a warning, not an error.
    m.on('error', (e) => {
      if (!navigator.onLine) return
      console.warn('[map]', (e as unknown as { error?: { message?: string } }).error?.message ?? e)
    })
    // First visit: the basemap style, sprite, glyphs and tiles were fetched before the service
    // worker existed, so none of it would be available offline until the next online visit. Once
    // the SW takes control, pull them through it (served from the HTTP cache, stored by the
    // Workbox runtime routes) and re-point the basemap/terrain sources so their tiles follow.
    if ('serviceWorker' in navigator && !navigator.serviceWorker.controller) {
      const warm = () => {
        const cacheable = /tiles\.openfreemap\.org|elevation-tiles-prod/
        const seen = performance.getEntriesByType('resource').map((e) => e.name).filter((u) => cacheable.test(u))
        for (const u of new Set([BASEMAP_STYLE, ...seen])) fetch(u, { cache: 'force-cache' }).catch(() => {})
        try {
          for (const [id, s] of Object.entries(m.getStyle().sources)) {
            const src = m.getSource(id) as unknown as { setUrl?: (u: string) => void; setTiles?: (t: string[]) => void } | undefined
            if (!src) continue
            if ('url' in s && typeof s.url === 'string' && cacheable.test(s.url)) src.setUrl?.(s.url)
            else if ('tiles' in s && s.tiles?.length && cacheable.test(s.tiles[0])) src.setTiles?.(s.tiles)
          }
        } catch {
          /* style not loaded yet: its fetches will go through the SW anyway */
        }
      }
      navigator.serviceWorker.addEventListener('controllerchange', warm, { once: true })
    }
    m.on('load', () => {
      m.addSource('terrain-dem', {
        type: 'raster-dem',
        tiles: [TERRAIN_TILES],
        tileSize: 256,
        encoding: 'terrarium',
        maxzoom: 14,
        attribution:
          '<a href="https://registry.opendata.aws/terrain-tiles/" target="_blank" rel="noopener">Terrain Tiles (AWS)</a>',
      })
      m.addLayer(
        { id: 'hillshade', type: 'hillshade', source: 'terrain-dem', paint: { 'hillshade-exaggeration': 0.35 }, layout: { visibility: 'none' } },
        firstSymbolLayer(m),
      )
      m.addLayer({ id: OVERLAY_TOP, type: 'background', paint: { 'background-opacity': 0 } }, labelLayer(m))
      setMap(m)
    })
    // Is the selected place still in view? (The playback bar's "Zoom to <place>" chip shows only once it is not.)
    const updatePlaceInView = () => {
      const p = store.get().place
      const inView = !p || m.getBounds().contains([p.lngLat.lng, p.lngLat.lat])
      if (store.get().placeInView !== inView) store.set({ placeInView: inView })
    }
    // Forecast blocks: which fixed tiles intersect the view (padded 15%), nearest first.
    const updateBlocks = () => {
      updatePlaceInView()
      const z = m.getZoom()
      if (z < MIN_BLOCK_ZOOM) {
        if (store.get().visibleBlocks.length) store.set({ visibleBlocks: [] })
        return
      }
      const b = m.getBounds()
      const padX = (b.getEast() - b.getWest()) * 0.15
      const padY = (b.getNorth() - b.getSouth()) * 0.15
      const level = levelForZoom(z)
      const c = m.getCenter()
      const keys = blocksForView(
        { west: b.getWest() - padX, east: b.getEast() + padX, south: b.getSouth() - padY, north: b.getNorth() + padY },
        level,
        { lng: c.lng, lat: c.lat },
      )
        .map(blockKey)
        .sort(byCodeUnit)
      const cur = store.get()
      if (cur.blockLevel !== level || cur.visibleBlocks.join() !== keys.join()) store.set({ visibleBlocks: keys, blockLevel: level })
    }
    let blockTimer = 0
    m.on('moveend', () => {
      window.clearTimeout(blockTimer)
      blockTimer = window.setTimeout(updateBlocks, 500)
    })
    m.once('idle', updateBlocks)

    // Point data (rivers, station) follow the map centre once you've panned far enough.
    let followTimer = 0
    m.on('moveend', () => {
      window.clearTimeout(followTimer)
      followTimer = window.setTimeout(() => {
        if (m.getZoom() < FOLLOW_MIN_ZOOM) return
        const c = m.getCenter()
        const cur = store.get().focus
        if (!cur || haversine(cur, c) > FOLLOW_DISTANCE_M) store.set({ focus: { lng: c.lng, lat: c.lat }, selection: null })
      }, 700)
    })
    m.on('click', (e: MapMouseEvent) => {
      // Empty-map tap: offer to use this point as the location. Layer clicks
      // set their own selection and stop propagation via `defaultPrevented`.
      if (e.defaultPrevented) return
      const s = store.get()
      if (s.selection || s.dotChooser) {
        store.set({ selection: null, dotChooser: null })
        return
      }
      // A point chip: the headline is built from the forecast grid by PointChip; coordinates stay in Details.
      store.set({ selection: { kind: 'point', lngLat: { lng: e.lngLat.lng, lat: e.lngLat.lat }, title: 'This point', lines: [] } })
    })
    // The map's box changes without a window resize (the desktop dock opening, the column folding): keep the canvas in step.
    const ro = typeof ResizeObserver !== 'undefined' && container.current ? new ResizeObserver(() => m.resize()) : null
    if (ro && container.current) ro.observe(container.current)
    return () => {
      ro?.disconnect()
      setMap(null)
      m.remove()
      // Unmounted (Settings > Mode > Lite, or the end of a one-time look): no handle to a removed map.
      const w = window as unknown as { __map?: MlMap }
      if (w.__map === m) delete w.__map
    }
  }, [])

  // The scale bar follows the unit setting.
  useEffect(() => {
    scaleRef.current?.setUnit(units === 'imperial' ? 'imperial' : 'metric')
  }, [units])

  // 2D / 3D toggle. Terrain setup (mesh + framebuffers + hillshade) is deferred past the tap's
  // own frame so the button press paints immediately and the heavy work lands in the next task.
  useEffect(() => {
    if (!map) return
    const dur = reducedMotion ? 0 : 800
    let cancelled = false
    const apply = () => {
      if (cancelled) return
      const marks = (window as unknown as { __perfMarks?: boolean }).__perfMarks === true
      const m0 = marks ? performance.now() : 0
      if (marks) window.setTimeout(() => performance.measure('terrain-apply', { start: m0, end: performance.now() }), 0)
      if (is3D) {
        map.setTerrain({ source: 'terrain-dem', exaggeration: 1.4 })
        map.setLayoutProperty('hillshade', 'visibility', 'visible')
        if (map.getPitch() < 59) map.easeTo({ pitch: 60, duration: dur })
      } else {
        map.setTerrain(null)
        map.setLayoutProperty('hillshade', 'visibility', 'none')
        // Skip the no-op ease on mount: an easeTo cancels any camera animation already in flight.
        if (map.getPitch() > 0) map.easeTo({ pitch: 0, duration: dur })
      }
    }
    const raf = requestAnimationFrame(() => window.setTimeout(apply, 0))
    return () => {
      cancelled = true
      cancelAnimationFrame(raf)
    }
  }, [map, is3D, reducedMotion])

  // "Back to my location": snap the data window to the place and fly there.
  useEffect(() => {
    if (!map || !place || recenterNonce === 0) return
    store.set({ focus: place.lngLat, selection: null })
    map.flyTo({ center: place.lngLat, zoom: Math.max(map.getZoom(), 9.5), duration: reducedMotion ? 0 : 1000, essential: true })
  }, [map, recenterNonce]) // eslint-disable-line react-hooks/exhaustive-deps

  // A gauge opened from a list: centre it in the map above the half sheet (the map may be mounting just now).
  const selectionFlyNonce = useApp((s) => s.selectionFlyNonce)
  useEffect(() => {
    const sel = store.get().selection
    if (!map || !sel || selectionFlyNonce === 0) return
    const narrow = window.innerWidth < 768
    map.easeTo({
      center: [sel.lngLat.lng, sel.lngLat.lat],
      zoom: Math.max(map.getZoom(), 10),
      padding: { top: 0, left: 0, right: 0, bottom: narrow ? Math.round(window.innerHeight * 0.5) : 0 },
      duration: reducedMotion ? 0 : 700,
      essential: true,
    })
  }, [map, selectionFlyNonce]) // eslint-disable-line react-hooks/exhaustive-deps

  // Fly to the place + marker.
  useEffect(() => {
    if (!map || !place) return
    if (!placeMarker.current) {
      const el = document.createElement('div')
      el.className = 'place-marker'
      el.appendChild(document.createElement('span')).className = 'place-marker-label'
      placeMarker.current = new maplibregl.Marker({ element: el, anchor: 'center' }).setLngLat(place.lngLat).addTo(map)
    } else placeMarker.current.setLngLat(place.lngLat)
    clearLabelsUnder(map, place.lngLat)
    // Against the current view now (the flight below updates it again when it lands).
    store.set({ placeInView: map.getBounds().contains([place.lngLat.lng, place.lngLat.lat]) })
    // A planned journey owns the camera (RouteLayer fits the route); don't fly to the start and undo it.
    if (store.get().journey.routes.data?.routes.length) return
    // A gauge opened from a list owns the camera too (the effect above centres it).
    if (store.get().selection?.kind === 'gauge' && store.get().selectionFlyNonce > 0) return
    map.flyTo({ center: place.lngLat, zoom: Math.max(map.getZoom(), 9.5), duration: reducedMotion ? 0 : 1400, essential: true })
  }, [map, place, reducedMotion])

  // The marker carries the place's own name (its short form: "Johnston", not "Johnston, Iowa").
  useEffect(() => {
    const el = placeMarker.current?.getElement()
    if (!el || !place) return
    const name = (placeLabel || place.name).split(',')[0].trim()
    el.setAttribute('aria-label', `Selected location: ${name}`)
    const label = el.querySelector('.place-marker-label')
    if (label) label.textContent = name
  }, [map, place, placeLabel])

  return (
    <div className="map-root">
      <div ref={container} className="map-container" role="application" aria-label="Weather map" />
      {!map && <MapLoading />}
      <MapCtx.Provider value={map}>{map ? children : null}</MapCtx.Provider>
    </div>
  )
}

/**
 * Until the basemap's first full render (MapLibre's load event): a neutral land-coloured placeholder that says
 * what it is waiting for, instead of a blank white screen (Nov 6 audit: ~15 s of white on the first map), and
 * after 5 s which server is slow.
 */
function MapLoading() {
  const [slow, setSlow] = useState(false)
  useEffect(() => {
    const t = window.setTimeout(() => setSlow(true), 5000)
    return () => window.clearTimeout(t)
  }, [])
  return (
    <div className="map-loading" role="status" aria-live="polite">
      <span>{slow ? `Still loading the map — the map tile server (${new URL(BASEMAP_STYLE).host}) is slow right now…` : 'Loading the map…'}</span>
    </div>
  )
}
