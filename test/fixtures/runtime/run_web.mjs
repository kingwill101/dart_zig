import {readFile} from 'node:fs/promises';
import {pathToFileURL} from 'node:url';
import {resolve} from 'node:path';

globalThis.self = globalThis;
const fetch = globalThis.fetch;
globalThis.fetch = async (url, options) =>
  String(url) === 'runtime_fixture.wasm'
    ? new Response(await readFile(new URL('web/runtime_fixture.wasm', import.meta.url)))
    : fetch(url, options);
const timeout = setTimeout(() => {
  console.error('Wasm subsystem checks timed out');
  process.exit(1);
}, 30000);
const log = console.log;
console.log = (...args) => {
  log(...args);
  if (args[0] === 'Wasm subsystem checks passed') clearTimeout(timeout);
};
process.on('uncaughtException', error => {
  console.error(error);
  process.exit(1);
});
process.on('unhandledRejection', error => {
  console.error(error);
  process.exit(1);
});
await import(pathToFileURL(resolve('build/checks.js')));
