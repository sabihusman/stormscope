import { useEffect } from 'react'
import { attachTooltip } from './tooltip'
import type { MapLayerMouseEvent } from 'maplibre-gl'
import { FLOOD_CATEGORY_LABELS } from '../lib/colors'
import { openGauge, RISK_COLORS } from '../lib/gauges'
import { store, useApp } from '../state/store'
import { labelLayer, useMap } from './MapView'

const SRC = 'river-gauges'

export function RiversLayer() {
  const map = useMap()
  const enabled = useApp((s) => s.layers.rivers)
  const gauges = useApp((s) => s.rivers.data)

  useEffect(() => {
    if (!map || !enabled || !gauges) return
    const fc: GeoJSON.FeatureCollection = {
      type: 'FeatureCollection',
      features: gauges.map((g) => ({
        type: 'Feature',
        geometry: { type: 'Point', coordinates: [g.lngLat.lng, g.lngLat.lat] },
        properties: { id: g.id, color: RISK_COLORS[g.riskLevel], alert: g.riskLevel === 'flooding' || g.riskLevel === 'high' ? 1 : 0 },
      })),
    }
    map.addSource(SRC, { type: 'geojson', data: fc })
    map.addLayer({
      id: `${SRC}-halo`,
      type: 'circle',
      source: SRC,
      filter: ['==', ['get', 'alert'], 1],
      paint: { 'circle-radius': 14, 'circle-color': ['get', 'color'], 'circle-opacity': 0.25 },
    }, labelLayer(map))
    map.addLayer({
      id: SRC,
      type: 'circle',
      source: SRC,
      paint: {
        'circle-radius': ['interpolate', ['linear'], ['zoom'], 6, 5, 12, 9],
        'circle-color': ['get', 'color'],
        'circle-stroke-color': '#0b1220',
        'circle-stroke-width': 1.5,
      },
    }, labelLayer(map))
    const onClick = (e: MapLayerMouseEvent) => {
      const f = e.features?.[0]
      if (!f) return
      e.preventDefault()
      const g = gauges.find((x) => x.id === f.properties?.id)
      if (!g) return
      openGauge(g, false)
    }
    const enter = () => (map.getCanvas().style.cursor = 'pointer')
    const leave = () => (map.getCanvas().style.cursor = '')
    map.on('click', SRC, onClick)
    map.on('mouseenter', SRC, enter)
    map.on('mouseleave', SRC, leave)
    const tip = attachTooltip(map, SRC, (p) => { const g = store.get().rivers.data?.find((x) => x.id === p.id); return g ? `${g.name} · ${FLOOD_CATEGORY_LABELS[g.floodCategory] ?? g.riskLevel}` : null })
    return () => {
      map.off('click', SRC, onClick)
      map.off('mouseenter', SRC, enter)
      map.off('mouseleave', SRC, leave)
      tip()
      for (const id of [SRC, `${SRC}-halo`]) if (map.getLayer(id)) map.removeLayer(id)
      if (map.getSource(SRC)) map.removeSource(SRC)
    }
  }, [map, enabled, gauges])

  return null
}
