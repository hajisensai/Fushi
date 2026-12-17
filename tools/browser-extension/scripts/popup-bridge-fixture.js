const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// Execute the exact manifest loaded by all three extension contexts.
module.exports = function popupRoutes() {
  const window = {};
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../popup-bridge.generated.js'), 'utf8'), { window });
  return window.__fushiPopupRoutes;
};
