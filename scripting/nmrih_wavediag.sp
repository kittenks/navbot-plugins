/**
 * nmrih_wavediag.sp - READ-ONLY diagnostic for the northway win chain.
 *
 * sm_nmsr_wavediag
 *   - dumps every math_counter (targetname + current value + hit-max flag)
 *   - dumps the wave_status entity's networked props (CWaveStatus /
 *     DT_WaveStatus, names mined from server.dll): _waveNumber, _zombiesLeft,
 *     _waveParity, _resupplyParity, _isActive
 *   - dumps the 6 endgame_doorN_switch func_button toggle states
 *
 * A 2s poll timer logs wave_status / switch-state CHANGES only, so the
 * console.log gains a clean wave timeline (wave number, zombies left,
 * unlock events) with no spam. Nothing is ever written to the game.
 */
#include <sourcemod>
#include <sdktools>

public Plugin myinfo =
{
	name = "NMRiH wave-chain diagnostic",
	author = "navbot",
	description = "Read-only wave_status props + endgame switch state dump",
	version = "1.1",
	url = ""
};

int g_timer = INVALID_HANDLE;
int g_lastStatus = -999;   // encoded _waveNumber*100000 + _zombiesLeft
int g_lastActive = -1;
int g_lastSwitches = -1;   // bitmask of unlocked switches

public void OnPluginStart()
{
	RegAdminCmd("sm_nmsr_wavediag", Cmd_WaveDiag, ADMFLAG_GENERIC,
		"sm_nmsr_wavediag - dump wave_status props, math_counter, endgame switch states");
	g_timer = CreateTimer(2.0, Timer_Poll, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);

	// NMRiH game events (names mined from server.dll's event listener list).
	// Pure observation: log name + game time so the round-restart mystery can
	// be correlated with wave state. No state is touched.
	HookEvent("game_restarting", Ev_Generic, EventHookMode_Post);
	HookEvent("nmrih_reset_map", Ev_Generic, EventHookMode_Post);
	HookEvent("nmrih_round_begin", Ev_Generic, EventHookMode_Post);
	HookEvent("map_complete", Ev_Generic, EventHookMode_Post);
	HookEvent("player_extracted", Ev_Generic, EventHookMode_Post);
	HookEvent("objective_complete", Ev_Generic, EventHookMode_Post);
	HookEvent("objective_fail", Ev_Generic, EventHookMode_Post);
}

public Action Ev_Generic(Event event, const char[] name, bool dontBroadcast)
{
	PrintToServer("[WDIAGEVT t=%.0f] EVENT %s", GetGameTime(), name);
	return Plugin_Continue;
}

public void OnPluginEnd()
{
	if (g_timer != INVALID_HANDLE)
		KillTimer(g_timer);
}

// Find the wave_status edict (CWaveStatus); -1 if absent.
int FindWaveStatus()
{
	for (int e = 1; e < GetMaxEntities(); e++)
	{
		if (!IsValidEntity(e) || e <= MaxClients)
			continue;
		char cls[64];
		GetEntityClassname(e, cls, sizeof(cls));
		if (StrEqual(cls, "wave_status"))
			return e;
	}
	return -1;
}

// Signature of the 6 endgame switches' (toggle, spawnflags) + the 6 shutter
// toggles + 2 garage toggles, so ANY state change (unlock included, whatever
// prop it manifests in) is logged. Returns a rolling hash; -1 = no change.
int SwitchStateSignature()
{
	int sig = 0;
	int i = 0;
	for (int e = 1; e < GetMaxEntities(); e++)
	{
		if (!IsValidEntity(e) || e <= MaxClients)
			continue;
		char cls[64];
		GetEntityClassname(e, cls, sizeof(cls));
		char tn[64];
		SafeName(e, tn, sizeof(tn));
		if (tn[0] == '\0')
			continue;
		bool isSwitch = (StrContains(tn, "endgame", false) != -1
			&& StrContains(tn, "switch", false) != -1
			&& !StrContains(cls, "func_button", false));
		bool isDoor = (!StrContains(cls, "func_door", false)
			&& (StrContains(tn, "endgame_door", false) != -1));
		if (!isSwitch && !isDoor)
			continue;
		int tog = HasEntProp(e, Prop_Data, "m_toggle_state") ? GetEntProp(e, Prop_Data, "m_toggle_state") : -1;
		int sf = HasEntProp(e, Prop_Data, "m_spawnflags") ? GetEntProp(e, Prop_Data, "m_spawnflags") : -1;
		sig = sig * 33 + (tog + 1) * 8192 + (sf % 8192) + i;
		i++;
		if (i > 20)
			break;
	}
	return sig;
}

public Action Timer_Poll(Handle timer)
{
	int e = FindWaveStatus();
	if (e < 0)
		return Plugin_Continue;

	int waveNum = -1, zombiesLeft = -1, parity = -1, resupplyParity = -1, active = -1;
	if (HasEntProp(e, Prop_Send, "_waveNumber"))
		waveNum = GetEntProp(e, Prop_Send, "_waveNumber");
	if (HasEntProp(e, Prop_Send, "_zombiesLeft"))
		zombiesLeft = GetEntProp(e, Prop_Send, "_zombiesLeft");
	if (HasEntProp(e, Prop_Send, "_waveParity"))
		parity = GetEntProp(e, Prop_Send, "_waveParity");
	if (HasEntProp(e, Prop_Send, "_resupplyParity"))
		resupplyParity = GetEntProp(e, Prop_Send, "_resupplyParity");
	if (HasEntProp(e, Prop_Send, "_isActive"))
		active = GetEntProp(e, Prop_Send, "_isActive");

	int enc = waveNum * 1000000 + zombiesLeft;
	if (enc != g_lastStatus || active != g_lastActive)
	{
		PrintToServer("[WDIAGPOLL t=%.0f] wave=%d zombiesLeft=%d parity=%d resupplyParity=%d active=%d",
			GetGameTime(), waveNum, zombiesLeft, parity, resupplyParity, active);
		g_lastStatus = enc;
		g_lastActive = active;
	}

	int sig = SwitchStateSignature();
	if (sig != g_lastSwitches)
	{
		PrintToServer("[WDIAGPOLL t=%.0f] ENDGAME STATE CHANGED (sig %d -> %d); detail dump:",
			GetGameTime(), g_lastSwitches, sig);
		DumpEndgameState();
		g_lastSwitches = sig;
	}
	return Plugin_Continue;
}

// One-shot detailed dump of every endgame_* switch/door state (read-only).
void DumpEndgameState()
{
	for (int e = 1; e < GetMaxEntities(); e++)
	{
		if (!IsValidEntity(e) || e <= MaxClients)
			continue;
		char cls[64];
		GetEntityClassname(e, cls, sizeof(cls));
		char tn[64];
		SafeName(e, tn, sizeof(tn));
		if (tn[0] == '\0')
			continue;
		if (StrContains(tn, "endgame", false) == -1)
			continue;
		if (StrContains(cls, "func_button", false)
			|| StrContains(cls, "func_door", false)
			|| StrContains(cls, "env_sprite", false))
		{
			int tog = HasEntProp(e, Prop_Data, "m_toggle_state") ? GetEntProp(e, Prop_Data, "m_toggle_state") : -1;
			int sf = HasEntProp(e, Prop_Data, "m_spawnflags") ? GetEntProp(e, Prop_Data, "m_spawnflags") : -1;
			PrintToServer("[WDIAGPOLL]   #%d %s '%s' toggle=%d spawnflags=%d",
				e, cls, tn, tog, sf);
		}
	}
}

// Safe targetname read: math_counter/wave_controller may or may not expose
// m_iszName / m_iName; probing a missing prop aborts the command, so guard.
stock void SafeName(int e, char[] buf, int maxlen)
{
	buf[0] = '\0';
	// targetname lives in m_iName for Source entities (same prop
	// nmsr_relocate's entstate/teleent match on); m_iszName is a different
	// keyvalue on some entities and must not shadow m_iName.
	if (HasEntProp(e, Prop_Data, "m_iName"))
		GetEntPropString(e, Prop_Data, "m_iName", buf, maxlen);
	else if (HasEntProp(e, Prop_Data, "m_iszName"))
		GetEntPropString(e, Prop_Data, "m_iszName", buf, maxlen);
}

public Action Cmd_WaveDiag(int client, int args)
{
	int counters = 0, waves = 0, buttons = 0;
	for (int e = 1; e < GetMaxEntities(); e++)
	{
		if (!IsValidEntity(e) || e <= MaxClients)
			continue;
		char cls[64];
		GetEntityClassname(e, cls, sizeof(cls));

		if (StrEqual(cls, "math_counter"))
		{
			char tn[64];
			SafeName(e, tn, sizeof(tn));
			int saveInt = -1;
			float saveFlt = -1.0;
			bool hitMax = false;
			if (HasEntProp(e, Prop_Data, "m_iSaveCount"))
				saveInt = GetEntProp(e, Prop_Data, "m_iSaveCount");
			if (HasEntProp(e, Prop_Data, "m_flSaveFloat"))
				saveFlt = GetEntPropFloat(e, Prop_Data, "m_flSaveFloat");
			if (HasEntProp(e, Prop_Data, "m_bHitMax"))
				hitMax = (GetEntProp(e, Prop_Data, "m_bHitMax") != 0);
			ReplyToCommand(client,
				"[WDIAG] COUNTER #%d '%s' cls=%s int=%d float=%.2f hitmax=%d",
				e, tn, cls, saveInt, saveFlt, hitMax ? 1 : 0);
			counters++;
			continue;
		}

		if (StrContains(cls, "wave_controller", false) != -1 ||
			StrContains(cls, "overlord", false) != -1)
		{
			char tn[64];
			SafeName(e, tn, sizeof(tn));
			ReplyToCommand(client, "[WDIAG] WAVECTRL #%d '%s' cls=%s", e, tn, cls);
			// probe known-plausible prop names (read-only; missing props are skipped)
			char names[][] = {
				"m_iWaveNumber", "m_iCurrentWave", "m_iWave", "m_iState",
				"m_iWaveState", "m_iKills", "m_iKillsLeft", "m_iQuota",
				"m_iTotalKills", "m_iSpawned", "m_iAlive", "m_iRound",
				"m_iUseCustomWin", "m_iEndingWave", "m_iInitialSpawn",
				"m_iZombieIncrement", "m_iPaused", "m_iRunning"
			};
			for (int i = 0; i < sizeof(names); i++)
			{
				if (HasEntProp(e, Prop_Data, names[i]))
				{
					int v = GetEntProp(e, Prop_Data, names[i]);
					ReplyToCommand(client, "[WDIAG]   prop %s = %d", names[i], v);
				}
				if (HasEntProp(e, Prop_Send, names[i]))
				{
					int v = GetEntProp(e, Prop_Send, names[i]);
					ReplyToCommand(client, "[WDIAG]   prop(send) %s = %d", names[i], v);
				}
			}
			waves++;
			continue;
		}

		if (StrContains(cls, "wave_status", false) != -1)
		{
			// Exact CWaveStatus SendProp names (mined from server.dll DT_WaveStatus).
			char names[][] = { "_waveNumber", "_zombiesLeft", "_waveParity",
				"_resupplyParity", "_isActive" };
			ReplyToCommand(client, "[WDIAG] WAVESTATUS #%d cls=%s", e, cls);
			for (int i = 0; i < sizeof(names); i++)
			{
				bool found = false;
				if (HasEntProp(e, Prop_Send, names[i]))
				{
					ReplyToCommand(client, "[WDIAG]   %s = %d", names[i],
						GetEntProp(e, Prop_Send, names[i]));
					found = true;
				}
				if (HasEntProp(e, Prop_Data, names[i]))
				{
					ReplyToCommand(client, "[WDIAG]   %s(data) = %d", names[i],
						GetEntProp(e, Prop_Data, names[i]));
					found = true;
				}
				if (!found)
					ReplyToCommand(client, "[WDIAG]   %s = <prop not found>", names[i]);
			}
			continue;
		}

		if (StrContains(cls, "func_button", false) != -1)
		{
			char tn[64];
			SafeName(e, tn, sizeof(tn));
			if (StrContains(tn, "endgame", false) != -1)
			{
				int tog = GetEntProp(e, Prop_Data, "m_toggle_state");
				int sf = GetEntProp(e, Prop_Data, "m_spawnflags");
				ReplyToCommand(client,
					"[WDIAG] SWITCH #%d '%s' toggle=%d spawnflags=%d", e, tn, tog, sf);
				buttons++;
			}
		}
	}
	// Fallback sweep: ANY entity whose targetname mentions counter/wave/
	// endgame gets dumped with its true classname (the classname-based match
	// above found nothing, so the live classnames may differ from the map's).
	int extra = 0;
	for (int e = 1; e < GetMaxEntities(); e++)
	{
		if (!IsValidEntity(e) || e <= MaxClients)
			continue;
		char tn[64];
		SafeName(e, tn, sizeof(tn));
		if (tn[0] == '\0')
			continue;
		if (StrContains(tn, "counter", false) == -1
			&& StrContains(tn, "wave", false) == -1
			&& StrContains(tn, "endgame", false) == -1)
			continue;
		char cls[64];
		GetEntityClassname(e, cls, sizeof(cls));
		float org[3];
		GetEntPropVector(e, Prop_Data, "m_vecAbsOrigin", org);
		ReplyToCommand(client,
			"[WDIAG] TN #%d '%s' cls='%s' origin=(%.0f %.0f %.0f)",
			e, tn, cls, org[0], org[1], org[2]);
		// dump every int prop we can find on it
		char names[][] = { "m_iSaveCount", "m_iValue", "m_iCount", "m_iWave",
			"m_iWaveNumber", "m_iCurrentWave", "m_iState", "m_iKills",
			"m_iKillsLeft", "m_iQuota", "m_toggle_state", "m_spawnflags",
			"_waveNumber", "_zombiesLeft", "_waveParity", "_resupplyParity", "_isActive" };
		for (int i = 0; i < sizeof(names); i++)
		{
			if (HasEntProp(e, Prop_Data, names[i]))
				ReplyToCommand(client, "[WDIAG]   %s.%s = %d", tn, names[i],
					GetEntProp(e, Prop_Data, names[i]));
		}
		extra++;
	}
	// Edict-range probe: the extension's game-side targeting found
	// math_counter/overlord_wave_controller/logic_case entities that the
	// property+classname scans above missed. Print the edict bounds and every
	// classname containing counter/overlord/logic_case/wave to locate them.
	int maxe = GetMaxEntities();
	int valid = 0;
	char hits[64][96];
	int nhits = 0;
	for (int e = 1; e < maxe; e++)
	{
		if (!IsValidEntity(e))
			continue;
		valid++;
		char cls[64];
		GetEntityClassname(e, cls, sizeof(cls));
		if (StrContains(cls, "counter", false) != -1
			|| StrContains(cls, "overlord", false) != -1
			|| StrContains(cls, "logic_case", false) != -1
			|| StrContains(cls, "wave", false) != -1)
		{
			if (nhits < 64)
			{
				float org[3];
				GetEntPropVector(e, Prop_Data, "m_vecAbsOrigin", org);
				Format(hits[nhits], sizeof(hits[]),
					"[WDIAG] EDICT #%d cls='%s' origin=(%.0f %.0f %.0f)",
					e, cls, org[0], org[1], org[2]);
				nhits++;
			}
		}
	}
	ReplyToCommand(client, "[WDIAG] EDICTS max=%d valid=%d classhits=%d", maxe, valid, nhits);
	for (int i = 0; i < nhits; i++)
		ReplyToCommand(client, hits[i]);
	ReplyToCommand(client, "[WDIAG] SUMMARY counters=%d wavectrls=%d endgame_switches=%d tn_hits=%d",
		counters, waves, buttons, extra);
	return Plugin_Handled;
}
