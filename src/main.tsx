import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
// The map library's stylesheet comes first, with the app's own after it: the app's rules restyle the map's
// controls (44 px buttons, the dark panels) and must win. The library's code loads on demand; its styles do not.
import 'maplibre-gl/dist/maplibre-gl.css'
import './index.css'
import App from './App.tsx'

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>,
)
