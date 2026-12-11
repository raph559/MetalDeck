# SteamClient: provenance

`steamclient.so` is MetalDeck's own x86-64 and i386 Linux library. A game's `libsteam_api.so` loads it from
`~/.steam/sdk64` or `~/.steam/sdk32` the way it loads Valve's Steam client library. It answers from the account and
licenses that MetalDeck's Steam service (`Stores/src/steam/bridge.rs`) prepares before a launch. It is written in C
from scratch and contains no Valve code. MetalDeck distributes it under GPL-3.0-or-later.

## Interface tables

`tools/gen_interfaces.py` writes `src/generated.c` and `src/generated.h` from
`lsteamclient/unix_private_generated.h` in Valve's Proton (<https://github.com/ValveSoftware/Proton>, commit
`7e489b2b42721f137a5a00b5694029e3a39cc557`). Proton distributes its `lsteamclient` directory under the Steamworks
SDK license.

The generated files keep only what binary compatibility needs:

- the interface version strings;
- the number of slots in each interface's vtable, in order;
- the C type of each argument and return value.

Method names are read only to match `src/implemented.txt` to vtable slots. The generated tables do not contain them:
`generated.h` names only the C functions that `implemented.txt` lists, and a method MetalDeck does not answer is
logged by its interface version and slot number.

No SDK header, source file or comment is in this repository, and the generator does not run as part of the build.
To regenerate the files:

```sh
python3 SteamClient/tools/gen_interfaces.py <Proton>/lsteamclient/unix_private_generated.h SteamClient/src
```

`src/implemented.txt` lists the methods MetalDeck answers. Every other method answers zero, false or an empty
string, and tells MetalDeck's service once that it was asked.

## Wire formats

The Steam messages that `Stores/` sends and reads for this service are `CMsgClientGamesPlayed`,
`CMsgClientPlayingSessionState`, `CMsgClientKickPlayingSession` and `CMsgClientAccountInfo`. Their field numbers come
from the protobuf definitions SteamDatabase publishes (`steammessages_clientserver.proto`, `_2.proto` and
`_login.proto`). Only the numbers and types of those fields are used.
