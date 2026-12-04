'use strict';

const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const [, , app, scratch] = process.argv;
const result = path.resolve(scratch, 'smoke result.json');
execFileSync(path.join(app, 'Wii WBFS.exe'), [`--smoke-output=${result}`], {
  timeout: 45_000, windowsHide: true, stdio: 'inherit'
});
const report = JSON.parse(fs.readFileSync(result, 'utf8'));
assert.equal(report.title, 'Wii WBFS');
assert.equal(report.modes, 5);
assert.match(report.witVersion, /3\.05a/i);
console.log('Windows launch, renderer IPC and packaged WIT passed.');
