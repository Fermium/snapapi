# Cam to API: spec v0.1 (28 Dec 2026)

Working name "Cam to API". Mac app, menu bar, shipped like the other Fermium apps (Homebrew tap, Developer ID, notarized).

## What Davide asked for

Takes snapshots from a webcam and sends them to APIs.

- Pick the camera and the resolution, from the video formats or the still photo formats.
- Crop with an easy editor.
- Same editor: mask areas out, and add a PNG logo that can be moved around (and resized).
- The editor lives in Settings.
- Capture triggers, any combination: timer, cron schedule, CLI command, local HTTP API, MCP tool, global keyboard shortcut.
- Sends the image to one or more configurable URLs.
- When sending fails: drop or queue, with the usual fallback strategy.

## Decisions I made (Davide can change them)

- Pipeline per capture: camera frame, then crop, then masks (filled solid), then logo, then encode (JPEG by default, or PNG, AVIF or WebP, chosen per destination with a quality for the lossy ones), then send.
- Each destination: URL, method POST or PUT, body as multipart form (file field name configurable) or raw image bytes, extra headers (auth tokens kept in the Keychain, never in plain files or logs), timeout.
- Failure policy per destination:
  - Drop: try once, log, move on.
  - Queue: keep on disk, retry with exponential backoff and jitter (e.g. 5 s, doubling, capped at 5 min), honour Retry-After, retry on network errors, 408, 429 and 5xx, give up on other 4xx. An image that has been retrying for longer than the destination's maximum retry time (1 hour by default) is dropped and logged as given up. Queue capped by count and size; when full, drop the oldest. Survives restarts.
- CLI `camtoapi snap` / `status`, local HTTP API with a token (like Peel Good), MCP server with snap / status / list_destinations; MCP can't change destinations or secrets.
- Last captures and send results visible in a small history; the camera light turns on only while capturing (no always-on stream unless the shortest timer needs it).
- Camera permission asked once with a clear reason.

## Design

Davide's usual rules: minimal and exact, icon-only controls, one function per screen, neutral graphite chrome, a single accent used only where it means something, plain copy with no trailing full stops on single-line UI text and no dashes. Run impeccable and unslop on the UI. Screenshots offscreen only.
