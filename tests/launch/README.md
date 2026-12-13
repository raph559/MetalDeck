# Graphical launch tests

Run the same X11 client on x86 Linux and through Pinguin and FEX with 4 KiB and 16 KiB pages.
The client uses a private virtual display. The viewer compiles the app's RFB reader from the
pinned submodule. On each frame it checks the colour inside the window and at a point that
only belongs to the window after a resize. It sends a pointer motion to the test display
only when both checks pass. The program must acknowledge all three motions, collect any
worker successfully and exit cleanly.

## Running

Use x86-64 Linux or WSL with Bash, 32-bit execution, Python 3, Make, GCC, clang, the Xlib headers,
the i386 C development files and Xtigervnc. On Ubuntu the additional packages are
`libx11-dev`, `libc6-dev-i386` and `tigervnc-standalone-server`. The runner can also use
the latter two packages unpacked under `build/launch-matrix/dev`.

Use the [Pinguin toolchain and guest root](../../external/pinguin/ios/README.md) and the
assembled Steam Linux Runtime 4 libraries under `~/.cache/pinguin/downloads/slr4/assembled/usr/lib`.
The runner copies the required guest files to a temporary directory. It checks the FEX
revision and the embedded patch fingerprint against Pinguin's build recipe. Set `PINGUIN_FEX`
if that build is outside the default cache.
Set `PINGUIN_QEMU` to a QEMU AArch64 user executable. QEMU 10.0.13 was used for the reference run.
With 8.2.2 the translated 64-bit client could fail before opening a window.

From the repository root, run

```sh
python3 tests/launch/run.py
```

For a quick comparison of two exchanges with and without a round trip to X11, run

```sh
python3 tests/launch/run.py --bits 32 --pages 16384 --modes burst sync
```

For a worker waiting for a second process to forward the launcher's reply, run

```sh
python3 tests/launch/run.py --modes relay relay-x11
```

The worker calls `ppoll` on a packet socket and an idle event descriptor. The launcher
starts a second child that waits for a command before sending the worker a packet.
Only `relay-x11` opens a second connection to the X server before issuing that command.
Both cases enable process tracing under Pinguin. A queued X11 reply in a stalled test
means the suspended client was still waiting with bytes available on that connection.
The byte count varies with the server configuration.

For the focused check of a parent releasing memory while a reply is pending, run

```sh
python3 -B tests/launch/run.py --bits 32 --pages 16384 --modes relay-retain relay-unmap --workers 2
```

Both modes keep the second X connection open through the exchange.
The parent allocates a private 64 KiB region before the first fork. In `relay-retain`
it releases the region after both children exit. In `relay-unmap` it releases the
region before sending the relay command. In both cases the worker checks the original
value in each 4 KiB page after receiving the reply. A pass also requires all three
frames, all three input acknowledgements and a clean exit. The default run includes
both cases in 32 and 64 bits.

To check thread creation while a worker is waiting for a reply, run

```sh
python3 -B tests/launch/run.py --bits 32 --pages 16384 --modes relay-unmap relay-spawn relay-thread
```

All three clients open the second display and release the parent's private region
before replying. In the control, `relay-unmap`, the main thread sends the command.
In `relay-spawn` it first creates another thread, then sends the command itself.
In `relay-thread` only the new thread can send it. This distinguishes a thread that
can start later from one that must run before the worker can finish. Both thread
cases require the new thread to run and join, and the worker to retain its data.
The new thread may start running before `pthread_create` returns to its caller.

### Drawing during a reply

These two focused GLX cases run separately from the default Xlib tests. They need
GLX development headers, the native Mesa software driver for the selected word size,
the release `PINGUIN_MESA_ARCHIVE` and the matching guest `opt/pinguin/vk/libvulkan.so.1`
under `PINGUIN_ROOT`. The host uses the ARM64 lavapipe and Vulkan loader from that root.
The runner records the hashes of the guest library and Mesa archive. For a private
native Mesa installation, set `METALDECK_GL_LIBS` to the directory containing
`i386-linux-gnu/dri/swrast_dri.so` or `x86_64-linux-gnu/dri/swrast_dri.so`.

```sh
python3 -B tests/launch/run.py --bits 32 --pages 16384 --modes relay-gl-after relay-gl --workers 2
```

Both clients verify a red pixel and swap buffers before starting the relay.
`relay-gl-after` verifies a green pixel after sending the command and joining the
thread. In `relay-gl` the same drawing and swap must finish before the command.
The translated client must report Zink. Both cases also require all the
`relay-spawn` checks, including the three window updates and input acknowledgements.
A wait before syscall 19780 during the second draw indicates that the engine
deferred a host call while the child was waiting. That number alone cannot identify
the Vulkan function.

### Input while a renderer is alive

These focused cases use the same GLX dependencies and private display as the
preceding pair. Run them with

```sh
python3 -B tests/launch/run.py --bits 32 --pages 16384 --modes relay-gl-direct relay-gl-fork
```

The window creates its GL context and two threads, forks a worker waiting for
packets, then starts a separate program. In `relay-gl-direct` that program handles
the rendering protocol itself. In `relay-gl-fork` it forks a renderer that runs
without another exec, reports its creation to the window and collects it at exit.
The helper checks private data on both sides of that fork. Actual GL drawing
stays in the original window process in both cases.

The renderer keeps three threads alive. Its I/O thread waits in epoll for each
reply and sends the worker a packet after each one. The window can answer the
first two requests immediately. The third needs the launch acknowledgement.
The fourth and fifth each need a new frame confirmed by the viewer and a pointer
event received by the window. All five replies, successful collection of the
children and a clean exit are required. A fork deadlock fails the case even if a
later retry succeeds.

### SDL2

For the SDL2 window and keyboard test, install `libsdl2-dev` and `binutils`, then run

```sh
python3 tests/launch/run.py --modes sdl2
```

The SDL2 test uses the Steam runtime's SDL2 compatibility library and its SDL3 backend.
It fills a software surface in a borderless window. Once the viewer recognises each
colour, it sends a pointer movement and presses and releases A, B or C in turn.
The client must receive all three events for that stage before drawing the next frame.
This group runs separately from the thirteen Xlib modes below.

An empty `--pages` runs only the native reference. The default timeout is 60 seconds per case.
After the native references, the default run starts with 16 KiB pages and the 32-bit
client so the phone's process and memory checks finish early.
The runner returns a nonzero status on failure and writes a timestamped `results.md` and
one log per case under `build/launch-matrix/`. The logs contain only the synthetic session.

## Reading the results

| Mode | Client behaviour |
| --- | --- |
| `direct` | Draw, resize and respond to input in one process. |
| `path` | Resolve `/proc/self/exe` with `realpath` before opening the window. Compare it with the resolved target of `readlink`. |
| `once` | Start a worker after the first frame and complete one exchange before resizing. |
| `burst` | Complete two exchanges on the same connection before resizing. |
| `sync` | Same as `burst` with a single XSync between exchanges. |
| `worker` | Resize, draw, wait for the X server and handle input between the two replies. |
| `flush` | Same as `worker` with XFlush in place of the second frame's XSync. |
| `relay` | Have a second process deliver the reply to a worker waiting on two descriptors. |
| `relay-x11` | Open, synchronise and close a second X connection before asking the relay to reply. |
| `relay-retain` | Keep a private region mapped until the worker has checked its contents and exited. |
| `relay-unmap` | Release the private region before replying and verify the worker can still read its copy. |
| `relay-spawn` | Start a thread after releasing the region and send the command from the main thread. |
| `relay-thread` | Start a thread after releasing the region and have that thread send the command. |

Check the native reference for each mode first. A failed reference marks the translated
comparison `INCONCLUSIVE`. A missing first frame, a missing response after a resize and a
failed exit are separate outcomes. Check the last confirmed frame and input in the log.
Keep the passing controls when adding a case for a newly observed failure.

This tests the Linux host, the actual x86 launcher, X11 and the RFB client. It does not
exercise the iOS UI, Metal, audio or iOS memory limits. Page size simulation alone cannot
establish that a particular game works on an iPad.
