'use strict';

const path = require('node:path');
const { execFileSync, spawnSync } = require('node:child_process');
const { startTestServer } = require('./test-server');

(async () => {
  const srv = await startTestServer();
  let code = 1;
  try {
    const out = execFileSync(process.execPath, [path.join(__dirname, 'make-fixture.js'), srv.base], { encoding: 'utf8' });
    const fixture = JSON.parse(out);
    const run = spawnSync(process.execPath,
      [path.join(__dirname, 'browser-check.js'), fixture.shareUrl, fixture.sharePassword],
      { stdio: 'inherit' });
    code = run.status === null ? 1 : run.status;
  } catch (err) {
    console.error(err.message);
  } finally {
    srv.stop();
  }
  process.exitCode = code;
})();
