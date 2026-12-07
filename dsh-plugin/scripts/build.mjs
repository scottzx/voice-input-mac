import { build } from 'esbuild';
import { mkdir, writeFile } from 'node:fs/promises';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
await mkdir(resolve(root, 'dist'), { recursive: true });

await build({
  absWorkingDir: root,
  entryPoints: ['src/host.js'],
  outfile: 'dist/host.js',
  bundle: true,
  platform: 'node',
  format: 'esm',
  target: 'node20',
});

const client = await build({
  absWorkingDir: root,
  entryPoints: ['src/client.jsx'],
  bundle: true,
  write: false,
  platform: 'browser',
  format: 'cjs',
  target: 'es2022',
  jsx: 'automatic',
  external: ['react', 'react/jsx-runtime', '@deepseek-ai/dsh-client-ui-primitives'],
  define: { 'process.env.NODE_ENV': '"production"' },
});

const wrapped = [
  'window.__ModuleLoader__.load({',
  '  id: "@1agents/dsh-plugin-voice-input-mac",',
  '  dependencies: ["react", "react/jsx-runtime", "@deepseek-ai/dsh-client-ui-primitives"],',
  '  factory: (require) => {',
  '    var module = { exports: {} };',
  '    var exports = module.exports;',
  client.outputFiles[0].text,
  '    return module.exports;',
  '  },',
  '});',
  '',
].join('\n');

await writeFile(resolve(root, 'dist/client.js'), wrapped, 'utf8');
console.log('Built dist/host.js and dist/client.js');
