# Coding Style

## Flexscript

- Use tabs with a width of four. Terminate statements with semicolons.
- Prefer small functions and the shared Monolith, FlexDB and JSON helpers.
- Keep route policies and resource declarations together with the existing registries.

## JavaScript

- Use tabs with a width of four and omit semicolons.

## Dates and times

- Use the shared `moment` rendering helper in `flex/web/base.flex` and browser formatters for Finnish dates and 24-hour times.
- Keep API, database and JSON timestamps in ISO format. Preserve the user's local timezone when displaying or editing them.

## Line breaks

Keep short declarations on one line. Wrap long expressions where a break helps
the reader see the arguments and control flow.

```text
api_route("POST", "/api/auth/setup", "public", public);
```
