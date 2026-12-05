// 把桥接层和语言服务打成一个独立脚本 dist/mdls.js（IIFE，无外部依赖）。
// 用法：node build.mjs [--minify]
import { build } from 'esbuild';
import { statSync, mkdirSync } from 'node:fs';
import { gzipSync } from 'node:zlib';
import { readFileSync } from 'node:fs';

const minify = process.argv.includes('--minify');
mkdirSync(new URL('./dist/', import.meta.url), { recursive: true });

await build({
  absWorkingDir: new URL('.', import.meta.url).pathname,
  entryPoints: ['src/bridge.js'],
  outfile: 'dist/mdls.js',
  bundle: true,
  format: 'iife',
  platform: 'browser',
  target: 'es2020',
  minify,
  legalComments: 'none',
  // 语言服务里唯一的 Node 内置依赖是 node:path
  alias: { 'node:path': 'path-browserify', path: 'path-browserify' },
  // picomatch 会读取 process.platform
  define: { 'process.platform': '"linux"', 'process.env.NODE_ENV': '"production"' },
  mainFields: ['browser', 'module', 'main'],
  conditions: ['browser'],
  logLevel: 'warning',
});

const file = new URL('./dist/mdls.js', import.meta.url);
const raw = statSync(file).size;
const gz = gzipSync(readFileSync(file)).length;
console.log(`dist/mdls.js  ${(raw / 1024).toFixed(0)} KB（gzip ${(gz / 1024).toFixed(0)} KB）${minify ? ' minified' : ''}`);
