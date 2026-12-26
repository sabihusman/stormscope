import { useEffect } from 'react'
import type { MapLayerMouseEvent } from 'maplibre-gl'
import { T } from '../lib/temps'
import { U } from '../lib/units'
import { timeAgo } from '../lib/time'
import { store, useApp } from '../state/store'
import { labelLayer, useMap } from './MapView'
import { attachTooltip } from './tooltip'
import { windLabel } from '../lib/wind'

const SRC = 'station-marker'

export function StationLayer() {
  const map = useMap()
  const enabled = useApp((s) => s.layers.station)
  const obs = useApp((s) => s.station.data)

  useEffect(() => {
    if (!map || !enabled || !obs || obs.provider !== 'weather.gov') return
    map.addSource(SRC, {
      type: 'geojson',
      data: { type: 'Feature', geometry: { type: 'Point', coordinates: [obs.lngLat.lng, obs.lngLat.lat] }, properties: {} },
    })
    map.addLayer({
      id: SRC,
      type: 'circle',
      source: SRC,
      paint: { 'circle-radius': 7, 'circle-color': '#e2e8f0', 'circle-stroke-color': '#0ea5e9', 'circle-stroke-width': 3 },
    }, labelLayer(map))
    const onClick = (e: MapLayerMouseEvent) => {
      e.preventDefault()
      const { units, temps } = store.get()
      store.set({
        selection: {
          kind: 'station',
          lngLat: obs.lngLat,
          title: `${obs.name} (${obs.stationId})`,
          lines: [
            `${U.distance(obs.distanceM, units)} away · observed ${timeAgo(obs.observedAt)}`,
            `Pressure ${U.pressure(obs.pressureHpa, units)} · humidity ${obs.humidityPct == null ? '—' : obs.humidityPct.toFixed(0) + ' %'}`,
            `Wind ${windLabel(obs, units)}`,
            `Temperature ${T.text(obs.tempC, temps, 1)}`,
          ],
          source: 'NOAA NWS',
          updated: obs.observedAt,
        },
      })
    }
    map.on('click', SRC, onClick)
    const tip = attachTooltip(map, SRC, () => `${obs.name} · observed ${timeAgo(obs.observedAt)}`)
    return () => {
      tip()
      map.off('click', SRC, onClick)
      if (map.getLayer(SRC)) map.removeLayer(SRC)
      if (map.getSource(SRC)) map.removeSource(SRC)
    }
  }, [map, enabled, obs])

  return null
}
