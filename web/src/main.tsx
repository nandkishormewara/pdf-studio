import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import './index.css'
import App from './App.tsx'
import './shaper'
import { I18nProvider, loadInitial } from './i18n'

void loadInitial().then((initial) => createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <I18nProvider initial={initial}>
      <App />
    </I18nProvider>
  </StrictMode>,
))
