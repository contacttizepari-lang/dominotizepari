import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { BrowserRouter } from 'react-router-dom';
import { registerSW } from 'virtual:pwa-register';
// Self-hosted fonts (bundled, cached by the service worker)
import '@fontsource/inter/latin-400.css';
import '@fontsource/inter/latin-600.css';
import '@fontsource/inter/latin-700.css';
import '@fontsource/space-grotesk/latin-700.css';
import '@fontsource/permanent-marker/latin-400.css';
import './styles.css';
import App from './App';
import { SessionProvider } from './lib/session';
import { GameProvider } from './lib/game';
import { FriendsProvider } from './lib/friends';

registerSW({ immediate: true });

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <BrowserRouter>
      <SessionProvider>
        <GameProvider>
          <FriendsProvider>
            <App />
          </FriendsProvider>
        </GameProvider>
      </SessionProvider>
    </BrowserRouter>
  </StrictMode>,
);
