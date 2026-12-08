'use strict';
// Loads ui/fc3-api.js the way a browser <script> would (global FC3Api), inside
// a clean VM context. This works whether the package is CommonJS or ESM,
// which is not known for this repository.
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

function loadApi() {
  const file = path.join(__dirname, '..', '..', 'ui', 'fc3-api.js');
  const sandbox = {};
  vm.runInNewContext(fs.readFileSync(file, 'utf8'), sandbox, { filename: file });
  if (!sandbox.FC3Api) throw new Error('fc3-api.js did not define FC3Api');
  return sandbox.FC3Api;
}

module.exports = { loadApi };
