import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';

// Served under https://dshgomac.lz-s.cn/dashboard/ by nginx; API stays same-origin.
export default defineConfig({
  base: '/dashboard/',
  plugins: [react()],
  build: {
    outDir: 'dist',
    sourcemap: false,
    target: 'es2022',
  },
  server: {
    proxy: {
      '/api': 'http://127.0.0.1:8787',
    },
  },
});
