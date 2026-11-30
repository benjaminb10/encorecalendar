# Encore Calendar

A fast, native macOS calendar with continuous horizontal scrolling. Built in Swift (AppKit + SwiftUI), it shows the
calendars your Mac already syncs (Google, iCloud, Exchange…) through EventKit. No account, no server, no AI, no
subscription. Nothing leaves your Mac.

![Encore Calendar: days slide continuously](docs/scrolling.gif)

## Why

Web-based calendars are heavy: hundreds of MB of RAM and a noticeable wait to open. Encore Calendar draws the whole
time grid itself with Core Graphics. Measured on an Apple Silicon MacBook with a dense real-world calendar:

| | Encore Calendar |
|---|---|
| Memory at rest | about 70 to 76 MB |
| Drawing one frame while scrolling | 3.5 ms (median), about 114 frames per second |
| Cold start to a filled week | 0.45 to 0.8 s depending on system load |

Days slide continuously under two fingers instead of jumping week by week, then snap to the nearest day.
Events are loaded in date windows around what is on screen, never all at once.

![Encore Calendar, week view](docs/screenshot.png)

## Features

- Day, 2 to 6 days, week, rolling 7 days and month views; continuous horizontal scrolling; pinch to zoom the hours.
- Create events in one line of text, in French or English: `lunch with Sarah tomorrow at noon`,
  `call 30 min demain 9h30`, `dej Marc jeudi 13h`. Or drag on the grid.
- Drag and drop, resize, duplicate (⌥-drag or ⌘D), delete, full undo and redo (⌘Z, ⇧⌘Z).
- Detail panel: time, location, notes, alert, recurrence ("this event" or "all following"), attendees and their answers.
- Video calls: Google Meet, Zoom, Teams, Webex, Whereby and more are detected; one-click "Join".
- Menu bar: next meeting with a countdown, join in one click, notification just before each event.
- Availability mode: select free slots on the grid and copy them as ready-to-send text (French or English).
- Command palette (⌘K), search (/), go to date (G), keyboard shortcuts in the spirit of Notion Calendar (press ?).
- Several time zones side by side, week numbers, French public holidays, light and dark mode, open at login.
- Soft colour palette: each calendar colour is mapped to a calm tint with readable text.

The interface is in French for now.

## Install

Download the notarized app from [Releases](../../releases), unzip it, and move **Encore Calendar.app** to your
Applications folder. On first launch macOS asks for access to your calendars.

Requires macOS 14 or later on Apple Silicon.

## Build from source

```sh
./build.sh            # builds "build/Encore Calendar.app"
INSTALL=1 ./build.sh  # also copies it to ~/Applications
```

Only the Xcode command line tools are needed (no Xcode project). The script signs with the first "Developer ID
Application" identity in your keychain, or ad hoc if there is none.

Self-tests:

```sh
APP="build/Encore Calendar.app/Contents/MacOS/EncoreCalendar"
"$APP" --selftest                       # one-line event parser (22 cases)
open -n "build/Encore Calendar.app" --args --selftest-ek --quit-after-test   # EventKit writes and undo
open -n "build/Encore Calendar.app" --args --bench --quit-after-bench        # startup, memory, frame times
```

`--selftest-ek` only writes to a local calendar named "Test calendrier maison", which it creates if needed. With
`--test-mode`, the app refuses to write to any other calendar.

## Known limitations

- EventKit has no public API to answer an invitation. Encore Calendar tries the property Apple's Calendar app uses,
  and otherwise opens the event in Calendar.
- "Add a Google Meet link" opens meet.new; the link you copy is added to the event automatically. Creating it
  directly would need the Google API, which this app deliberately does not use.
- Custom recurrence rules are shown but can only be edited with the presets.

## En français

Encore Calendar est un calendrier Mac natif, rapide et léger, qui remplace Notion Calendar. Il affiche les agendas que
macOS synchronise déjà (Google, iCloud…) : aucun compte à connecter, rien ne quitte le Mac. Les jours défilent en
continu au trackpad, on crée un événement en une ligne (« dej Marc jeudi 13h »), on rejoint une visio d'un clic depuis
la barre de menus, et on copie ses disponibilités en texte prêt à envoyer. L'interface est en français.

## License

MIT, see [LICENSE](LICENSE).
