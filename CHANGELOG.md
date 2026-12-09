# Changelog

## 1.0.0

The first public release. MetalDeck runs the Linux versions of Steam games on iPhone and iPad, on the Pinguin engine, without Valve's Steam client.

### Steam and the library

- Sign-in with a QR code from the Steam mobile app, or with an account name, password, and Steam Guard code.
- Home screen with Recent, Installed, and Ready to install rows, plus a top bar with search, Library, active downloads, and Steam account and status.
- Library with All Games, Installed, Runs Here, on-device Favorites, and your Steam Collections.
- Library sorting (A to Z, Recently played, Most played), a full controller support filter, on-screen keyboard search, and an Options menu per game.
- Game pages with Play, Install, Update, or Resume actions, plus Game Info, Media (with a full-screen viewer), and Launch Options tabs.
- Game descriptions and screenshots stay cached offline for three days.
- Launch options screen when a game has several launch entries and none is kept, showing each entry's command.
- Steam for games (off by default under Settings > General, with a warning): lets games that need Steam see your signed-in account for games you own.

### Downloads and updates

- Downloads and uninstalls handled by MetalDeck, with an install confirmation storage bar and the Steam Linux Runtime installed with the first Linux game.
- The free-space check counts space iOS frees as files are written, which used to block large installs such as Project Zomboid with 19.9 GB free.
- Downloads screen with status filters, active download progress, pause and resume across app restarts, and Cancel download (after confirmation) to remove what was written.
- Shared download speed limit for every download at once: No limit, 1, 2, 5, or 10 MB/s, or any typed value from 500 KB/s to 999.9 MB/s.
- Game updates checked against Steam on sign-in and every 30 minutes while no game runs, showing Update in place of Play.
- Updates run one at a time in Downloads, wait while a game is being played, can be paused (not cancelled), and run automatically by default.

### Games

- x86-64 Linux games run through FEX, ARM64 ones run directly, and Vulkan and OpenGL are drawn with Metal.
- Launch screen expanding from the game's cover with its logo and loading state, plus a `...` button to stop the launch with Close game.
- Closing a game ends every process its session still has (including programs started by a launcher script) and returns to the screen it was started from.
- A game's screen uses the display's full resolution.
- When the app runs low on memory, part of a game's memory goes to files that iOS doesn't count against it. Hearts of Iron IV loads its main menu in about 50 seconds and no longer gets closed by iOS.
- OpenGL shaders that fail to compile with every GLSL extension forced on are compiled again with only the extensions they ask for. This brought back Hearts of Iron IV's map.
- zink no longer ends a render pass for every small buffer update, which cuts the GPU's work in map-heavy scenes.

### In a game

- PS menu (short PS press) and Quick settings (long PS press), in a game and outside one, plus the `...` touch button in a game and on the launch screen.
- Quick settings: Performance HUD, Frame limit (screen's highest rate, or 80, 60, and 30 fps), Scaling (MetalFX, Linear, Sharp, FSR 1.0), and Full screen.
- In-game Frame generation (Performance, Balanced, or Quality preset with x2, x3, x4, or Auto multiplier), plus Rumble, Brightness, and an on-screen Keyboard.
- Touch as a mouse: tap, drag, long press for right click, two fingers to pan a map, and pinch to scroll the mouse wheel (one step every 30 ms).
- Controllers work as an Xbox 360 controller in supported games, or as mouse and keyboard otherwise, with PlayStation touchpads acting as laptop touchpads.
- Outside a game, controllers navigate every screen, including tabs, filters, and Settings categories.
- Asks iOS for the PS button after each press, controller connect, and return to the front, with Home Button Overrides guidance so PS doesn't open Apple's Games app.

### Settings

- Settings organized into General, Performance, Controller, System, and About, with Quick settings defaults and switches for Startup animation, Interface sounds, and Haptics.
- Controller battery status and Rumble, plus System Diagnostics (engine self-test, Vulkan and FEX checks, test sessions, Log guest state) and Logs with a share button.

### Startup and JIT

- A startup animation with its own sound and haptics. It keeps playing while StikDebug enables JIT.
- JIT no longer fails at random launches: the engine now keeps its code memory within the address range StikDebug can prepare.
