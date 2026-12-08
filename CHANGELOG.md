# Changelog

## 1.0.0

The first public release. MetalDeck runs the Linux versions of Steam games on iPhone and iPad, on the Pinguin engine, without Valve's Steam client.

### Steam and the library

- Sign-in with a QR code from the Steam mobile app, or with an account name, password and Steam Guard code.
- A home screen with recent, installed and ready-to-install games, and a Library with tabs, sorting and search.
- Game pages with Steam's details, description and screenshots, kept for offline reading.
- Downloads, cancellation and uninstalls handled by MetalDeck itself. The Steam Linux Runtime is installed with the first Linux game.
- Steam for games, off by default: games that need Steam find it running and signed in, for games the account owns.

### Games

- x86-64 Linux games run through FEX, ARM64 ones run directly, and Vulkan and OpenGL are drawn with Metal.
- A game's screen uses the display's full resolution.
- When the app runs low on memory, part of a game's memory goes to files that iOS doesn't count against it. Hearts of Iron IV loads its main menu in about 50 seconds and no longer gets closed by iOS.
- OpenGL shaders that fail to compile with every GLSL extension forced on are compiled again with only the extensions they ask for. This brought back Hearts of Iron IV's map.
- zink no longer ends a render pass for every small buffer update, which cuts the GPU's work in map-heavy scenes.

### In a game

- Quick access: a performance HUD, a frame limit, MetalFX and FSR scaling, frame generation with a multiplier (it turns on and off during play), full screen, rumble, brightness, an on-screen keyboard and Close the game.
- Touch as a mouse: tap, drag, long press for a right click, and two fingers to move and zoom a map. A pinch can zoom in and out without lifting the fingers.
- Controllers work as an Xbox 360 controller, or as mouse and keyboard in games without controller support.

### Startup and JIT

- A startup animation with its own sound and haptics. It keeps playing while StikDebug enables JIT.
- JIT no longer fails at random launches: the engine now keeps its code memory within the address range StikDebug can prepare.
