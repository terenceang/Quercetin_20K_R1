import { execSync } from 'node:child_process'
import react from '@vitejs/plugin-react'
import { defineConfig } from 'vite'
import { viteSingleFile } from 'vite-plugin-singlefile'

// https://vite.dev/config/
export default defineConfig({
  plugins: [react(), viteSingleFile()],
  // UpdateSection shares ../WebFlasher/src, which has no node_modules in a
  // clean clone: resolve its jszip / esptool-js imports from this project.
  resolve: { dedupe: ['jszip', 'esptool-js'] },
  define: {
    // The same label the firmware reports (Firmware/tools/fw_version.py).
    __APP_VERSION__: JSON.stringify(execSync('git describe --always --tags --dirty').toString().trim()),
  },
  server: {
    proxy: {
      '/api': {
        target: process.env.VITE_DEVICE_URL || 'http://192.168.1.208',
        changeOrigin: true,
      },
    },
  },
  build: {
    target: 'esnext',
    assetsInlineLimit: 100000000,
    chunkSizeWarningLimit: 100000000,
    cssCodeSplit: false,
  },
})
