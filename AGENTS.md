Pupler is a service for managing stuff

Read codingstyle.md for coding style guidelines.

## Architecture

- Build with `./flex/build.sh build` using the Git-ignored `./flexscript` SDK checkout.
- The native Flexscript entry point is `pupler.flex`. HTTP routes are in `flex/routes.flex` and the Monolith pages and browser scripts are in `flex/web/`.
- Store application data and attachments in FlexDB. SQLite is only for one-way migration and test fixtures.

## Testing

- Run `./flex/build.sh test` for proof checks and the native integration suite. The browser module cases use headless Chromium and temporary profiles. See `docs/testing.md` for focused commands.
- Keep Node and npm isolated to the optional official MCP SDK check in `test/mcp-sdk/`.
- Prefer tests for logic, calculations, data transformations, and API behavior.
- Avoid automated UI tests, including rendered HTML, DOM structure, CSS classes, UI text, and visual snapshots, unless explicitly requested. These tests are brittle when the UI changes.
- Verify UI changes through browser inspection when needed, without adding UI assertions to the test suite.
