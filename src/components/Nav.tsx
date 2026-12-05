import type { ReactNode } from 'react'
import { go, useApp, type Screen } from '../state/store'

/** Drawn icons (they take the tab's colour), so the nav looks the same on every phone; emoji differ by platform. */
const icon = (children: ReactNode) => (
  <svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" focusable="false">
    {children}
  </svg>
)
const ITEMS: { id: Screen; label: string; icon: ReactNode }[] = [
  { id: 'now', label: 'Now', icon: icon(<path d="M7 19a5 5 0 0 1 .5-10 6.5 6.5 0 0 1 12.3 2A4 4 0 0 1 19 19z" />) },
  { id: 'map', label: 'Map', icon: icon(<path d="M2 6l6-2 8 3 6-2v13l-6 2-8-3-6 2zM8 4v13M16 7v13" />) },
  {
    id: 'trip',
    label: 'Trip',
    icon: icon(
      <>
        <path d="M3 16v-3l2-6h14l2 6v3zM4 16v3M20 16v3" />
        <circle cx="7.5" cy="13" r="0.75" />
        <circle cx="16.5" cy="13" r="0.75" />
      </>,
    ),
  },
  { id: 'more', label: 'More', icon: icon(<path d="M4 7h16M4 12h16M4 17h16" />) },
]

/** Bottom navigation on a phone; a left rail on wider screens (CSS). Hidden while picking a point on the map. */
export function Nav() {
  const screen = useApp((s) => s.screen)
  const pickMode = useApp((s) => s.pickMode)
  const alerts = useApp((s) => s.alerts.data?.alerts.length ?? 0)
  if (pickMode) return null
  return (
    <nav className="nav" aria-label="Main">
      {ITEMS.map((it) => (
        <button key={it.id} className={`nav-item ${screen === it.id ? 'on' : ''}`} aria-current={screen === it.id ? 'page' : undefined} onClick={() => go(it.id, it.id === 'more' ? null : undefined)}>
          <span className="nav-icon" aria-hidden="true">
            {it.icon}
          </span>
          <span className="nav-label">{it.label}</span>
          {it.id === 'now' && alerts > 0 && <span className="nav-badge" aria-label={`${alerts} active alerts`}>{alerts}</span>}
        </button>
      ))}
    </nav>
  )
}
