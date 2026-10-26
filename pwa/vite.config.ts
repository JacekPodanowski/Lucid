import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

// The PWA is served from the root of lucid-app.youreasysite.pl (base "/"); hashed files go to /app/.
export default defineConfig({
  plugins: [react()],
  base: '/',
  build: { assetsDir: 'app', target: 'es2022' },
  worker: { format: 'es' },
});
