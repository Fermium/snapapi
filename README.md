# Cam to API

A Mac menu bar app that takes snapshots from a webcam and sends them to your APIs. See [SPEC.md](SPEC.md).

macOS 26 or later, Apple silicon.

## What it does

Each snapshot goes through the same steps: camera frame, crop, masks, logo, encode, send. Masks are filled in the pixels before anything is saved or sent, and only a small copy of the finished picture stays in the history.

- **Camera:** any connected camera, at a video or a photo size. It is on only while a snapshot is being taken. A timer under 5 seconds keeps it on between frames.
- **Editor:** crop, solid masks and a PNG logo you can move and resize. Arrow keys nudge, with Shift for 10 pixels at a time.
- **Triggers:** the menu, a timer, a cron schedule, a global shortcut, the command line, the HTTP API and MCP.
- **Destinations:** as many as you like, each with its own URL, method, body, headers, format and failure settings.

## Sending

A destination gets a POST or a PUT, with the picture as a form file or as the whole body, in JPEG, PNG, AVIF or WebP. The three lossy formats have a quality setting.

Every request also has an `Idempotency-Key` header, the same on each retry of a snapshot, so a server can spot repeats.

When sending fails, a destination either drops the picture or queues it:

- Network errors, 408, 429 and 5xx are tried again. Any other error gives up at once. Redirects aren't followed.
- The wait starts at 5 seconds and doubles up to 5 minutes, give or take 20%. `Retry-After` is honoured, up to a day.
- A picture that has been retrying for longer than the destination allows is given up, after 1 hour unless you change it.
- The queue is on disk and survives restarts. It holds 200 pictures or 500 MB for each destination, then drops the oldest.

## Secrets

Header values, the query part of each URL and the local API's token are in the login Keychain, never in files or logs. Header values and queries are tied to the server they were saved for, so editing `settings.json` can't send them elsewhere.

## Command line

The app has to be running. The command talks to it over a private socket, so it works with the HTTP API off.

    camtoapi snap
    camtoapi status --json

`camtoapi --help` lists the rest. Until there is a Homebrew cask, it is at `/Applications/Cam to API.app/Contents/Helpers/camtoapi`.

## HTTP API and MCP

Both are off by default, on 127.0.0.1:47340, and need the token from Settings, API. The address itself opens the docs, and `/openapi.json` has the description.

    curl -s -X POST -H "Authorization: Bearer $(camtoapi token)" http://127.0.0.1:47340/v1/snap

The MCP server at `/mcp` has `snap`, `status` and `list_destinations`. Neither the API nor MCP can change destinations or show secrets.

## Files

`~/Library/Application Support/Cam to API` has `settings.json`, `logo.png`, `queue` and `history`. The log is in `~/Library/Logs/Cam to API`. `CAMTOAPI_SUPPORT_DIR` moves the first one, for tests.

## Build

    swift test --disable-keychain
    scripts/build-app.sh

`--disable-keychain` stops SwiftPM from asking for a github.com password it doesn't need. The tests use drawn frames and a local server, never a camera.

`"build/Cam to API.app/Contents/MacOS/CamToAPI" --snapshots <folder>` draws every screen offscreen.

- `Sources/CamCore`: the pipeline, cron, the queue, the history and the command line, without windows or a camera
- `Sources/CamToAPIApp`: the app, the real camera, the HTTP API and MCP
- `Sources/camtoapi`: the command
