// This site deploys as static files. There is no package.json on purpose:
// Workers Builds runs npm install when one is present, and that failed the static deploy.
// Run the offline tests with: npx --yes @playwright/test@1.57.0 test
const { defineConfig } = require('@playwright/test');

module.exports = defineConfig({
  testDir: 'tests',
  timeout: 60000,
  workers: 1,
  use: {
    baseURL: 'http://127.0.0.1:4173',
    viewport: { width: 390, height: 844 },
  },
  webServer: {
    command: 'python3 -m http.server 4173 --bind 127.0.0.1',
    port: 4173,
    reuseExistingServer: true,
  },
});
