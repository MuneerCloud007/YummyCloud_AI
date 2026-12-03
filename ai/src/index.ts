// Entry point for Vercel (Hono preset, Bun runtime).
// It loads src/app.bundle.js: the whole app (src/app.ts) plus every npm package in one file,
// so nothing has to be resolved from node_modules at runtime on Vercel.
// After changing any code under src/, run `bun run bundle` and commit app.bundle.js.
// @ts-ignore: generated file, no type declarations
import app from './app.bundle.js'

export default app
