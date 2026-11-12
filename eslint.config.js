// ESLint v10 flat config. CommonJS + require so it resolves against
// MegaLinter's bundled node modules as well as a local `npm install`.
const js = require('@eslint/js')
const globals = require('globals')

module.exports = [
  { ignores: ['megalinter-reports/', 'public/', 'vendor/'] },
  js.configs.recommended,
  { languageOptions: { globals: globals.browser } },
  { files: ['eslint.config.js'], languageOptions: { sourceType: 'commonjs', globals: globals.node } }
]
