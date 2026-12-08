---
name: Bug report
about: A game that doesn't start, crashes or draws wrong, or a problem in MetalDeck itself
labels: bug
---

**What happened, and what you expected**

**The game** (its name and Steam app id, if it's about a game)

**Device**
- Model and memory (for example iPhone 16 Pro, 8 GB):
- iOS version:
- MetalDeck version and build (Settings shows both):
- LiveContainer and StikDebug versions, and the JIT script set for MetalDeck:

**Logs**

Attach these files from MetalDeck's data folder (`Library/Application Support/Pinguin/` in its LiveContainer container):
- `MetalDeck.log` (and `MetalDeck.previous.log` if the problem was on the launch before)
- `NativeSession.log`
- `NativeHost.log`

They contain your Steam account name and ID; remove those lines first if you prefer.
