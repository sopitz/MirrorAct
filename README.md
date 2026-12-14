<p align="center"><img src="docs/icon.png" width="128" alt="MirrorAct icon"></p>

# MirrorAct

Mirror, frame and record your iPhone, iPad or Android phone on your Mac – over a cable or wirelessly.
Open source, no telemetry: everything stays on your Mac unless you choose an online service for
translating or let a program in through the remote API.

*Deutsch: [README.de.md](README.de.md)*

<p align="center"><img src="docs/mirror.jpg" width="800" alt="MirrorAct mirroring an iPhone, with the tool rail and the style panel"></p>

## Why

Apple's *iPhone Mirroring* is not available in the EU; Apple cites the Digital Markets Act.
MirrorAct is named after that gap. It shows the screen of your iPhone, iPad or Android phone on
your Mac in a device frame – for demos, presentations, screenshots and screen recordings. Android
phones and, with a small test agent, iPhones and iPads can also be controlled with mouse and
keyboard – and, through the experimental remote API, by scripts and AI agents such as Claude Code.

## Get started

### 1. Install

With [Homebrew](https://brew.sh):

```bash
brew install --cask sopitz/tap/mirroract
```

Or download `MirrorAct-<version>.zip` from [Releases](https://github.com/sopitz/MirrorAct/releases),
unzip it and move MirrorAct to Applications. MirrorAct needs macOS 15 or later on a Mac with Apple
silicon. It is signed with a Developer ID and notarized by Apple. Update with
`brew upgrade --cask mirroract`.

### 2. Connect a device

Open MirrorAct. The start window shows your devices, the code for wireless mirroring and a guide
for connecting a device.

- **iPhone or iPad by cable:** connect and unlock the device, confirm "Trust This Computer", then click it in the start window. On first use, macOS asks for camera access – that is how macOS provides the device screen.
- **iPhone or iPad wirelessly:** on the device, open Control Center → Screen Mirroring → "MirrorAct". The first time, enter the code shown in the start window. If "MirrorAct" does not appear, turn on AirPlay Receiver in macOS (General → AirDrop & Handoff).
- **Android phone:** MirrorAct needs adb, from Homebrew (`brew install android-platform-tools`) or from the Android SDK (`~/Library/Android/sdk`). Turn on USB debugging once (Settings → About phone → tap "Build number" seven times, then Settings → Developer options → USB debugging), connect the phone, tap "Allow" on the phone and click it in the start window. For Wi-Fi, right-click the phone in the start window → "Use Wi-Fi Instead of Cable" and then unplug the cable – an open window continues over Wi-Fi – or pair it without a cable under Connect a Device → Android (Android 11 or later).

**Menu bar instead of the Dock:** turn on "Show in the menu bar instead of the Dock" under
Settings → General → Menu bar. MirrorAct then starts without a window and without a Dock icon and
keeps your devices, the AirPlay name and the code in a panel under its menu bar icon; from there
you mirror a device or open the start window, the editor and Settings. The mirror windows keep
their tool rail and right-click menu. With "Show the Dock icon while a window is open", the Dock
icon and the menus come back while a MirrorAct window is open, so ⌘-Tab and the Device menu work
for the mirror windows. On macOS 27 (checked up to 27.2) an app that has left the Dock can't come
back while it runs: there this option has no effect, and turning menu bar mode off takes effect
after a restart.

### 3. Frame, capture, present

The mirror window shows only the device in its frame. Move the mouse over it and a tool rail
appears next to it; right-click shows every function.

- Drag the device to move the window, and drag its outline to resize it, at any edge or corner. A pinch on the trackpad and ⌘+ / ⌘− resize it too. The device keeps its shape, and each device's window opens again at the size and in the place where you left it.
- ⌘S takes a screenshot, ⌘R starts and stops a recording. Drag screenshots straight out of the window.
- ⌘K opens the style panel: size, frame color, background, padding, shadow, aspect ratio.
- ⌃⌘F presents the device full screen on your background. Esc, ⌃⌘F again or "Exit Presentation" at the top left end it; the button shows up when you move the mouse.
- ⌘E opens the editor, for screenshots and recordings you already have.

## Screenshots

| Start window | Editor |
|---|---|
| <img src="docs/start-window.jpg" alt="Start window with device cards, wireless code and connect guide"> | <img src="docs/editor.jpg" alt="Editor framing a screenshot on a gradient in 16:9"> |

**Result:** a framed screenshot on a gradient, exported from the mirror window

<img src="docs/framed.jpg" width="800" alt="Framed iPhone screenshot on a blue gradient">

**Menu bar mode:** the devices, the AirPlay name and the code under the menu bar icon

<img src="docs/menu-bar.jpg" width="800" alt="MirrorAct's panel under its menu bar icon, with three devices, the code for wireless mirroring and the commands">

**iPhone Duo:** the frame follows the phone when it is folded or unfolded

| Closed | Open |
|---|---|
| <img src="docs/iphone-duo-closed.jpg" alt="iPhone Duo closed, framed on a blue gradient, with the hinge on the left"> | <img src="docs/iphone-duo-open.jpg" alt="iPhone Duo open, framed on a blue gradient"> |

**Translate** (experimental): an Android phone whose Settings app is in German, shown in English

<img src="docs/translate.jpg" width="800" alt="MirrorAct mirroring an Android phone whose Settings app is in German, shown in English with Translate on, next to the tool rail and the style panel">

## Features

- **Cable (USB):** captures the screen the way QuickTime does (CoreMediaIO, AVFoundation). Lowest latency, with audio.
- **Wireless:** built-in AirPlay screen mirroring receiver. Decoding with VideoToolbox without buffering, audio included. Besides the local network it also advertises itself over AWDL (Apple's peer-to-peer Wi-Fi), so it works when the router does not forward Bonjour.
- **Android:** over USB debugging, by cable or Wi-Fi, with the [scrcpy](https://github.com/Genymobile/scrcpy) server on the phone: video decoded without buffering, sound from Android 11, control with mouse, trackpad and keyboard, clipboard in both directions; see [Controlling an Android phone](#controlling-an-android-phone).
- **iPhone and iPad control** (optional, for developers): mouse, trackpad and keyboard through a test agent on the device (WebDriverAgent), by cable or wirelessly; see [Controlling an iPhone or iPad](#controlling-an-iphone-or-ipad).
- **Device frames** drawn for each model: notch, Dynamic Island, home button, iPad, iPhone Duo closed and open, Android with punch-hole camera (position and corner radius read from the phone), portrait and landscape. Seven frame colors.
- **Window without chrome:** only the device on your desktop. A tool rail appears next to it on hover: Record, Photo, Sound, On Top, Full Screen, Style, and with experimental features on also Text and Translate. Right-click shows every function.
- **Any size, any place:** drag the device's outline, at any edge or corner, and the window gets larger or smaller like any other window: the device keeps its shape, and the opposite side or corner stays where it is. A pinch on the trackpad, ⌘+ and ⌘− resize it too, from a quarter of the device's size in points to three times that. An app that snaps windows into a half or a quarter of the display gets the largest device that fits there: the window is as wide or as high as that part of the display, not both. MirrorAct remembers the size and the place of each device's window and opens it there the next time; a window you never moved or resized is fitted to the display and centered.
- **Menu bar mode** (optional): MirrorAct in the menu bar instead of the Dock, with the devices, the AirPlay name and the code in a panel; if you like, with the Dock icon while one of its windows is open.
- **Keep on top** (⌘T): the mirror window floats above other windows. With "Also above full-screen apps" (Settings → General, the Device menu or right-click) it also shows on every desktop and above other apps in full screen; clicking it then no longer brings MirrorAct to the front.
- **Style panel:** size (life-size, pixel-perfect, point-perfect, fit), frame on/off, frame color, background (transparent, gradients, color, image), padding, shadow, aspect ratio (1:1, 16:9, 9:16, 4:3).
- **Screenshots and recordings** with or without frame and background. Transparent backgrounds produce PNG or HEVC with alpha for Keynote and video editors, otherwise H.264. Drag screenshots straight out of the window.
- **Text on the screen** (experimental, off until you turn on "Experimental features" under Settings → General): "Text" copies the text on the device screen to the clipboard (Apple's Vision, on your Mac). "Translate" shows the screen in another language, in place and while you scroll, in screenshots, recordings and the presentation too. It translates on your Mac (Apple's Translation framework) or with a language model service and your own API key (OpenAI, Anthropic, Google Gemini, Mistral, xAI, DeepSeek, Groq, OpenRouter, Azure OpenAI, Ollama, LM Studio or any OpenAI-compatible server); see [Copying and translating text](#copying-and-translating-text).
- **Remote control (API and MCP)** (experimental, off until you turn on "Experimental features" under Settings → General and the API under Settings → Remote): programs and AI agents such as Claude Code see and control the mirrored devices – screenshots, taps, swipes, scrolling, typing, buttons, the text and the UI elements on the screen, recordings – through a REST API or as an MCP server, with a token you hand them; see [Remote control (API and MCP)](#remote-control-api-and-mcp).
- **Presentation mode:** device centered on your background, full screen, without Dock; the menu bar slides in at the top edge. End it with Esc, ⌃⌘F or "Exit Presentation" at the top left.
- **Editor:** frame existing screenshots and screen recordings afterwards, trim videos, two screenshots as a **duo** (side by side, staggered, tilted, perspective).
- **Shortcuts:** "Frame screenshot" (usable as a Finder Quick Action), "Screenshot from iPhone", "Start or stop recording".

The user interface is available in English, German, and Simplified Chinese (translated by [Yuge](https://github.com/yuge-hk)). Choose a language under Settings → General (System language, English, Deutsch, 简体中文).

## Keyboard and settings

⌘R record, ⌘S screenshot, ⇧⌘C copy screenshot, ⌘K style panel, ⌃⌘F present, ⌘T keep on top,
⌘1 life-size, ⌘2 pixel-perfect, ⌘0 point-perfect, ⌘9 fit to screen, ⌘+ larger, ⌘− smaller,
⌘E editor; with experimental features on also ⌥⌘T copy text and ⇧⌘T translate. While the remote
API is on, Device → Stop Remote Control (also in the context menu) turns it off.

Settings live under MirrorAct → Settings (in menu bar mode in the panel of the menu bar icon),
the log in `~/Library/Logs/MirrorAct.log`.

## Copying and translating text

"Text" and "Translate" are experimental: they are still being tried out and can go wrong (see "Good
to know" below). They stay hidden until you turn on "Experimental features" under Settings →
General; then they show in the tool rail, in the menus and as the tab "Text" in the settings.
Turning the setting off hides them again and turns "Translate" off in every window.

"Text" (⌥⌘T) copies the text on the device screen to the clipboard, one paragraph per line: the
device's own text, also while "Translate" is on. "Translate" (⇧⌘T) shows the screen in another
language until you turn it off: the translation is drawn over the text, in the size of the text it
replaces, stays on it while you scroll, and shows in screenshots, recordings and the presentation
too. Both are in the tool rail, and in the context menu and the Device menu as "Copy Text on Screen"
and "Translate Text on Screen". Both leave out the status bar, in landscape too, and a sign such as
"€" or "#" set far apart in front of its text. On an Android phone, Translate also leaves the
on-screen keyboard as it is (its keys, the strip of suggestions above them and the row below them),
while what you type into a field and the page above the keyboard are translated; Text copies what
the keyboard shows too. Under Settings → Text:

- **Translate into:** the system language or another one from the list. Where a language comes in
  several forms, the list names the region, such as "German (Switzerland)" or "English (United
  Kingdom)", and the form you choose is used. With "System language", "This Mac" uses a form of
  your language that it can translate into, preferably one already on the Mac.
- **Translate with:** "This Mac (Apple)" or "Language model service (own API key)", described
  below.
- **This Mac (Apple):** Apple's Translation framework, on your Mac and free of charge. The first
  time a pair of languages is needed, macOS shows a panel that lists both with a download button
  each: download them there and close the panel with Done. Meanwhile the mirror window says what it
  waits for, and translating starts by itself once the languages are on the Mac; a download can
  take a minute or more. If the languages are still missing 20 seconds after the panel was closed,
  the window says that they "aren’t on this Mac yet": wait if they are still downloading, otherwise
  turn "Translate" off and on to bring the question back. Turning "Translate" off also closes an
  open panel, unless another mirror window is translating the same languages. macOS is asked about
  one pair at a time, and only when a fair amount of the text on the screen is in the language: a
  name, a serial number or a single word alone never brings up the question. Single words and
  short labels may come out wrong or odd, or differently from one screen to the next ("Airplane
  mode" on one, "Flight mode" on another). Some languages and regional forms, marked in the list,
  need Apple Intelligence; MirrorAct says so when it is off or this Mac does not support it. If the
  language you translate into needs it, "Translate" turns off; text in a language that needs it
  stays as it is.
- **Language model service (own API key):** choose the service, enter your API key ("Get a key"
  opens the service's page for one) and a model; Test translates "Hello" with them. Without an
  address, an API key the service needs, or a model, "Translate" does not turn on, and the window
  says what to enter first. The service may charge your account for each request, and the more new
  text comes into view while "Translate" is on, the more it costs. Address and Model take effect
  when you press Return or leave the field; a model chosen from Models takes effect at once. Save
  or Return stores the API key in your keychain, and so does a Test that works. If the model takes
  longer than a minute to answer (five minutes for a server at an address on your Mac or in your
  network), MirrorAct says so and sends fewer texts per request. If the service reports errors or
  cannot be reached, MirrorAct tries again after 5, 10, 20 and 40 seconds and then every minute;
  the mirror window names the error and, once the wait is a minute, when it tries again. Once the
  service answers again, the screen is translated with the next try, so up to a minute later, and
  turning "Translate" off and on tries at once. A pause the service asks for (too many requests) is
  kept, up to 15 minutes. If the model answers in a form MirrorAct cannot use, the window says so
  and suggests another model; "Translate" stays on and tries again after the same waits, starting
  with a single text, until the model answers properly. "Translate" turns off when the API key is
  not accepted or may not be used for this, the account has no credit left, the model or the
  address is wrong, or the model declines everything it is asked to translate.
- **A server of your own** (Ollama, LM Studio or Custom): plain `http://` works for this Mac
  (`localhost`, `127.0.0.1`), for private IP addresses (`192.168.…`, `10.…`, `172.16.…` to
  `172.31.…`), `.local` names and names without a dot; any other address needs `https://`. An
  address typed without `http://` or `https://` gets `http://` for these and `https://` for any
  other name. MirrorAct does not follow redirects, so enter the address the server answers at. When
  a server at an address on this Mac or in your network has not answered for 20 seconds, the
  mirror window says so ("no answer for 20 s – is the model still loading?") until the answer
  comes. Once the model has answered, the window waits twice as long as the slowest answer so far,
  and at least 20 seconds, before it says so. Turning "Translate" off and on sends the texts again.

**What macOS asks.** With "This Mac", macOS asks before it downloads a pair of languages, which
takes several hundred megabytes on the Mac. For a server on another computer in your network,
macOS asks whether MirrorAct may connect to devices on your local network, if it has not asked
before; allow it, then or later under System Settings → Privacy & Security → Local Network. If
macOS asks whether MirrorAct may use the API key in your keychain, allow it; otherwise the mirror
window asks you to store the key again.

Text and Translate work paragraph by paragraph. The title of a list entry and the gray line under
it (in settings, for example) count as separate paragraphs: Text copies them on separate lines,
and Translate translates them separately. A colored line, such as a link or an @mention, stays
part of its paragraph, and so does a colored status under a title, such as a green "Connected",
unless it lies farther away or is clearly smaller. The title of a bar and a row of the page right
under it count as separate paragraphs when the bar is shaded differently from the page.

**Good to know:**

- Text copies everything it reads, so the icon of a list row can come along as a stray letter or
  two. Translate leaves such icons alone, and with them a short word in their place, such as a
  weekday in front of two lines of opening hours or the initials in an avatar, which stays
  untranslated. A short word set apart in a column of its own beside its text, such as a quantity
  in front of an item, is copied on a line of its own and translated on its own.
- With "This Mac", a single word in the device's language among text already in your language may
  stay as it is: one word alone does not tell its language.
- When a number changes in a line or a paragraph, such as a counter or a storage summary, its
  translation disappears for a moment until it has been read and translated again, instead of
  showing the old number. A number that changes every second, such as a countdown, therefore shows
  untranslated for a moment after each change, and its last value is translated once it stops; one
  that changes faster shows untranslated much of the time. With a language model service each value
  that is read is sent to be translated. When a line holds two numbers that change at different
  times, or a number sits right beside a blinking cursor, the translation can show the previous
  number for up to about a second after a change, now and then for several changes in a row; so can
  a number that changes on a page that has just slid in sideways. On a blurry picture or in small
  text, a digit that changes into one that looks alike (15 into 18) can keep the old translation for
  two or three seconds. In a list whose rows differ only by a number, translations can vanish while
  the list scrolls fast, or a row's translation can lie over a neighboring row for about a second;
  once the list stops, they are right again.
- Once the screen has come to rest, it is read a few more times and then not again until something
  on it changes; a blinking cursor in a text field costs a few readings and then no more. What keeps
  changing keeps the Mac reading that part of the screen: a clock with seconds about once a second,
  a countdown that ticks every second one to two times a second, a progress bar that fills several
  times a second, and a cursor that fades in and out, as on an iPhone or iPad, many times a minute.
- Text over a playing video, such as subtitles, is not translated while the video plays, and text
  that keeps moving by itself, such as a ticker or a carousel, may stay untranslated while it
  moves; a ticker that never stops keeps the Mac busy (about half a processor core) for as long as
  it runs.
- Text that changes while the screen moves gets its new translation once the screen comes to rest.
  A line that a bar or the edge of the screen cuts off is translated once all of it shows, or,
  under a bar that stays, as far as it shows once the screen rests; "Text" leaves out a line cut
  off at the top or bottom edge of the screen. When a sheet slides away, a line it covered can stay
  untranslated until the page moves, and so can the first paragraph under a title bar after the
  page was pulled past its top end.
- The lines an on-screen keyboard covered are translated about a second after it has gone; now and
  then a line or two of them stay untranslated. While you type into a search field, what you typed
  can stay untranslated, also after the keyboard has closed, or the field can keep the translation
  of what it showed before beside the new letters. A keyboard's page of digits and symbols and a
  floating keyboard are not recognized as a keyboard, so their suggestions can be translated.
- Now and then, after fast scrolling, a paragraph stays translated line by line or in pieces until
  the page moves.
- While a side panel or drawer covers part of a page, the ends of words that show beside it may be
  translated as small labels, and a line half hidden behind a bar can come out as a few garbled
  letters in Text and in Translate.
- A translation that does not fit in the place of its text is set smaller, and one that still
  does not fit ends with an ellipsis. A short label can also come out a little smaller than the
  text beside it.
- In very small text, such as a phone mirrored at a low resolution, a bold, an all-caps or an
  Arabic line may be taken apart from the rest of its paragraph: Translate translates it on its
  own, and Text copies it on a line of its own.
- Now and then a row stays untranslated on a still screen: after some changes to another screen,
  such as to the next page of settings, the lowest row just above the bottom edge or another row,
  and sometimes several rows; in a list of search results once the keyboard has closed, above all
  rows that changed while you typed; and after a list was flung or scrolled fast, a row at its top
  or bottom edge, a floating button or a label of a tab bar, of which only a narrow strip of
  translation may show over the word. Scrolling a little, or turning "Translate" off and on, has it
  read and translated again.

When the device disconnects, "Translate" turns off; turn it on again. When MirrorAct itself moves
an Android window to the other connection (the cable unplugged while Wi-Fi is there or the other
way round, or "Use Wi-Fi Instead of Cable"), "Translate" goes on again if the new picture arrives
within 10 seconds and stays off otherwise; the window says which, and pressing "Translate"
meanwhile keeps it off.

## Controlling an Android phone

As soon as an Android phone is mirrored, the mirror window controls it:

<p align="center"><img src="docs/android.jpg" width="800" alt="MirrorAct mirroring an Android phone, with Back, Home and Recent Apps in the tool rail"></p>

- click: tap, drag: swipe (the finger follows the mouse live)
- ⌘-drag or a drag on the frame moves the window, and the outline of the frame resizes it. With the frame hidden, the edges of the screen belong to the phone, where its own gestures begin, and the corners resize the window.
- trackpad or mouse wheel: scroll, middle click: Home
- typing goes to the phone, including umlauts and other characters; Esc is Back, ⌘V pastes the Mac clipboard, text copied on the phone lands in the Mac clipboard
- Back, Home and Recent Apps are in the tool rail, in the order and look of the phone's navigation bar (Samsung: Recent Apps, Home, Back); notifications, volume, screen on/off and rotation in the context menu

Nothing is installed permanently: while mirroring, the scrcpy server runs from a temporary file on
the phone and ends when the window is closed. Sound needs Android 11 or later and plays on the Mac
instead of the phone. Apps that protect their content (banking, streaming) stay black.

## Controlling an iPhone or iPad

Optional, for developers: with a small test agent on the device, MirrorAct passes clicks, drags,
scrolling and typing on to the iPhone or iPad. iOS allows this only for UI tests, so MirrorAct
does it the way Xcode automates apps: [WebDriverAgent](https://github.com/appium/WebDriverAgent)
(from the Appium project) runs as a UI test on the device, started with `xcodebuild`.

You need:

- Xcode in a version that supports the iOS version of the device
- an Apple developer team (a free Apple ID works too, but its signature expires after 7 days)
- on the device: **Developer Mode** (Settings → Privacy & Security → Developer Mode; the device restarts) and, afterwards, **Enable UI Automation** under Settings → Developer

Clone this repository, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and enter
your team ID as `DEVELOPMENT_TEAM`. Then build the agent once (again after a change of team or
Xcode version). This works with MirrorAct from Homebrew too; it needs only Xcode, not the packages
for building MirrorAct itself:

```bash
scripts/build-agent.sh
```

It is signed with your team and placed in `~/Library/Application Support/MirrorAct/Agent`. If the
device is not yet registered with your team, connect it and pass its identifier from Xcode →
Devices and Simulators: `scripts/build-agent.sh --device <UDID>`.

Control starts by itself as soon as the device connects; starting the agent on the device takes a
few seconds. If it cannot start, for example because the device is locked, the **Control** button
stays in the tool rail; clicking it (or Device → Control Device, ⌥⌘C) checks again and says what is
missing. To start control only when you want, turn off "Start control when a device connects" under
MirrorAct → Settings → General; the remote API still starts it when one of its tools needs it.
After you turn control off or close the window, the agent keeps running on the device for five
minutes, so control is back at once; quitting MirrorAct stops it. When a wireless connection ends
(on the device, with **Disconnect** or by closing the window), the agent stops right away. Then:

- click: tap, hold: long press, drag: swipe
- ⌘-drag or a drag on the frame moves the window, and the outline of the frame resizes it. With the frame hidden, the edges of the screen belong to the device, where its own gestures begin, and the corners resize the window.
- trackpad or mouse wheel: scroll (iOS adds the momentum itself)
- typing goes to the active text field, ⌘V types the text from the Mac clipboard
- Home, App Switcher, Notification Center, volume and lock are in the tool rail and the context menu

This works over the cable and wirelessly; MirrorAct reaches the agent through usbmuxd (like Xcode)
or over the local network. Gestures are sent when you release the mouse button, so the finger does
not follow the mouse live. A device with a passcode cannot be unlocked this way. The output of
`xcodebuild` is in `~/Library/Logs/MirrorAct-Agent.log`.

## Remote control (API and MCP)

Experimental: scripts, tools and AI agents such as Claude Code see and control the mirrored
devices over HTTP, either as REST calls or as the tools of an MCP server. Both offer the same
tools, so an agent can open a device, take a screenshot, tap what it sees, type and check the
result, while you watch it happen in the mirror window.

<p align="center"><img src="docs/remote-settings.jpg" width="600" alt="Settings → Remote with the remote API turned on for this Mac, the masked token and the buttons that copy the setup for Claude Code and curl"></p>

**Turning it on.** Turn on "Experimental features" under Settings → General, then "Allow remote
control (API and MCP)" under Settings → Remote. The line below says where MirrorAct listens (port
8790 unless you change it) or why it cannot, for example because another program uses the port.
The first time, MirrorAct makes a token: a long random string starting with `mirroract_`, kept in
your keychain and nowhere else. Every request must send it as `Authorization: Bearer <token>`.
Show displays it and Copy copies it; New Token replaces it, after which every client needs the new
one. "Copy
Command" copies the setup for Claude Code and "Copy Example" a first curl call, both with the
token.

**Whoever has the token can control every mirrored device**: tap, type, read the screen and record
it. Keep it secret, and make a new one if it got out. Turning the API off, or Device → Stop Remote
Control, closes the port at once, and input that is still waiting is not played.

**Only this Mac, or the network.** By default only programs on this Mac can connect (127.0.0.1 and
::1). With "Reachable from other devices in the network" on, MirrorAct listens on every network
interface, and other computers in your network that have the token can connect; the settings list
the addresses. The connection is plain HTTP, so the token travels unencrypted: use this only in a
network you trust. macOS may ask whether MirrorAct may accept incoming connections or use the local
network; allow it for this.

**From outside your network**, use a tunnel that adds HTTPS, and leave "Reachable from other
devices in the network" off:

- [Tailscale](https://tailscale.com): `tailscale serve --bg 8790` makes the API reachable as
  `https://<your-mac>.<tailnet>.ts.net` for your own devices in your tailnet.
- [Cloudflare Tunnel](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/):
  `cloudflared tunnel --url http://127.0.0.1:8790` gives a public HTTPS address for a quick try;
  for lasting use a named tunnel, ideally behind Cloudflare Access. On the internet, the token is
  all that stands between strangers and your devices.

Never forward the port on your router: the token would cross the internet in plain text. Behind a
tunnel every request comes from 127.0.0.1, so ten requests with a wrong token within a minute, from
anyone, block every request without the right token for a minute; clients with the right token
are not affected.

### Tools

`{device}` is an id from `list_devices`, or `current` while exactly one device is mirrored (an MCP
client may then leave `device` out).

| Tool | REST | What it does |
|---|---|---|
| `list_devices` | `GET /v1/devices` | The devices MirrorAct mirrors or can open: id, name, platform, connection, state, control, screen size, buttons |
| `open_device` | `POST /v1/devices/{device}/open` | Mirrors a connected iPhone or iPad on a cable, or an Android phone, and waits until its picture is live |
| `close_device` | `POST /v1/devices/{device}/close` | Closes the mirror window |
| `screenshot` | `GET /v1/devices/{device}/screenshot` | The screen as JPEG (`format=png` for PNG, `size=full` for the full resolution, `deviceFrame=true` with frame and background) |
| `tap` | `POST /v1/devices/{device}/tap` | Taps at `x`, `y`, or on the visible `text`; a `duration` of 0.5 s or more is a long press |
| `swipe` | `POST /v1/devices/{device}/swipe` | Moves a finger from `fromX`, `fromY` to `toX`, `toY` in `duration` seconds |
| `scroll` | `POST /v1/devices/{device}/scroll` | Scrolls calmly in `direction` (up, down, left, right) by `amount` of the screen |
| `type_text` | `POST /v1/devices/{device}/type` | Types `text` into the focused field; `submit` presses Return afterwards |
| `press_key` | `POST /v1/devices/{device}/key` | Presses return, backspace, delete or tab, `count` times |
| `press_button` | `POST /v1/devices/{device}/button` | Home, back, recents, notifications, volume, power or rotate, as far as the device has them |
| `read_text` | `GET /v1/devices/{device}/text` | The text on the screen, line by line with its position (text recognition on the Mac) |
| `ui_tree` | `GET /v1/devices/{device}/ui` | The elements on the screen from the accessibility hierarchy: type, label, value, id, position |
| `start_recording` | `POST /v1/devices/{device}/recording/start` | Starts a screen recording on the Mac, framed as set in MirrorAct |
| `stop_recording` | `POST /v1/devices/{device}/recording/stop` | Stops it and returns the path of the file on the Mac's desktop |

**Positions** are pixels of the picture `screenshot` returns by default, (0, 0) at the top left; it
is the device's screen scaled down to at most 1568 pixels on the long side and about 1.15
megapixels, so that a language model's positions fit the picture it was shown. `list_devices`
names the size. With `normalized=true`, positions are fractions from 0 to 1 instead. A screenshot,
`read_text` and `ui_tree` wait until the screen shows the result of the last input.

### REST

Arguments go in the query, as a form (`curl -d`) or as JSON. Errors come with their HTTP status
and `{"error": {"kind": …, "message": …}}`; `GET /v1` lists every route.

```bash
TOKEN=mirroract_…   # from Settings → Remote
API=http://127.0.0.1:8790/v1

curl -H "Authorization: Bearer $TOKEN" $API/devices
curl -H "Authorization: Bearer $TOKEN" -o screen.jpg $API/devices/current/screenshot
curl -H "Authorization: Bearer $TOKEN" -d x=200 -d y=640 $API/devices/current/tap
curl -H "Authorization: Bearer $TOKEN" -d text=Settings $API/devices/current/tap
curl -H "Authorization: Bearer $TOKEN" --data-urlencode "text=Hello from the Mac" -d submit=true $API/devices/current/type
```

### MCP

The MCP server is at `http://127.0.0.1:8790/mcp` (Streamable HTTP, without sessions). Claude Code
adds it with the command "Copy Command" copies:

```bash
claude mcp add --transport http mirroract http://127.0.0.1:8790/mcp --header "Authorization: Bearer <token>"
```

Other clients that speak Streamable HTTP get the same address and the header
`Authorization: Bearer <token>`; MirrorAct does not offer OAuth, so the header has to be set in the
client's configuration. A client that only starts local programs (stdio) can reach it through a bridge such as
[mcp-remote](https://www.npmjs.com/package/mcp-remote), given the address and the header.

### Good to know

- **iPhone and iPad** can be controlled through the API only with the control agent set up (see
  [Controlling an iPhone or iPad](#controlling-an-iphone-or-ipad)); screenshots, `read_text` and
  `list_devices` work without it. The API starts control by itself when a tool needs it, also with
  "Start control when a device connects" turned off; the first start can take up to a minute. If it
  fails, the call answers with the reason and the mirror window shows it as a notice, not as an
  alert. `open_device` opens an iPhone or iPad on a cable once MirrorAct has camera and
  microphone access (open it once yourself and allow both); over AirPlay, start Screen Mirroring on the device.
- **Android:** `type_text` types plain ASCII text directly; other text (umlauts, emoji, other
  scripts) goes through the phone's clipboard, which it replaces.
- **In the mirror window**, a small badge "Remote control" shows for ten seconds after a program
  acted on the device. A device opened through the API gets its window without MirrorAct taking
  the keyboard from the app you work in.
- Requests from web pages and browsers (recognized by their `Origin` and `Sec-Fetch-*` headers) are
  refused, so a page in your browser cannot reach the API. After ten requests with a missing or
  wrong token within a minute, that address gets 429 for a minute on every request without the
  right token; a client with the right token is never locked out.
- MirrorAct serves at most 32 connections at once, at most 8 of them from one other computer, and
  a new connection must send its first request within 10 seconds. A call stops when its client
  closes the connection, for example after a timeout of its own.
- Recordings land on the Mac's desktop, like ⌘R. Every call is written to the log
  (`~/Library/Logs/MirrorAct.log`), without the token and without text from the screen; refused requests at most once a minute per
  address and reason.

## Privacy

MirrorAct works locally and has no telemetry. It sends no data anywhere unless you choose a
language model service for "Translate" (see below) or a program asks for it through the remote API.
Network access is limited to the AirPlay receiver on your local network and over AWDL, to adb for
Android phones (by cable, or on your local network when you use Wi-Fi), while you control an iPhone
or iPad to the agent on that device, to that service, and, while the remote API is on, to the
programs that connect to it.

Text recognition runs on your Mac, and "Text" only copies to the clipboard. "Translate" runs on
your Mac too by default ("This Mac"): nothing of the screen leaves it, and macOS downloads the
languages from Apple after you agree. Only if you choose a language model service under Settings →
Text is the text recognized on the screen sent to that service – the text, not the picture – with
your own API key and only while "Translate" is on; when you turn it on with a service outside your
network, the mirror window says where the text goes. What the service does with it is up to its
terms. Test sends the word "Hello", and Load the list asks the service for its models. A server of
your own at an address on your Mac or in your network (Ollama, LM Studio, Custom) keeps the text
there. The API key stays in your keychain and goes only to that service, with its requests.

The remote API is off until you turn it on. Then MirrorAct answers programs on your Mac – or, if
you allow it, in your network – that send the token, and hands them what they ask for: the device
list, screenshots, the text and the UI elements on the screen, and the paths of recordings, which
stay on your Mac. MirrorAct sends nothing on its own; what a client does with what it gets is up to
the client, and an AI agent passes it on to its model provider. The token stays in your keychain.

## Legal

MirrorAct is not affiliated with, endorsed or sponsored by Apple Inc. iPhone, iPad, AirPlay and
macOS are trademarks of Apple Inc. The wireless receiver uses the independent AirPlay
implementation of the [UxPlay](https://github.com/FDH2/UxPlay) project. Protected content (for
example from streaming apps) is blocked by iOS and cannot be mirrored.

Android is a trademark of Google LLC; MirrorAct is not affiliated with Google. Android mirroring
uses the server of the [scrcpy](https://github.com/Genymobile/scrcpy) project by Genymobile.

## Feedback and contributing

Found a bug or missing something? Open an [issue](https://github.com/sopitz/MirrorAct/issues).
To build MirrorAct yourself or work on it – build from source, code structure, branches and
releases – see [CONTRIBUTING.md](CONTRIBUTING.md).

## Support

MirrorAct is free. If it saves you time, you can [buy me a coffee](https://buymeacoffee.com/sopitz).

[![Buy me a coffee](https://img.shields.io/badge/Buy_me_a_coffee-FFDD00?logo=buymeacoffee&logoColor=black)](https://buymeacoffee.com/sopitz)

## License

GPL-3.0-or-later, see [LICENSE](LICENSE). Third-party components: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
