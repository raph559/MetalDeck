# Changelog

## 1.1.0

On-screen touch controls with a layout editor, tabbed Quick settings with render resolution presets, a new Steam sign-in page, download speed graphs, Diagnostics in Settings, and layouts that fit any iPhone or iPad.

### On-screen controls

- **On-screen controls**: Drawn over a game (Button, Trigger, Stick, and D-pad), with Automatic (shown while no controller is connected), On, and Off modes in Quick settings and Settings > Controller.
- **Default layouts**: Two default layouts that use the whole screen: Controller games (for games Steam lists with controller support) and Keyboard and mouse games (keys and mouse for other games).
- **Controller and touch**: On-screen controls work alongside a connected controller; touches outside controls still reach the game screen as the mouse.
- **Layout editor**: Opened from Quick settings (Edit on-screen controls) over a game, or from Settings > Controller for either default layout or an installed game. Controls can be placed anywhere on the screen, resized with the corner handle or a pinch, added, removed, or reset.
- **Draggable editor bar**: The editor's bar (with Add, Reset, Cancel, and Done) can be dragged anywhere on the screen so controls can sit under it, and it keeps that place for every layout.
- **Remapping and options**: Controls can be remapped to controller inputs (including Guide for MetalDeck's menu), mouse buttons, keyboard keys (up to four at once), or Keyboard (which opens or closes the iOS keyboard, also available in the editor's palette), with options for size, Opacity, Trigger travel, Fixed or Floating sticks (moving Left stick, Right stick, D-pad, Mouse, or Keys, with Double tap, Dead zone, and Mouse speed), and D-pad arms (D-pad, Arrow keys, WASD, or Own keys).
- **Saving layouts**: Edited layouts can be saved for This game or All games of that kind.
- **Per-game layouts**: Settings > Controller now has a GAMES card listing each installed game with its cover, a Controller or Keyboard and mouse choice (Steam's controller-support rule by default), and Edit to open that game's own layout in the editor. A game with a layout of its own shows "Own layout" instead of the choice.
- **Gamepad mode**: A game set to Controller gets the controller (on-screen or physical) as its own gamepad, even when Steam lists no controller support for it; otherwise the controller drives the keyboard and mouse.
- **In-game layout switch**: Over a game, Quick settings > Controls > Layout switches the game between Controller and Keyboard and mouse at once (the same choice as the GAMES card): the on-screen controls change, and the game gets or loses the controller as its gamepad.
- **Haptics settings**: Taps in Settings > Controller and Haptics in Settings > General are hidden on devices without haptics.

### In a game

- **Quick settings**: Now has three tabs, switched with a tap or LB/RB, and reopens on the tab used last:
  - Performance: Performance HUD, Frame limit, Frame generation (with Preset and Multiplier).
  - Screen: Scaling, Resolution, Full screen, Brightness.
  - Controls: On-screen controls, Layout, Edit on-screen controls, Rumble, Keyboard.
- **Scaling and resolution**: Scaling now offers Native plus the engine's upscalers. Below native, a Resolution row offers Ultra Perf 33%, Performance 50%, Balanced 58%, Quality 67%, and Ultra Quality 77%. Changes apply at once to the running game by resizing its screen; games that draw their interface in fixed pixels show it larger at lower resolutions.
- **In-game keyboard button**: When the menu opens over a game, a Keyboard button appears under the status capsule to open or close the iOS keyboard.
- **In-game menu position**: The menu over a game no longer moves when the keyboard opens.
- **Crash and launch messages**: When a game crashes, doesn't start, or closes right after starting, MetalDeck now says so in a message with OK. Nothing is shown when you close the game.
- **Menu button placement**: The in-game `...` menu button is back in the top right corner.

### Steam and sessions

- **Sign-in page**: New Steam sign-in page in the home screen's style: Account name, Password, and Sign in on one side, the QR code for the Steam mobile app on the other (stacked in narrow windows), and an on-screen keyboard for controllers.
- **Steam Guard step**: Supporting phone or email approval and 5-character code entry, with Verify and Use another account.
- **Account page**: Signed-in Steam account page with Refresh library and Sign out, or Reconnect and Use another account when Steam is offline.
- **Playing offline**: Offline question before Play when there is no internet connection, or when Steam for games is on without a Steam session: the game can still start with Play anyway, though online features won't work, games that need Steam online may not start, and Steam won't count the time played.
- **Automatic reconnect**: The Steam session checks its connection and reconnects by itself with the saved login when it drops while no game is running.
- **Play history**: Recent games, last played dates, and play time now combine MetalDeck's own record of play sessions with Steam's figures.

### Downloads

- **Speed graphs**: Network and Disk speed graphs on the Downloads screen showing the last two minutes of activity, current speed, peak, and session totals, holding still when idle, with a dashed line for the active speed limit.
- **Download speed limit**: Limit download speed is now an on/off switch with a typed value (0.1 to 999.9 MB/s, or 1 to 7999 Mbps, rolled digit by digit with a controller) beside the graph in Downloads and in Settings > General; the preset speed list and keypad are gone.
- **Speed units**: Show speeds in setting under Settings > General to display download speeds in MB/s or Mbps while keeping sizes in bytes.
- **Pause while playing**: Downloads pause while a game runs ("Paused while playing" in Downloads) and go on when it ends.
- **Incremental updates**: An update no longer re-reads the parts of a game that it leaves unchanged.

### Settings and diagnostics

- **Diagnostics**: Replaces System in Settings, showing Device details (Model, Chip, iOS, Memory, Free storage, Thermal state, Battery, and Screen in pixels) and MetalDeck details (version, Pinguin commit, LiveContainer, JIT, Process memory).
- **System checks**: Checks for JIT, FEX, Vulkan, OpenGL, Steam runtime, Steam, and Steam CDN (individually or with Run all), reporting OK, Not ready for steps not yet taken, or Failed with timing.
- **Logs and reports**: Logs can be read directly inside Settings > Diagnostics (This launch and other log files), and Share report exports device details, check results, and logs in one file without your Steam account name or ID.
- **About**: Ends with a Support card ("Made with love by raph559" and a "Buy me a coffee" button linking to [ko-fi.com/raph559](https://ko-fi.com/raph559)) and hides a small surprise behind the Version row.

### Interface and navigation

- **iPhone and iPad layouts**: Every screen fits any iPhone or iPad, including narrow iPad windows.
- **Notch and Dynamic Island**: Clearance is kept only on the side of the sensor housing and follows the device when rotated.
- **Top bar**: Larger top bar across the home screen and Library.
- **Side menu navigation**: Recently played covers in the side menu can be reached and opened with a controller.
- **Library covers and search**: In the Library, a generated cover's name stays clear of its badges, and the search's hint text is shown whole or not at all.

## 1.0.0

The first public release. MetalDeck runs the Linux versions of Steam games on iPhone and iPad, on the Pinguin engine, without Valve's Steam client.

### Steam and the library

- **Steam sign-in**: With a QR code from the Steam mobile app, or with an account name, password, and Steam Guard code.
- **Home screen**: With Recent, Installed, and Ready to install rows, plus a top bar with search, Library, active downloads, and Steam account and status.
- **Library**: With All Games, Installed, Runs Here, on-device Favorites, and your Steam Collections.
- **Sorting, filtering, and search**: Library sorting (A to Z, Recently played, Most played), a full controller support filter, on-screen keyboard search, and an Options menu per game.
- **Game pages**: With Play, Install, Update, or Resume actions, plus Game Info, Media (with a full-screen viewer), and Launch Options tabs.
- **Offline cache**: Game descriptions and screenshots stay cached offline for three days.
- **Launch options screen**: When a game has several launch entries and none is kept, showing each entry's command.
- **Games that need Steam**: Steam for games (off by default under Settings > General, with a warning): lets games that need Steam see your signed-in account for games you own.

### Downloads and updates

- **Downloads and uninstalls**: Handled by MetalDeck, with an install confirmation storage bar and the Steam Linux Runtime installed with the first Linux game.
- **Storage space check**: The free-space check counts space iOS frees as files are written, which used to block large installs such as Project Zomboid with 19.9 GB free.
- **Downloads screen**: With status filters, active download progress, pause and resume across app restarts, and Cancel download (after confirmation) to remove what was written.
- **Speed limit**: Shared download speed limit for every download at once: No limit, 1, 2, 5, or 10 MB/s, or any typed value from 500 KB/s to 999.9 MB/s.
- **Update checks**: Game updates checked against Steam on sign-in and every 30 minutes while no game runs, showing Update in place of Play.
- **Automatic updates**: Updates run one at a time in Downloads, wait while a game is being played, can be paused (not cancelled), and run automatically by default.

### Games

- **Running Linux games**: x86-64 Linux games run through FEX, ARM64 ones run directly, and Vulkan and OpenGL are drawn with Metal.
- **Launch screen**: Expanding from the game's cover with its logo and loading state, plus a `...` button to stop the launch with Close game.
- **Closing games**: Closing a game ends every process its session still has (including programs started by a launcher script) and returns to the screen it was started from.
- **Full resolution**: A game's screen uses the display's full resolution.
- **Low-memory handling**: When the app runs low on memory, part of a game's memory goes to files that iOS doesn't count against it. Hearts of Iron IV loads its main menu in about 50 seconds and no longer gets closed by iOS.
- **OpenGL shader fallback**: OpenGL shaders that fail to compile with every GLSL extension forced on are compiled again with only the extensions they ask for. This brought back Hearts of Iron IV's map.
- **Fewer zink render passes**: zink no longer ends a render pass for every small buffer update, which cuts the GPU's work in map-heavy scenes.

### In a game

- **Menus and shortcuts**: PS menu (short PS press) and Quick settings (long PS press), in a game and outside one, plus the `...` touch button in a game and on the launch screen.
- **Quick settings**: Performance HUD, Frame limit (screen's highest rate, or 80, 60, and 30 fps), Scaling (MetalFX, Linear, Sharp, FSR 1.0), and Full screen.
- **Frame generation**: In-game Frame generation (Performance, Balanced, or Quality preset with x2, x3, x4, or Auto multiplier), plus Rumble, Brightness, and an on-screen Keyboard.
- **Touch as a mouse**: Tap, drag, long press for right click, two fingers to pan a map, and pinch to scroll the mouse wheel (one step every 30 ms).
- **In-game controllers**: Controllers work as an Xbox 360 controller in supported games, or as mouse and keyboard otherwise, with PlayStation touchpads acting as laptop touchpads.
- **Menu navigation**: Outside a game, controllers navigate every screen, including tabs, filters, and Settings categories.
- **PS button handling**: Asks iOS for the PS button after each press, controller connect, and return to the front, with Home Button Overrides guidance so PS doesn't open Apple's Games app.

### Settings

- **Settings**: Organized into General, Performance, Controller, System, and About, with Quick settings defaults and switches for Startup animation, Interface sounds, and Haptics.
- **Controller and Diagnostics**: Controller battery status and Rumble, plus System Diagnostics (engine self-test, Vulkan and FEX checks, test sessions, Log guest state) and Logs with a share button.

### Startup and JIT

- **Startup animation**: A startup animation with its own sound and haptics. It keeps playing while StikDebug enables JIT.
- **Reliable JIT**: JIT no longer fails at random launches: the engine now keeps its code memory within the address range StikDebug can prepare.
