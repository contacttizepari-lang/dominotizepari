import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import { VitePWA } from 'vite-plugin-pwa';

export default defineConfig({
  plugins: [
    react(),
    VitePWA({
      registerType: 'autoUpdate',
      includeAssets: ['icons/*.png', 'favicon.svg'],
      manifest: {
        name: 'Tize Domino',
        short_name: 'Tize Domino',
        description: 'Domino Ayisyen an dirèk, 2 oswa 4 jwè.',
        lang: 'ht',
        start_url: '/akey',
        display: 'standalone',
        orientation: 'portrait',
        theme_color: '#042350',
        background_color: '#042350',
        icons: [
          { src: '/icons/icon-192.png', sizes: '192x192', type: 'image/png' },
          { src: '/icons/icon-512.png', sizes: '512x512', type: 'image/png' },
          { src: '/icons/maskable-512.png', sizes: '512x512', type: 'image/png', purpose: 'maskable' },
        ],
      },
      workbox: {
        // App shell and fonts only. Balances, payments and game state are never cached:
        // they come from Supabase / the game server, which are not in this list.
        globPatterns: ['**/*.{js,css,html,woff2,png,svg}'],
        navigateFallback: '/index.html',
        runtimeCaching: [],
      },
    }),
  ],
  server: { port: 5173 },
  build: { target: 'es2020', chunkSizeWarningLimit: 400 },
});
