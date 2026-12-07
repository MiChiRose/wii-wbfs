'use strict';
const fs = require('node:fs/promises');
const path = require('node:path');
const { operate } = require('./manager.cjs');
const controller = new AbortController();
process.on('SIGTERM', () => controller.abort());
async function main() {
  const [home, wit, tiles, version] = process.argv.slice(2);
  let input = '';
  for await (const chunk of process.stdin) input += chunk;
  const { cmd, arg } = JSON.parse(input);
  await fs.mkdir(home, { recursive: true });
  const result = await operate({ home, wit, tiles, version }, cmd, arg, controller.signal, (line) =>
    process.stderr.write(line + '\n'),
  );
  process.stdout.write(JSON.stringify(result));
}
main().catch((e) => {
  process.stdout.write(JSON.stringify({ error: e.message }));
  process.exitCode = 1;
});
