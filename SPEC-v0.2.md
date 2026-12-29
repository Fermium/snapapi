# Cam to API: spec v0.2 (29 Dec 2026)

Adds to v0.1. "Asked" is Davide's request, "Choice" is mine and he can change it.

## 1. Save to a folder
- Asked: besides sending to APIs, images can be saved to a folder.
- Choice: a folder is a second kind of destination, next to URLs, with its own image format. Folder picker, file name template, subfolders allowed in the template. Never overwrite: add -2, -3. If the folder is missing or full, use the same drop or queue policy as URLs.

## 2. Templates
- Asked: file name and parameters use a template with curly brackets, for APIs and for the folder file name.
- Choice: placeholders {date} {time} {datetime:yyyy-MM-dd_HH-mm-ss} {width} {height} {resolution} {camera} {format} {trigger} {counter} {id}, and {form.<key>} for form fields. {{ and }} print brackets.
- Choice: usable in the URL, file name, extra parameters (name and value rows, sent as form fields, or as query parameters when the body is raw image bytes) and header values.
- Values can come from a barcode, so treat them as untrusted: percent-encode in URLs, strip line breaks in headers, remove path separators, leading dots and control characters in file names, and keep the result inside the chosen folder.
- The editor shows a live example of the result, offers the placeholders to insert, and marks unknown ones. An unknown placeholder can't be saved.
- A queued image keeps the values from when it was taken.

## 3. Data form (optional, off by default)
- Asked: when a trigger fires, a popup asks for data. Field types: text, Boolean as a toggle, multiple choice as radio buttons. Defaults. Values available in templates. Barcode reader friendly. Its own editor page.
- Choice: each field has a label, key, type, required, default value; choices have a list. Add, remove, reorder. Separate Form page in Settings.
- Choice: the picture is taken when the trigger fires, then the form opens with that picture shown small. Cancel or Escape discards it.
- Barcode reader friendly: the popup takes the keyboard and starts in the first text field. A reader that types and ends with Return or Tab moves to the next field; Return on the last field saves. If a required field is empty, go to it instead. Fast typing must not lose characters. Everything works without a mouse.
- Choice: only one form at a time. A trigger that fires while it is open is skipped and shown in History.
- Choice: CLI, HTTP API, MCP and Apple events can pass values. If every required field is given and valid, no popup. Otherwise the popup opens with the given values filled in. The call must not hang for ever: it returns "waiting for form" or times out.

## 4. BuBuCode (our barcode app, bundle and repo Fermium/bubucode)
- Asked: the two apps work together and can trigger each other. Apple events, not the command line.
- Contract, both apps scriptable with an sdef:
  - BuBuCode: `scan barcode [with timeout <seconds>]` starts a scan and returns a record {text, symbology}. Cancel and timeout are distinct errors. The result goes only to the caller and does not run BuBuCode's own On Scan action, so the apps can't trigger each other in a loop.
  - Cam to API: `take snapshot [with values <record>] [scanned text <text>]` returns an id and a state (sent, queued, waiting for form, skipped, failed). `scanned text` fills the first empty text field marked "Fill from BuBuCode", or the first empty text field if none is marked.
- In the Cam to API form, a text field can have a scan button that calls `scan barcode` and fills the field.
- In BuBuCode, On Scan gets a choice that calls `take snapshot` with the scanned text.
- Each app needs the Automation permission for the other (NSAppleEventsUsageDescription and the apple-events entitlement under hardened runtime). macOS asks once each way. If it is refused or the other app is missing, say so plainly and keep working. Never block the main thread while waiting.
- Use bundle identifiers, not names. Read them from the repos.

### Codes (agreed 29 Dec)
- BuBuCode, com.fermium.bubucode: class BuBu, ID Scan (sdef BuBuScan). Parameter `with timeout` TmOt, seconds. Reply record type `scan result` ScRs: `text` ctxt, `symbology` Symb, both text. Errors: cancelled -128, scan timeout -1712, already scanning 1001, permission missing 1002 (camera or screen recording, the message says which), other 1000. Each has a plain message.
- Cam to API, com.fermium.camtoapi: class CamA, ID Snap (sdef CamASnap). Parameters `with values` Valu (record), `scanned text` ScnT (text). Reply record type `snapshot result` SnRs: `id` 'ID  ' (two trailing spaces), `state` Stat, one of: sent, queued, waiting for form, skipped, failed. No picture possible: error 1000 with a plain message.
- `scan barcode` starts the camera scan only, so 1002 is about the camera. BuBuCode releases the camera before it replies or calls `take snapshot`, since both apps may use the same webcam.

## 5. Full Apple events support in both apps
- Asked: extensive Apple events in both apps, not only the two link commands.
- Rule: anything a person can do or read in the app's menu, Settings and History can be scripted, except secrets. The codes above stay as they are.
- Use a normal scripting dictionary with real objects and properties (application, elements, make, delete, count, exists, set), so Script Editor, Shortcuts' Run AppleScript and JavaScript for Automation all work.
- Cam to API: cameras and formats (list, current, set), crop, masks and logo (read, set), triggers (list, make, change, enable, delete), destinations, both URL and folder (same, plus test), templates (read, set, and a command that returns the filled-in result), form fields (same as triggers) and form on or off, queue (list, retry, clear), history (list, with id, date, state and error), take snapshot, and a snapshot to a file without sending it.
- BuBuCode: scan barcode, scan screen region as its own command, last scan and scan history if the app keeps one, cameras (list, current, set), every setting including On Scan, and make a barcode if the app can already do that. No new app features just to script them.
- Secrets: header values and tokens can be set by script but never read back. Reading returns whether one is set.
- Bad input gives a clear error and changes nothing. Commands that wait never block the app.
- Test each command and property through real Apple event dispatch, and compile sample scripts in AppleScript and JavaScript. README gets a short scripting section with examples.
