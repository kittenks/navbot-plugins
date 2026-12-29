# NMRiH Support Plugins

English-only companion plugins for the [NMRiH support branch of NavBot](https://github.com/kittenks/NavBot/tree/nmrih-support)
(Steam AppID `224260`, Source SDK 2013 engine branch).

These plugins are observation, loadout, and test-harness helpers. They never
modify GameRules state or force objective completion during normal play.

## Installation

1. Install the NMRiH-enabled NavBot extension (`navbot.ext.2.sdk2013.dll` /
   `.so`) from the `nmrih-support` branch together with
   `addons/sourcemod/gamedata/navbot.games/game.nmrih.txt`.
2. Compile the `.sp` sources below with SourceMod 1.12+ (`spcomp -i <navbot>/scripting/include nmrih.sp`)
   or download the artifacts produced by `.github/workflows/compile_plugins.yml`.
3. Place the compiled `.smx` files in `addons/sourcemod/plugins/`.

## Plugins

| Source | Purpose |
| --- | --- |
| `nmrih.sp` | NMRiH bot loadout, weapon kit, quota, and objective helpers. Includes the `nmrih/*.sp` modules (`loadout.sp`, `zombies.sp`, `objective.sp`, `quota.sp`, `filecmd.sp`). Requires the `<navbot>` include from the NavBot extension. |
| `nm_survivor_report.sp` | Observer-only reporter for NPC kills, survivor deaths, objectives, and extraction / custom-win victories. Logs `[NMSR] EXTRACTION SUCCESS` on genuine game victory events (`extraction_complete`, `round_end` with survivors, or `map_complete` on custom-win survival maps). Publishes read-only bridge ConVars `sm_nmsr_obj_done`, `sm_nmsr_obj_last_id`, `sm_nmsr_obj_last_name`, and `sm_nmsr_extract_state`. |
| `nmrih_objstep.sp` | Diagnostic / regression harness: `sm_nmsr_findent <substring>` safely scans targetnames, `sm_nmsr_objstep <target> [input]` sends a native entity input, and `sm_nmsr_warp <client> <x> <y> <z>` repositions a bot. Writes `[REGRESS] [WIN] ... ex=2` to `logs/nmrihbot_regress.log` when the game reports victory. For testing only; not needed for normal play. |
| `nmrih_wavediag.sp` | Read-only wave-state diagnostic. Reads `wave_status` network properties (`_waveNumber`, `_zombiesLeft`, `_isActive`, etc.), polls endgame switch/door state every 2 seconds, and logs NMRiH game events (`map_complete`, `game_restarting`, `nmrih_reset_map`, `nmrih_round_begin`). Command: `sm_nmsr_wavediag`. |
| `nmrih_zscan.sp` | Extraction zone / survivor repositioning diagnostics (`sm_nmsr_warpsurvivors`). |
| `nmrih_diag.sp` | General NMRiH bot diagnostic commands. |
| `nmsr_relocate.sp` | Bot relocation helper used during health-station / supply-point analysis. |

## File Command Channel

`nmrih.sp` polls a plain text file and executes each line as a server
command, which gives the headless (cdb) test server a reliable input channel
when no console is attached.

- Default path: `cmd.txt`, resolved by SourceMod against the game directory
  on every platform (`D:\nmrih\nmrih\cmd.txt` on the Windows test server,
  `<install>/nmrih/cmd.txt` on Linux).
- Override with `nm_filecmd_path`. Absolute paths are honored, and
  backslashes are converted to forward slashes automatically so a config
  written for one operating system also works on the other.
- `nm_filecmd_debug 1` prints executed lines; `sm_filecmd status` shows the
  effective path and whether the poll timer is active.
- Lines starting with `//` are comments. The file is cleared after each poll
  so commands never repeat.

## Victory Reporting

NMRiH extraction maps report victory through `extraction_complete` and
`round_end`. Custom-win survival maps (such as `nms_northway`) end via the
wave controller's `CustomWinComplete` input, which fires the game's own
`map_complete` event instead of `round_end`.

`nm_survivor_report.sp` and `nmrih_objstep.sp` hook all three verdicts with an
alive-survivor check and per-round deduplication, so genuine victories are
transcribed consistently without inventing round state.

## Gamedata

Extension vtable slot definitions live in
`gamedata/navbot.games/game.nmrih.txt` inside the NavBot extension package;
SourceMod's own `sdkhooks.games/game.nmrih.txt` and
`sdktools.games/game.nmrih.txt` are used as fallbacks.

## CI

`.github/workflows/compile_plugins.yml` compiles every top-level `.sp` for
SourceMod 1.12 and 1.13 on each push, including all NMRiH support plugins.
