# J.A.R.V.i.S. – state, changelog and backlog

Backup of the version before: branch `before-jarvis`.

## Audit of the old app (2.1.0)

| Found | Effect | Now |
|---|---|---|
| Fixed 1.5 s wait after every sentence | Slow | 0.75 s, longer only when the sentence is clearly unfinished |
| Waited for the complete answer, then for the complete voice audio | Slow | Text is streamed and spoken piece by piece |
| Pause timer restarted on corrections without new words | Slow | Only new words restart it |
| Every question went to one fixed, older model | Slow, expensive | Picks fast / normal / deep by itself; current models are looked up daily |
| Whole raw history incl. photos sent with each question | Slow, expensive | Short text history, only the newest photo for 3 minutes |
| Could only be stopped with a button | Not natural | Interrupt by talking, by "stop" or "Hey Jarvis" |
| New question while thinking was refused | Annoying | The newest question wins, the old one is cancelled |
| No retry, error text only on screen | Silent failures | Retries before anything was said, then says the problem aloud |
| Glasses not ready → secretly used the iPhone camera (black in the pocket) | Black photos | Never silently; black pictures are not sent, the camera restarts once, the reason is said |
| A black photo was still sent after two retries | Wrong answers | See above |
| "Yes" was recognized inside new requests ("call Chris" confirmed the waiting "Call Mom?") | Wrong call possible | Only a clear yes counts |
| `NSAllowsArbitraryLoads` is on (needed for the PC connection over Wi-Fi) | Risk only in PC mode | Unchanged, noted |

## 3.0.0

- Phase 1 complete in code (see above), plus local commands (time, date, timers, stop, repeat), monthly spending limit and measured answer times in Settings → Speed.
- Free British on-device voice (Phonon "Hugh", Apache 2.0), downloads once on Wi-Fi. Kokoro was dropped: it can crash on iOS 26.4+ (FluidAudio #844).
- New name, icon, wake word "Hey Jarvis", light and dark design, animated orb.

- Orb: the first simulator pictures showed blocky lines (fractional hash rounds differently on Apple graphics chips); now whole-number hash.

## Tested

- Logic tests on a Mac, app build, simulator start of every screen (light, dark, large text).
- **Not tested yet:** everything on the real iPhone and glasses – answer times, interrupting, voice download and sound, camera fix. Measured times: Settings → Speed.

## Next

Phase 2 routing across more tools · Phase 3 memory (edit, export, relevance) · Phase 6 calendar, Obsidian ideas, weather, lists, briefings, leave-on-time · PC sync.

## Later

Business leads · sales practice · business cards · website sales help · medical sales training · meeting summaries · gym · nutrition · Apple Health · money and tips · faith and prayer · journal · smart home · music.
