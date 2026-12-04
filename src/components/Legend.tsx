import { AQI_ATTRIBUTION, AQI_CATEGORIES } from '../lib/aqi'
import { CLOUD_STOPS, FLOOD_STOPS, RAIN_STOPS } from '../lib/colors'
import { U } from '../lib/units'
import { setGaugeKeyOpen, useApp, type AnimLayer } from '../state/store'
import { RISK_COLORS, RISK_LABELS, RISK_ORDER } from '../map/RiversLayer'
import { HelpLink } from './Help'

function Ramp({ stops, title }: { stops: { color: string; label: string }[]; title: string }) {
  return (
    <div className="legend-row">
      <div className="legend-title">{title}</div>
      <div className="legend-ramp">
        {stops.map((s, i) => (
          <div key={i} className="legend-swatch" title={s.label}>
            <i style={{ background: s.color }} />
            <small>{s.label}</small>
          </div>
        ))}
      </div>
    </div>
  )
}

const gradient = (stops: { color: string }[]) => `linear-gradient(90deg, ${stops.map((s) => s.color).join(', ')})`

/** Legend rows for the layers that are on — lives inside the ☰ layers panel. Nothing when no layer is on. */
export function LegendRows() {
  const layers = useApp((s) => s.layers)
  const rainHorizon = useApp((s) => s.rainHorizon)
  const units = useApp((s) => s.units)
  const satProduct = useApp((s) => s.satProduct)
  const aqPollutant = useApp((s) => s.aqPollutant)
  const anyOverlay = layers.radar || layers.satellite || layers.rainfall || layers.flood || layers.rivers || layers.nowcast || layers.aqcircles || layers.monitors
  if (!anyOverlay) return null
  const rainStops = RAIN_STOPS.map((s) => ({ color: s.color, label: s.value === RAIN_STOPS[0].value ? 'trace' : U.precipLabel(s.value, units) + (s === RAIN_STOPS[RAIN_STOPS.length - 1] ? '+' : '') }))
  return (
    <div className="legend-rows" aria-label="Legend">
      {layers.radar && (
        <div className="legend-row">
          <div className="legend-title">Radar (RainViewer)</div>
          <div className="legend-bar radar-bar" aria-hidden="true" />
          <div className="legend-ends">
            <small>light rain</small>
            <small>heavy / hail</small>
          </div>
        </div>
      )}
      {layers.satellite && (
        <div className="legend-row">
          <div className="legend-title">Satellite (GOES · NASA GIBS)</div>
          <small className="muted">{satProduct === 'geocolor' ? 'GeoColor: true colour by day, IR-tinted clouds at night.' : 'Band 13 IR: brighter = colder, higher cloud tops.'}</small>
        </div>
      )}
      {layers.rainfall && <Ramp stops={rainStops} title={`Rain next ${rainHorizon} h (${U.precipUnit(units)})`} />}
      {layers.flood && <Ramp stops={FLOOD_STOPS.slice(1)} title="Flood risk" />}
      {layers.aqcircles && (
        <div className="legend-row aqi-legend">
          <div className="legend-title">
            <span>{aqPollutant === 'OZONE' ? 'Ozone' : 'Smoke (PM2.5)'} · measured, US AQI (EPA categories)</span>
            <HelpLink topic="aqi" />
          </div>
          <div className="legend-ramp" aria-label="AQI categories">
            {AQI_CATEGORIES.map((c) => (
              <div key={c.key} className="legend-swatch" data-aqi={c.key} title={`${c.name}: ${c.min}–${c.max === Infinity ? '' : c.max}`}>
                <i style={{ background: c.color }} />
                <small>{c.min}{c.max === Infinity ? '+' : ''}</small>
              </div>
            ))}
          </div>
          <small className="muted legend-line">Good · Moderate · Unhealthy for Sensitive Groups · Unhealthy · Very Unhealthy · Hazardous</small>
          <small className="muted aqi-attrib legend-line">A 25 km disc around each monitor with a reading under 2 h; overlaps show the worse reading; no shading = no monitor, no estimate · {AQI_ATTRIBUTION}</small>
        </div>
      )}
      {layers.rivers && (
        <div className="legend-row">
          <div className="legend-title">
            <span>River gauges</span>
            <HelpLink topic="gauges" />
          </div>
          <div className="legend-ramp dots">
            {RISK_ORDER.map((k) => (
              <div key={k} className="legend-swatch">
                <i className="dot" style={{ background: RISK_COLORS[k] }} />
                <small>{RISK_LABELS[k]}</small>
              </div>
            ))}
          </div>
        </div>
      )}
      {layers.monitors && (
        <div className="legend-row monitors-legend">
          <div className="legend-title">
            <span>Air monitors (EPA AirNow)</span>
            </div>
          <div className="legend-ramp dots">
            <div className="legend-swatch" data-monitor="fresh">
              <i className="dot" style={{ background: AQI_CATEGORIES[1].color }} />
              <small>reading under 2 h, EPA colour</small>
            </div>
            <div className="legend-swatch" data-monitor="stale">
              <i className="dot monitor-stale" />
              <small>stale or offline</small>
            </div>
          </div>
          <small className="muted">Measured · preliminary data courtesy of EPA AirNow and the reporting agencies</small>
          {!layers.aqcircles && <HelpLink topic="aqi" />}
        </div>
      )}
      {layers.nowcast && (
        <>
          <Ramp stops={CLOUD_STOPS.slice(1)} title="Nowcast cloud" />
          <div className="legend-row">
            <div className="legend-title">
              <span>Wind</span>
              <HelpLink topic="wind" />
            </div>
            <small className="muted">Streaks drift with the wind; longer &amp; darker = stronger. Rain cells use the rain colours.</small>
          </div>
        </>
      )}
    </div>
  )
}

/**
 * The key for the river-gauge dots, on the map itself while the dots show: what each colour means, without opening
 * the layers panel. One tap folds it to a small "Key" chip and one more opens it again; the choice is kept.
 */
export function GaugeKey() {
  const on = useApp((s) => s.layers.rivers)
  const open = useApp((s) => s.gaugeKeyOpen)
  if (!on) return null
  if (!open)
    return (
      <button type="button" className="map-key folded" aria-expanded={false} aria-label="Show the key for the river gauge dots" onClick={() => setGaugeKeyOpen(true)}>
        <span className="map-key-dots" aria-hidden="true">
          {RISK_ORDER.slice(0, 4).map((k) => (
            <i key={k} className="dot" style={{ background: RISK_COLORS[k] }} />
          ))}
        </span>
        <span>Key</span>
      </button>
    )
  return (
    <button type="button" className="map-key" aria-expanded={true} aria-label={`River gauge dots: ${RISK_ORDER.map((k) => RISK_LABELS[k]).join(', ')}. Tap to fold this key away`} onClick={() => setGaugeKeyOpen(false)}>
      <span className="map-key-head">
        <strong>River gauges</strong>
        <span className="map-key-x" aria-hidden="true">×</span>
      </span>
      <span className="map-key-items" aria-hidden="true">
        {RISK_ORDER.map((k) => (
          <span key={k} className="map-key-item" data-risk={k}>
            <i className="dot" style={{ background: RISK_COLORS[k] }} />
            {RISK_LABELS[k]}
          </span>
        ))}
      </span>
    </button>
  )
}

/** A thin colour scale for the layer the playback clock drives, so the legend is on screen while scrubbing. */
export function PlaybackScale({ layer }: { layer: AnimLayer }) {
  const units = useApp((s) => s.units)
  const satProduct = useApp((s) => s.satProduct)
  if (layer === 'radar')
    return (
      <div className="playbar-scale" aria-label="Radar scale">
        <small>Radar · light</small>
        <div className="scale-bar radar-bar" aria-hidden="true" />
        <small>heavy / hail</small>
      </div>
    )
  if (layer === 'satellite')
    return (
      <div className="playbar-scale" aria-label="Satellite">
        <small>{satProduct === 'geocolor' ? 'Satellite · GeoColor: true colour by day, IR-tinted clouds at night' : 'Satellite · Band 13 IR: brighter = colder, higher cloud tops'}</small>
      </div>
    )
  if (layer === 'rainfall')
    return (
      <div className="playbar-scale" aria-label="Rain scale">
        <small>Rain · trace</small>
        <div className="scale-bar" style={{ background: gradient(RAIN_STOPS) }} aria-hidden="true" />
        <small>{U.precipLabel(RAIN_STOPS[RAIN_STOPS.length - 1].value, units)}+</small>
      </div>
    )
  return (
    <div className="playbar-scale" aria-label="Nowcast scale">
      <small>Cloud · clear</small>
      <div className="scale-bar" style={{ background: gradient(CLOUD_STOPS.slice(1)) }} aria-hidden="true" />
      <small>overcast · rain in rain colours</small>
    </div>
  )
}
