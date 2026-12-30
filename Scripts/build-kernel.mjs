#!/usr/bin/env node
import { resolve, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { statSync } from 'node:fs'
import { createRequire } from 'node:module'

const __dirname = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(__dirname, '..')
const cartoDir = resolve(repoRoot, 'web/cartographer')

// Load Vite directly from web/cartographer/node_modules without modifying the submodule
const require = createRequire(resolve(cartoDir, 'package.json'))
const { build } = await import(require.resolve('vite'))

const entry = resolve(__dirname, 'kernel-entry.ts')
const outDir = resolve(repoRoot, 'StoryKit/Resources/kernel')

console.log('[build-kernel] Bundling headless Cartographer kernel for JavaScriptCore...')

await build({
  root: cartoDir,
  publicDir: false,
  configFile: false,
  logLevel: 'info',
  define: {
    'import.meta.env.DEV': 'false',
    'import.meta.env.PROD': 'true',
    'import.meta.env.BASE_URL': '"./"',
    'import.meta.url': '"file:///cartographer-kernel.js"',
  },
  build: {
    outDir,
    emptyOutDir: true,
    target: 'es2022',
    minify: 'esbuild',
    sourcemap: false,
    lib: {
      entry,
      name: 'StoryKitKernelBundle',
      formats: ['iife'],
      fileName: () => 'cartographer-kernel.js',
    },
    rollupOptions: {
      output: {
        inlineDynamicImports: true,
      },
    },
  },
})

const outFile = resolve(outDir, 'cartographer-kernel.js')
const sizeKB = (statSync(outFile).size / 1024).toFixed(1)
console.log(`[build-kernel] Done -> ${outFile} (${sizeKB} KB)`)
