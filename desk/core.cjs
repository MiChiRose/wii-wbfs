'use strict';
// The Electron package puts its existing conversion modules at the app root.
const path = require('node:path');
const fs = require('node:fs');
const parent = path.resolve(__dirname, '..');
const root = fs.existsSync(path.join(parent, 'images.cjs')) ? parent : path.join(parent, 'windows');
module.exports = (name) => require(path.join(root, name + '.cjs'));
