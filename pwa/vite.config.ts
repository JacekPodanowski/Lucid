import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import { writeFileSync } from 'node:fs';
import { join } from 'node:path';

// One id per build. The app compares it with /version.json on the server to show "new version".
const BUILD_ID = new Date().toISOString().replace(/\D/g, '').slice(0, 14);

// The PWA is served from the root of lucid-app.youreasysite.pl (base "/"); hashed files go to /app/.
export default defineConfig({
  plugins: [
    react(),
    {
      name: 'lucid-version-json',
      apply: 'build',
      closeBundle() {
        writeFileSync(join(__dirname, 'dist', 'version.json'), JSON.stringify({ build: BUILD_ID }) + '\n');
      },
    },
  ],
  base: '/',
  define: { __BUILD_ID__: JSON.stringify(BUILD_ID) },
  build: { assetsDir: 'app', target: 'es2022' },
  worker: { format: 'es' },
});
