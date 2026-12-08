# Changelog

## 1.0.0

The first public release. MetalDeck runs the Linux builds of Steam games on iPhone and iPad, on the Pinguin engine, without Valve's Steam client.

- **Steam:** native sign-in with a QR code, or an account name, password and Steam Guard code. The owned library comes from Steam's CM servers. Linux depots are downloaded, registered, cancelled and uninstalled by MetalDeck itself. Steam's Linux runtime is installed with the first Linux game.
- **Home:** Recent, Installed and Ready to install. The Library has Installed, Runs here and All games, sorted and searchable. Game pages show Steam's details, description and screenshots, kept for offline use. A controller drives every screen, and so does touch.
- **Games:** x86-64 programs run under FEX, and ARM64 programs run natively. Vulkan and OpenGL go to Metal through KosmicKrisp and zink. A game starts in its own X screen at the display's native resolution.
- **Steam for games** (off by default): games that call `SteamAPI_Init` find Steam signed in as the player, with real ownership only.
- **Quick access in game:** the performance HUD, the frame limit, scaling (FSR and MetalFX), frame generation with a multiplier (it starts and stops at once while a game runs), and Close the game.
- **Touch as a mouse:** tap, drag, long press for a right click, and two fingers that move a map with the middle button and zoom with the wheel. Every 6 % of a pinch is one wheel step, sent with the middle button up, so a pinch can zoom in and out without lifting.
- **Startup:** a MetalDeck mark and an animation with its own sound and haptics. It plays while StikDebug answers the engine's JIT request.
- **JIT:** Pinguin's code memory is held below 64 GiB from the engine's load, the range StikDebug's page writes reach. That ends the random "JIT not enabled" launches.
- **Memory:** large guest memory moves into files the system does not count against the app once less than 2 GB is left under its limit. Big games such as Hearts of Iron IV load in about 50 s and run without being killed.
- **Graphics:** a shader that fails with every GLSL extension forced on is compiled again with only the extensions it asks for (Hearts of Iron IV's map). zink gives a busy buffer new storage instead of copying into it on the GPU, at most 16 MB a batch, so the render pass no longer ends at each partial write.
