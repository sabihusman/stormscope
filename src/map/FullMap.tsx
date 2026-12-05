import { lazy, Suspense, type ReactNode } from 'react'
import { MapView } from './MapView'
import { RadarLayer } from './RadarLayer'
import { SatelliteLayer } from './SatelliteLayer'
import { RainfallLayer } from './RainfallLayer'
import { FloodLayer } from './FloodLayer'
import { AqCirclesLayer } from './AqCirclesLayer'
import { MonitorSitesLayer } from './MonitorSitesLayer'
import { RiversLayer } from './RiversLayer'
import { StationLayer } from './StationLayer'
import { NowcastLayer, WindParticles } from './NowcastLayer'
import { ErrorBoundary } from '../components/ErrorBoundary'
import { useApp, type LayerId } from '../state/store'

// Journey overlays: code-split with the journey pipeline and mounted only once a destination exists.
const RouteLayer = lazy(() => import('./RouteLayer').then((m) => ({ default: m.RouteLayer })))
const HazardLayer = lazy(() => import('./HazardLayer').then((m) => ({ default: m.HazardLayer })))

/** A map layer boundary keyed on its toggle, so turning the layer on again retries it. */
function LayerGuard({ name, layer, children }: { name: string; layer: LayerId; children: ReactNode }) {
  const on = useApp((s) => s.layers[layer])
  return (
    <ErrorBoundary key={String(on)} kind="layer" name={name} layer={layer}>
      {children}
    </ErrorBoundary>
  )
}

/**
 * Full's map with every layer (each contained by its own boundary). This file and everything it imports, the map
 * library included, is one download that starts when Full's map is first shown: Lite never fetches it unless the
 * map is opened.
 */
export default function FullMap() {
  const journeyTo = useApp((s) => !!s.journey.to && s.routeOnMap)
  return (
    <MapView>
      {/* Each layer is contained: if it throws, it is switched off with a note and the rest keeps working. */}
      <LayerGuard name="Satellite" layer="satellite"><SatelliteLayer /></LayerGuard>
      <LayerGuard name="Radar" layer="radar"><RadarLayer /></LayerGuard>
      <LayerGuard name="Rainfall" layer="rainfall"><RainfallLayer /></LayerGuard>
      <LayerGuard name="Flood risk" layer="flood"><FloodLayer /></LayerGuard>
      <LayerGuard name="Rivers" layer="rivers"><RiversLayer /></LayerGuard>
      <LayerGuard name="Station" layer="station"><StationLayer /></LayerGuard>
      <LayerGuard name="Nowcast" layer="nowcast"><NowcastLayer /></LayerGuard>
      <LayerGuard name="Air quality circles" layer="aqcircles"><AqCirclesLayer /></LayerGuard>
      <LayerGuard name="Air monitors" layer="monitors"><MonitorSitesLayer /></LayerGuard>
      <LayerGuard name="Wind particles" layer="nowcast"><WindParticles /></LayerGuard>
      {journeyTo && (
        <Suspense fallback={null}>
          <ErrorBoundary kind="layer" name="Hazard overlay"><HazardLayer /></ErrorBoundary>
          <ErrorBoundary kind="layer" name="Route overlay"><RouteLayer /></ErrorBoundary>
        </Suspense>
      )}
    </MapView>
  )
}
