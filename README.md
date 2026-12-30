# SnapAPI

A Mac menu bar app that takes pictures from a USB or built-in camera, on a timer, a schedule, a shortcut or a call from your software, and saves them to folders or sends them to URLs. For logistics, shipping, quality control and industrial monitoring.

macOS 26 or later, Apple silicon. Download it from [Releases](https://github.com/Fermium/snapapi/releases). The original specs are [SPEC.md](SPEC.md) and [SPEC-v0.2.md](SPEC-v0.2.md).

## What it does

Each snapshot goes through the same steps: camera frame, rotation, crop, masks, logo, form if you use one, encode, send. Masks are filled in the pixels before anything is saved or sent, and only a small copy of the finished picture stays in the history.

- **Camera:** any connected camera, at a video or a photo size. It is on only while a snapshot is being taken. A timer under 5 seconds keeps it on between frames.
- **Editor:** rotate in quarter turns, crop, solid masks and a PNG logo you can move and resize. Arrow keys nudge, with Shift for 10 pixels at a time.
- **Triggers:** the menu, a timer, a cron schedule, a global shortcut, the command line, the HTTP API, MCP and Apple events.
- **Form:** optional. It asks for data with each snapshot, by keyboard, mouse or barcode reader.
- **Popup:** each snapshot shows under the menu bar icon with a tick when it is sent. Timers under 10 seconds don't, and Settings, Triggers turns it off.
- **Destinations:** URLs and folders, as many as you like, each with its own format and failure settings.

## Sending

A URL gets a POST or a PUT, with the picture as a form file or as the whole body, in JPEG, PNG, AVIF or WebP. The three lossy formats have a quality setting. Parameters go along as form fields, or in the query when the body is the picture.

Every request also has an `Idempotency-Key` header, the same on each retry of a snapshot, so a server can spot repeats.

A folder gets a file. A name that is taken gets -2, -3 and so on: nothing is ever overwritten. If the folder is missing, for example because its disk is unplugged, it isn't created.

When sending or saving fails, a destination either drops the picture or queues it:

- Network errors, 408, 429, 5xx and a missing or full folder are tried again. Any other error gives up at once. Redirects aren't followed.
- The wait starts at 5 seconds and doubles up to 5 minutes, give or take 20%. `Retry-After` is honoured, up to a day.
- A picture that has been retrying for longer than the destination allows is given up, after 1 hour unless you change it.
- The queue is on disk and survives restarts. It holds 200 pictures or 500 MB for each destination, then drops the oldest.

## Templates

The URL, the file name, header values and parameter values can have placeholders:

| Placeholder | Gives |
| --- | --- |
| `{date}` `{time}` | `2026-12-28` `14-35-00` |
| `{datetime:yyyy-MM-dd_HH-mm-ss}` | date and time in any format |
| `{width}` `{height}` `{resolution}` | `1920` `1080` `1920x1080` |
| `{camera}` `{format}` `{trigger}` | the camera's name, `jpg`, `timer` |
| `{counter}` `{id}` | a number that goes up with each snapshot, and its unique id |
| `{form.key}` | a field of the form |

`{{` and `}}` give plain brackets. A `/` in a folder's file name makes a subfolder.

Values can come from a barcode, so they can't do more than fill their place. In a URL they are percent-encoded, in a header they lose line breaks, and in a file name `/`, `\` and `:` become `-`, and leading dots go. The server part of a URL can't have placeholders. A queued picture keeps the values from when it was taken.

## Form

Turn it on in Settings, Form, and add text fields, toggles and choices. The picture is taken when the trigger fires, then the form opens with it. Saving sends the picture, and Escape discards it.

Return and Tab move to the next field, and Return on the last one saves, so a barcode reader that ends with either works. If a required field is empty, the form goes there instead. While it is open other triggers are skipped, and the history says so.

A text field can have a scan button that uses [BuBuCode](https://fermium.ltd.uk/apps/bubucode/). macOS asks once whether SnapAPI may control it.

The command line, the HTTP API, MCP and Apple events can give values. With every required field given, nobody is asked. Otherwise the form opens with the values filled in, and the call returns `waiting for form` at once.

## Secrets

Header values, parameter values, the query part of each URL and the local API's token are in the login Keychain, never in files or logs. They are tied to the server they were saved for, so editing `settings.json` can't send them elsewhere.

## Command line

The app has to be running. The command talks to it over a private socket, so it works with the HTTP API off.

    snapapi snap
    snapapi snap --value sku=4006381333931 --value checked=true
    snapapi status --json

`snapapi --help` lists the rest. Until there is a Homebrew cask, it is at `/Applications/SnapAPI.app/Contents/Helpers/snapapi`.

## HTTP API and MCP

Both are off by default, on 127.0.0.1:47350, and need the token from Settings, API. The address itself opens the docs, and `/openapi.json` has the description.

    curl -s -X POST -H "Authorization: Bearer $(snapapi token)" http://127.0.0.1:47350/v1/snap

With form values, send a JSON body like `{"values": {"sku": "4006381333931", "checked": true}}`. `scanned_text` puts a barcode in the first empty text field. The status lists the form's fields.

The MCP server at `/mcp` has the same calls as tools: `snap`, `status`, `list_destinations`, `get_settings`, `update_settings`, `save_destination`, `delete_destination`, `save_form_field` and `delete_form_field`.

The ones that change something need Let agents change settings, in Settings, API: off, for 45 minutes, or always. It covers the HTTP API too. Agents can set header and parameter values but never read them, can't change the token, the MCP switch or this permission, and a destination moved to another server loses its old values. If one value in a call is wrong, nothing changes.

The server, MCP and the docs page come from [fermium-api](https://github.com/Fermium/fermium-api), like in the other apps. Their default ports are 47311 for Peel Good Inc., 47320 for Wallboard, 47340 for Holler and 47350 here.

## Scripting

Everything in the menu, Settings and History can be scripted, from Script Editor, Shortcuts or JavaScript for Automation. Script Editor shows the whole dictionary with File, Open Dictionary. macOS asks once for each app that wants to control SnapAPI.

```applescript
tell application "SnapAPI"
	set r to take snapshot with values {sku:"4006381333931", checked:true}
	if state of r is "failed" then get problem of snapshot 1
end tell
```

```applescript
tell application "SnapAPI"
	set d to make new destination with properties {name:"Archive", folder path:"/Users/me/Pictures/Bench", image format:"AVIF"}
	set file name template of d to "{date}/{form.sku}"
	test destination d
	set interval of trigger "timer" to 600
	set enabled of trigger "timer" to true
end tell
```

```javascript
const app = Application("SnapAPI")
app.saveSnapshot({to: Path("/tmp/bench.png")})
app.snapshots.whose({state: "failed"})().map(s => s.problem())
```

- `take snapshot` returns the snapshot's `id` and its `state`: `sent`, `queued`, `waiting for form`, `skipped` or `failed`. It waits up to 20 seconds for the first try at every destination.
- `scanned text` puts a barcode in the first empty field marked Fill from BuBuCode, or else in the first empty text field.
- Header values, parameter values and tokens can be set but not read. `value set` tells whether there is one. When a script moves a destination to another server, its values are cleared.
- A form key that is also an AppleScript word needs bars, like `{|class|:"x"}`.

## Files

`~/Library/Application Support/SnapAPI` has `settings.json`, `logo.png`, `counter`, `queue` and `history`. The log is in `~/Library/Logs/SnapAPI`. `SNAPAPI_SUPPORT_DIR` moves the first one, for tests.

## Build

    swift test --disable-keychain
    scripts/build-app.sh

`--disable-keychain` stops SwiftPM from asking for a github.com password it doesn't need. The tests use drawn frames and a local server, never a camera.

`"build/SnapAPI.app/Contents/MacOS/SnapAPI" --snapshots <folder>` draws every screen offscreen. `SNAPAPI_SHOTS_PHOTO=<file>` uses a 16:9 photo as the camera picture. `--run-scripts <folder>` runs the scripts in a folder against a pretend app, with no camera, Keychain or windows. The tests use it.

- `Sources/SnapCore`: the pipeline, cron, the queue, the history and the command line, without windows or a camera
- `Sources/SnapAPIApp`: the app, the real camera, the HTTP API and MCP
- `Sources/snapapi`: the command
