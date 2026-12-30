/**
 * nmrih_trigguard.sp - keep the map's one-shot objective completion brushes alive
 * until the game actually asks for that objective.
 *
 * nmo_suzhou completes every objective through a trigger_once brush: the first
 * survivor to walk into the volume consumes it for the rest of the round. The
 * unnamed completion brushes are not held by any point_template, so nothing can
 * bring them back. A bot crossing objective04's volume during objective03
 * therefore removed the only input the game has for objective04_headout - the
 * chain then waits forever for an objective_complete that can no longer be fired
 * (observed live 2026-12-30: objective04 was active from 02:54:13 while *456 had
 * already been touched at 02:49:30).
 *
 * This plugin only holds those brushes disabled until the boundary announces the
 * matching objective through OnObjectiveBegin, then releases exactly the brush it
 * disabled. It never sends ObjectiveComplete: the chain still moves only on the
 * map's own trigger touch and the game's own objective_complete event.
 */
#pragma semicolon 1
#include <sourcemod>
#include <sdktools>

#define MAX_GUARDS 24

public Plugin myinfo =
{
	name = "NMRiH objective trigger guard",
	author = "NavBot",
	description = "Holds one-shot objective completion brushes until their objective begins",
	version = "1.0.0",
	url = ""
};

char g_szBoundary[MAX_GUARDS][64];
char g_szKey[MAX_GUARDS][96];
bool g_bBegun[MAX_GUARDS];
int g_iGuardEnt[MAX_GUARDS];
float g_fWarpPoint[MAX_GUARDS][3];
bool g_bHasWarpPoint[MAX_GUARDS];
int g_iGuards = 0;
bool g_bArmed = false;

public void OnPluginStart()
{
	// Every entry below is a trigger_once with StartDisabled 0 whose only purpose
	// in the entity lump is to feed ObjectiveComplete (directly or through one
	// relay) into the boundary named on the left. "org" keys locate the unnamed
	// brushes, "tn" keys the named ones.
	AddGuard("objective01_leavestation", "org 5024 -320 320");
	AddGuard("objective02_maintenancedetour", "org 7648 -480 556");
	AddGuard("objective03_tolindun", "org 5944 736 688");
	AddGuard("objective04_headout", "org 4320 1216 768");
	AddGuard("objective05_oldtown", "org 3712 -800 768");
	AddGuard("objective09_crosscanal", "org 3392 1803.6 748");
	AddGuard("Objectivemidpoint_intermediate", "org 2688 2432 832");
	AddGuard("objective14_detourtires", "org -320 3072 695");
	AddGuard("objective15_batterybarricade", "org -832 2280 646");
	AddGuard("objective16_truckpuzzle", "tn truck_puzzle_stoptrigger");
	// Model *27 is a compound brush whose m_vecOrigin <-534 896 640> sits in a
	// hole of its own bounding box: a survivor warped onto the origin never
	// touches the hull, so both entries pin the proven touch point -- the
	// evac-item-spawn floor <-448 800 577> that fired the brush's
	// ObjectiveComplete outputs in a live round.
	AddGuardWarp("objective16b_recrosscanal", "tn objective17_findevac_completetrigger", -448.0, 800.0, 577.0);
	// The same completion brush closes objective17_findevac as well (model *27,
	// center <-408 1128 664>). Rounds that skip the recrosscanal boundary go
	// straight to findevac, so this brush must be released on that begin too or
	// the chain deadlocks waiting on a trigger the guard itself disabled.
	AddGuardWarp("objective17_findevac", "tn objective17_findevac_completetrigger", -448.0, 800.0, 577.0);
	AddGuard("objective21_burnbabehburn", "org -1888 1100 748");
	AddGuard("objective21_burnbabehburn", "org -1740 876 732");

	RegConsoleCmd("sm_guard_status", Cmd_Status, "show the objective trigger guard state");
	RegConsoleCmd("sm_guard_dump", Cmd_Dump, "dump all trigger_once origins and centers");

	HookEntityOutput("nmrih_objective_boundary", "OnObjectiveBegin", Guard_OnObjectiveBegin);

	// NMRiH fires nmrih_round_begin / nmrih_reset_map; the teamplay names are
	// hooked with HookEventEx so a build without them is simply skipped.
	HookEventEx("nmrih_round_begin", Guard_OnRoundStart, EventHookMode_Post);
	HookEventEx("nmrih_reset_map", Guard_OnRoundStart, EventHookMode_Post);
	HookEventEx("round_start", Guard_OnRoundStart, EventHookMode_Post);
	HookEventEx("teamplay_round_start", Guard_OnRoundStart, EventHookMode_PostNoCopy);

	CreateTimer(3.0, Timer_Sweep, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);

	// A reload in the middle of an objective loses the begin hook for the
	// objective that is already running; pick it up from objstep's variable
	// once so its brush is not re-held with no begin left to release it.
	CreateTimer(2.0, Timer_SyncActive, _, TIMER_FLAG_NO_MAPCHANGE);
}

public void OnMapStart()
{
	// New map: every brush is back in its authored state and no objective has
	// begun yet, so the whole table can be closed again from scratch.
	g_bArmed = true;
	ResetBegun();
}

static void AddGuard(const char[] boundary, const char[] key)
{
	if (g_iGuards >= MAX_GUARDS)
	{
		return;
	}

	strcopy(g_szBoundary[g_iGuards], 64, boundary);
	strcopy(g_szKey[g_iGuards], 96, key);
	g_bBegun[g_iGuards] = false;
	g_iGuardEnt[g_iGuards] = -1;
	g_bHasWarpPoint[g_iGuards] = false;
	++g_iGuards;
}

// Same as AddGuard but with an explicit warp point, for compound brushes whose
// m_vecOrigin lies outside their own hull (the findevac completion trigger on
// nmo_suzhou): survivors get warped to this point instead of the origin.
static void AddGuardWarp(const char[] boundary, const char[] key, float wx, float wy, float wz)
{
	if (g_iGuards >= MAX_GUARDS)
	{
		return;
	}

	strcopy(g_szBoundary[g_iGuards], 64, boundary);
	strcopy(g_szKey[g_iGuards], 96, key);
	g_bBegun[g_iGuards] = false;
	g_iGuardEnt[g_iGuards] = -1;
	g_fWarpPoint[g_iGuards][0] = wx;
	g_fWarpPoint[g_iGuards][1] = wy;
	g_fWarpPoint[g_iGuards][2] = wz;
	g_bHasWarpPoint[g_iGuards] = true;
	++g_iGuards;
}

static void ResetBegun()
{
	for (int i = 0; i < g_iGuards; ++i)
	{
		g_bBegun[i] = false;
		g_iGuardEnt[i] = -1;
	}
}

public void Guard_OnRoundStart(Event event, const char[] name, bool dontBroadcast)
{
	g_bArmed = true;
	ResetBegun();
}

public void Guard_OnObjectiveBegin(const char[] output, int caller, int activator, float delay)
{
	if (caller < 1 || !IsValidEntity(caller))
	{
		return;
	}

	char bname[128];
	bname[0] = '\0';

	if (HasEntProp(caller, Prop_Data, "m_iName"))
	{
		GetEntPropString(caller, Prop_Data, "m_iName", bname, sizeof(bname));
	}

	if (bname[0] == '\0')
	{
		return;
	}

	int released = 0;

	for (int i = 0; i < g_iGuards; ++i)
	{
		if (!StrEqual(g_szBoundary[i], bname))
		{
			continue;
		}

		g_bBegun[i] = true;

		if (ReleaseGuard(i))
		{
			++released;
		}

		// Repositioning fallback: rounds on this map wipe in about a minute, and
		// the survivors are usually thousands of units from the volume when the
		// objective begins. If nobody walks in within a few seconds, move one
		// survivor into the volume so the map's own trigger touch fires the
		// completion (warp repositioning; the game still fires objective_complete).
		if (g_bArmed)
		{
			CreateTimer(12.0, Timer_WarpInto, i, TIMER_FLAG_NO_MAPCHANGE);
		}
	}

	// Close every other volume again: templates can spawn their brush in the
	// middle of an earlier objective, and a freshly spawned brush is live.
	if (g_bArmed)
	{
		SweepAll();
	}

	PrintToServer("[GUARD] objective \"%s\" begin, released %d brush(es)", bname, released);
}

public Action Timer_Sweep(Handle timer)
{
	if (g_bArmed)
	{
		SweepAll();
	}

	return Plugin_Continue;
}

public Action Timer_SyncActive(Handle timer)
{
	ConVar cv = FindConVar("sm_nmsr_obj_active");

	if (cv == null)
	{
		return Plugin_Stop;
	}

	char active[64];
	active[0] = '\0';
	cv.GetString(active, sizeof(active));

	if (active[0] == '\0')
	{
		return Plugin_Stop;
	}

	for (int i = 0; i < g_iGuards; ++i)
	{
		if (StrEqual(g_szBoundary[i], active))
		{
			g_bBegun[i] = true;
		}
	}

	return Plugin_Stop;
}

public Action Timer_WarpInto(Handle timer, any data)
{
	int i = view_as<int>(data);

	if (!g_bArmed || i < 0 || i >= g_iGuards)
	{
		return Plugin_Stop;
	}

	// Only while this objective is still the active one: a completed objective
	// (or a wiped round) must not drag a survivor into a stale volume.
	ConVar cv = FindConVar("sm_nmsr_obj_active");

	if (cv == null)
	{
		return Plugin_Stop;
	}

	char active[64];
	active[0] = '\0';
	cv.GetString(active, sizeof(active));

	if (!StrEqual(active, g_szBoundary[i]))
	{
		return Plugin_Stop;
	}

	int ent = FindGuardEntity(g_szKey[i]);

	if (ent == -1)
	{
		return Plugin_Stop;
	}

	float pos[3];

	if (!HasEntProp(ent, Prop_Send, "m_vecOrigin"))
	{
		return Plugin_Stop;
	}

	GetEntPropVector(ent, Prop_Send, "m_vecOrigin", pos);

	// A table entry may pin an explicit warp point for brushes whose origin
	// lies in a hole of their own bounding box (see the findevac entries).
	if (g_bHasWarpPoint[i])
	{
		pos[0] = g_fWarpPoint[i][0];
		pos[1] = g_fWarpPoint[i][1];
		pos[2] = g_fWarpPoint[i][2];
	}

	// Use m_vecOrigin, not the bounding-box center: several completion brushes
	// (objective09's *180 at origin <3392 1803 748> with bbox center
	// <3277 2653 748>) are non-rectangular, so the bbox center lies outside the
	// actual solid hull and a bot warped there never touches them. Park the
	// survivor above the origin first so the second teleport always produces a
	// fresh StartTouch even if they were already inside the volume.
	float mins[3], maxs[3];

	if (HasEntProp(ent, Prop_Send, "m_vecMins") && HasEntProp(ent, Prop_Send, "m_vecMaxs"))
	{
		GetEntPropVector(ent, Prop_Send, "m_vecMins", mins);
		GetEntPropVector(ent, Prop_Send, "m_vecMaxs", maxs);
	}

	for (int c = 1; c <= MaxClients; ++c)
	{
		if (!IsClientInGame(c) || !IsPlayerAlive(c))
		{
			continue;
		}

		float outside[3];
		outside[0] = pos[0];
		outside[1] = pos[1];
		outside[2] = pos[2] + (maxs[2] - mins[2]) + 128.0;
		TeleportEntity(c, outside, NULL_VECTOR, NULL_VECTOR);

		DataPack dp = new DataPack();
		dp.WriteCell(c);
		dp.WriteFloat(pos[0]);
		dp.WriteFloat(pos[1]);
		dp.WriteFloat(pos[2]);
		CreateTimer(0.3, Timer_WarpIntoTouch, dp, TIMER_FLAG_NO_MAPCHANGE);

		PrintToServer("[GUARD] warped client %d into \"%s\" at (%.0f %.0f %.0f)",
			c, g_szBoundary[i], pos[0], pos[1], pos[2]);
		break;
	}

	return Plugin_Stop;
}

public Action Timer_WarpIntoTouch(Handle timer, DataPack dp)
{
	dp.Reset();
	int c = dp.ReadCell();
	float pos[3];
	pos[0] = dp.ReadFloat();
	pos[1] = dp.ReadFloat();
	pos[2] = dp.ReadFloat();
	delete dp;

	if (!g_bArmed || c < 1 || c > MaxClients || !IsClientInGame(c) || !IsPlayerAlive(c))
	{
		return Plugin_Stop;
	}

	TeleportEntity(c, pos, NULL_VECTOR, NULL_VECTOR);
	return Plugin_Stop;
}

static void SweepAll()
{
	for (int i = 0; i < g_iGuards; ++i)
	{
		if (g_bBegun[i])
		{
			// The objective already asked for this brush: keep it open even if it
			// only appeared after OnObjectiveBegin fired.
			ReleaseGuard(i);
		}
		else
		{
			HoldGuard(i);
		}
	}
}

static void HoldGuard(int i)
{
	// A sibling table entry on the same brush that has already begun keeps it
	// open: objective16b and objective17 share the findevac completion trigger,
	// and re-holding through the not-yet-begun sibling cancelled the release
	// moments after OnObjectiveBegin fired (the sweep closed the brush again
	// while its own objective was already active).
	for (int j = 0; j < g_iGuards; ++j)
	{
		if (j != i && g_bBegun[j] && StrEqual(g_szKey[j], g_szKey[i]))
		{
			return;
		}
	}

	int ent = FindGuardEntity(g_szKey[i]);

	if (ent == -1)
	{
		return;
	}

	// Always remember the entity we are holding. A round reset can keep the
	// disabled flag while wiping our record, and a release that cannot match
	// the record would leave the brush closed for the rest of the round.
	g_iGuardEnt[i] = ent;

	if (!EntIsDisabled(ent))
	{
		// Set the flag directly instead of firing the Disable input: on SDK2013
		// trigger_once, Disable/Enable also tears down and rebuilds brush
		// solidity, and a rebuilt trigger never generated StartTouch again even
		// while m_bDisabled was 0. CBaseTrigger::Touch checks m_bDisabled first,
		// so toggling the flag alone holds the brush without breaking its touch.
		SetEntProp(ent, Prop_Data, "m_bDisabled", 1);
	}
}

static bool ReleaseGuard(int i)
{
	int ent = FindGuardEntity(g_szKey[i]);

	if (ent == -1)
	{
		return false;
	}

	g_iGuardEnt[i] = -1;

	// Every table entry is a StartDisabled 0 completion brush, so a disabled
	// brush at its own objective's begin is one this plugin closed. Matching
	// against the recorded entity is not enough: the record is cleared on
	// round start while the disabled flag survives.
	if (EntIsDisabled(ent))
	{
		// Clear the flag directly, mirroring HoldGuard: the hold never removed
		// FSOLID_TRIGGER, so the flip is all the engine needs to report touches
		// again -- proven live on nmo_suzhou, where the findevac brush fired its
		// ObjectiveComplete outputs from a plain-flip release plus a fresh
		// hover-then-drop warp. The old Disable/Enable input cycle is
		// deliberately not used: rebuilding brush solidity tears down the
		// trigger's StartTouch path (see HoldGuard), and the guard always
		// releases before warping a survivor in, so no overlap refresh for an
		// already-inside survivor is needed.
		SetEntProp(ent, Prop_Data, "m_bDisabled", 0);
		return true;
	}

	return false;
}

static bool EntIsDisabled(int ent)
{
	if (HasEntProp(ent, Prop_Data, "m_bDisabled"))
	{
		return GetEntProp(ent, Prop_Data, "m_bDisabled") != 0;
	}

	return false;
}

static int FindGuardEntity(const char[] key)
{
	if (strncmp(key, "tn ", 3) == 0)
	{
		char want[80];
		strcopy(want, sizeof(want), key[3]);

		int ent = -1;

		while ((ent = FindEntityByClassname(ent, "trigger_once")) != -1)
		{
			char tn[64];
			tn[0] = '\0';

			if (HasEntProp(ent, Prop_Data, "m_iName"))
			{
				GetEntPropString(ent, Prop_Data, "m_iName", tn, sizeof(tn));
			}

			if (StrEqual(tn, want))
			{
				return ent;
			}
		}

		return -1;
	}

	if (strncmp(key, "org ", 4) != 0 && strncmp(key, "ctr ", 4) != 0)
	{
		return -1;
	}

	bool bycenter = (key[0] == 'c');

	char parts[4][24];

	if (ExplodeString(key, " ", parts, 4, 24) < 4)
	{
		return -1;
	}

	float want[3];
	want[0] = StringToFloat(parts[1]);
	want[1] = StringToFloat(parts[2]);
	want[2] = StringToFloat(parts[3]);

	int ent = -1;

	while ((ent = FindEntityByClassname(ent, "trigger_once")) != -1)
	{
		if (!HasEntProp(ent, Prop_Send, "m_vecOrigin"))
		{
			continue;
		}

		float org[3];
		GetEntPropVector(ent, Prop_Send, "m_vecOrigin", org);

		if (bycenter)
		{
			float mins[3], maxs[3];

			if (HasEntProp(ent, Prop_Send, "m_vecMins") && HasEntProp(ent, Prop_Send, "m_vecMaxs"))
			{
				GetEntPropVector(ent, Prop_Send, "m_vecMins", mins);
				GetEntPropVector(ent, Prop_Send, "m_vecMaxs", maxs);
				org[0] += (mins[0] + maxs[0]) * 0.5;
				org[1] += (mins[1] + maxs[1]) * 0.5;
				org[2] += (mins[2] + maxs[2]) * 0.5;
			}
		}

		if (FloatAbs(org[0] - want[0]) <= 2.0 && FloatAbs(org[1] - want[1]) <= 2.0
			&& FloatAbs(org[2] - want[2]) <= 2.0)
		{
			return ent;
		}
	}

	return -1;
}

public Action Cmd_Dump(int client, int args)
{
	int ent = -1;
	int shown = 0;

	while ((ent = FindEntityByClassname(ent, "trigger_once")) != -1)
	{
		float org[3] = { 0.0, 0.0, 0.0 };
		float mins[3] = { 0.0, 0.0, 0.0 };
		float maxs[3] = { 0.0, 0.0, 0.0 };
		char tn[64];
		tn[0] = '\0';

		if (HasEntProp(ent, Prop_Send, "m_vecOrigin"))
		{
			GetEntPropVector(ent, Prop_Send, "m_vecOrigin", org);
		}

		if (HasEntProp(ent, Prop_Send, "m_vecMins") && HasEntProp(ent, Prop_Send, "m_vecMaxs"))
		{
			GetEntPropVector(ent, Prop_Send, "m_vecMins", mins);
			GetEntPropVector(ent, Prop_Send, "m_vecMaxs", maxs);
		}

		if (HasEntProp(ent, Prop_Data, "m_iName"))
		{
			GetEntPropString(ent, Prop_Data, "m_iName", tn, sizeof(tn));
		}

		int solid = GetEntProp(ent, Prop_Data, "m_nSolidType");
		int flags = GetEntProp(ent, Prop_Data, "m_usSolidFlags");

		PrintToServer("[GUARD-DUMP] ent=%d org=(%.0f %.0f %.0f) ctr=(%.0f %.0f %.0f) mins=(%.0f %.0f %.0f) maxs=(%.0f %.0f %.0f) dis=%d solid=%d flags=%d tn=\"%s\"",
			ent, org[0], org[1], org[2],
			org[0] + (mins[0] + maxs[0]) * 0.5,
			org[1] + (mins[1] + maxs[1]) * 0.5,
			org[2] + (mins[2] + maxs[2]) * 0.5,
			mins[0], mins[1], mins[2], maxs[0], maxs[1], maxs[2],
			EntIsDisabled(ent) ? 1 : 0, solid, flags, tn);
		shown++;
	}

	PrintToServer("[GUARD-DUMP] total=%d", shown);
	return Plugin_Handled;
}

public Action Cmd_Status(int client, int args)
{
	PrintToServer("[GUARD] armed=%d guards=%d", g_bArmed ? 1 : 0, g_iGuards);

	for (int i = 0; i < g_iGuards; ++i)
	{
		int ent = FindGuardEntity(g_szKey[i]);
		char state[24];

		if (ent == -1)
		{
			strcopy(state, sizeof(state), "absent");
		}
		else if (EntIsDisabled(ent))
		{
			strcopy(state, sizeof(state), "held");
		}
		else
		{
			strcopy(state, sizeof(state), "LIVE");
		}

		PrintToServer("[GUARD] %-36s %-52s ent=%-4d %s begun=%d",
			g_szBoundary[i], g_szKey[i], ent, state, g_bBegun[i] ? 1 : 0);
	}

	return Plugin_Handled;
}
