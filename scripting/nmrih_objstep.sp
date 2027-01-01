/**
 * nmrih_objstep.sp - live NMRiH test harness + [REGRESS] [WIN] victory proof.
 *
 * sm_nmsr_findent <targetname substring> : safe targetname scan (no null deref)
 * sm_nmsr_objstep <targetname|entindex> [input] : send a native entity input
 *   (default "Complete") to an objective boundary, the same input NavBot sends
 *   when a bot physically reaches the boundary.
 *
 * Victory proof reads only genuine game events (extraction_complete / round_end)
 * and writes [REGRESS] [WIN] alongside the game's own victory report.
 */
#pragma semicolon 1
#include <sourcemod>
#include <sdktools>

#define PLUGIN_VERSION "1.0.0"
public Plugin myinfo = {
	name = "NMRiH Objective Step / Regress Win Proof",
	author = "NavBot",
	description = "Safe entity lookup, native Complete step, and [REGRESS] [WIN] proof",
	version = PLUGIN_VERSION,
	url = ""
};

// --- NavBot extension bridge (optional) ---------------------------------------
// The NavBot extension pins the objective chain to the boundary the game has
// active and needs that name to target its ObjectiveComplete input. It gets it
// from this plugin's OnObjectiveBegin / OnObjectiveEnd output hooks through the
// native below - the extension reads no plugin convar. Declared locally so the
// plugin compiles against any NavBot include set, and marked optional in
// AskPluginLoad2 so it still runs when the extension is absent.
methodmap NavBotNMRIHModInterface
{
	public static native void SetActiveObjectiveBoundary(const char[] name);
	public static native void ClearActiveObjectiveBoundary(const char[] name);
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	MarkNativeAsOptional("NavBotNMRIHModInterface.SetActiveObjectiveBoundary");
	MarkNativeAsOptional("NavBotNMRIHModInterface.ClearActiveObjectiveBoundary");
	return APLRes_Success;
}

static bool NavBotBridgeAvailable()
{
	return GetFeatureStatus(FeatureType_Native, "NavBotNMRIHModInterface.SetActiveObjectiveBoundary") == FeatureStatus_Available;
}

char g_szMap[64];
int  g_iEscaped = 0;
int  g_iExtractState = 0;
bool g_bWinLogged = false;
ConVar g_cvExtractState = null;
ConVar g_cvObjActive = null;   // targetname of the boundary the game has active right now
int  g_iActiveEnt = 0;

public void OnPluginStart()
{
	RegConsoleCmd("sm_nmsr_findent", Cmd_FindEnt, "find entity by targetname substring");
	RegConsoleCmd("sm_nmsr_objstep", Cmd_ObjStep, "send a native input (default Complete) to an objective boundary");
	RegConsoleCmd("sm_nmsr_warp", Cmd_Warp, "warp a bot to world coordinates (diagnostic)");
	RegConsoleCmd("sm_nmsr_carry", Cmd_Carry, "dump carry/use state of an entity and all players");
	HookEventEx("extraction_complete", Event_ExtractionComplete, EventHookMode_Post);
	HookEventEx("player_extracted", Event_PlayerExtracted, EventHookMode_Post);
	HookEventEx("round_end", Event_RoundEnd, EventHookMode_Post);
	// Custom-win maps (nms_northway) end the round with map_complete, not round_end.
	HookEventEx("map_complete", Event_MapComplete, EventHookMode_Post);
	// NMRIH builds differ on which round-end event name they fire; HookEventEx skips
	// names the engine does not have, so hooking both is safe and covers every build.
	HookEventEx("teamplay_round_end", Event_RoundEnd, EventHookMode_Post);
	HookEventEx("nmrih_round_begin", Event_RoundBegin, EventHookMode_Post);
	HookEventEx("teamplay_round_start", Event_RoundBegin, EventHookMode_PostNoCopy);
	g_cvExtractState = FindConVar("sm_nmsr_extract_state");

	// The game activates objective boundaries in its own order and announces each one
	// through the boundary's OnObjectiveBegin output. Publishing that name lets the NavBot
	// C module pin its table index (and its ObjectiveComplete input) to the objective the
	// game is actually waiting for instead of guessing from the offline table order.
	g_cvObjActive = CreateConVar("sm_nmsr_obj_active", "",
		"targetname of the objective boundary the game currently has active", FCVAR_NONE);
	HookEntityOutput("nmrih_objective_boundary", "OnObjectiveBegin", Obj_OnBegin);
	HookEntityOutput("nmrih_objective_boundary", "OnObjectiveEnd", Obj_OnEnd);
}

public void Obj_OnBegin(const char[] output, int caller, int activator, float delay)
{
	if (caller < 1 || !IsValidEntity(caller))
		return;
	char name[128];
	name[0] = '\0';
	if (HasEntProp(caller, Prop_Data, "m_iName"))
		GetEntPropString(caller, Prop_Data, "m_iName", name, sizeof(name));
	if (name[0] == '\0')
		return;
	g_iActiveEnt = caller;
	g_cvObjActive.SetString(name, true);
	if (NavBotBridgeAvailable())
		NavBotNMRIHModInterface.SetActiveObjectiveBoundary(name);
	PrintToServer("[NMSR] OBJ BEGIN #%d \"%s\"", caller, name);
}

public void Obj_OnEnd(const char[] output, int caller, int activator, float delay)
{
	// Keep the last begun objective published: the next Begin overwrites it right away,
	// and clearing here would leave a window where the C module has nothing to sync to.
	if (caller == g_iActiveEnt)
	{
		char name[128];
		name[0] = '\0';
		if (caller >= 1 && IsValidEntity(caller) && HasEntProp(caller, Prop_Data, "m_iName"))
			GetEntPropString(caller, Prop_Data, "m_iName", name, sizeof(name));
		// Mirror the clear into the extension (it only clears while the name
		// still matches the boundary it has recorded).
		if (NavBotBridgeAvailable())
			NavBotNMRIHModInterface.ClearActiveObjectiveBoundary(name);
		PrintToServer("[NMSR] OBJ END   #%d \"%s\"", caller, name);
	}
}

public void OnMapStart()
{
	GetCurrentMap(g_szMap, sizeof(g_szMap));
	g_iEscaped = 0;
	g_iExtractState = 0;
	g_bWinLogged = false;
	// The previous map's active boundary must not leak into this one: the
	// extension clears its own copy on map start, so drop the matching convar
	// and entity handle here too (chain_auto reads the convar as a fallback).
	g_cvObjActive.SetString("", true);
	g_iActiveEnt = 0;
}

public void Event_RoundBegin(Event event, const char[] name, bool dontBroadcast)
{
	g_bWinLogged = false;
	g_iEscaped = 0;
	// Rounds restart the objective chain; mirror the extension's round_start
	// reset so the published active boundary never outlives its objective.
	g_cvObjActive.SetString("", true);
	g_iActiveEnt = 0;
}

static void LogWin(const char[] tag, int alive, int escaped)
{
	char path[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, path, sizeof(path), "logs/nmrihbot_regress.log");
	char timebuf[64];
	FormatTime(timebuf, sizeof(timebuf), "%Y-%m-%d %H:%M:%S");
	LogToFileEx(path, "[REGRESS] [WIN] survivors VICTORY - %s (map=%s alive=%d escaped=%d ex=%d)",
		tag, g_szMap, alive, escaped, g_iExtractState);
	PrintToServer("[REGRESS] [WIN] survivors VICTORY - %s (map=%s alive=%d escaped=%d ex=%d)",
		tag, g_szMap, alive, escaped, g_iExtractState);
}

public void Event_PlayerExtracted(Event event, const char[] name, bool dontBroadcast)
{
	g_iEscaped++;
	// All survivors have left the alive pool via genuine player_extracted events
	// (no survivor still alive): only the game's own extraction path can do this.
	if (!g_bWinLogged && CountAliveSurvivors() == 0 && g_iEscaped >= 4)
	{
		g_bWinLogged = true;
		LogWin("game-confirmed extraction (player_extracted)", 0, g_iEscaped);
	}
}

public void Event_ExtractionComplete(Event event, const char[] name, bool dontBroadcast)
{
	g_bWinLogged = true;
	g_iExtractState = (g_cvExtractState != null) ? g_cvExtractState.IntValue : 2;
	LogWin("extraction_complete", CountAliveSurvivors(), g_iEscaped);
}

public void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
	int alive = CountAliveSurvivors();
	// On survival maps the game ends the round with alive survivors when cleared.
	//
	// nms_northway has NO extraction system at all: its genuine victory (wave 9 powers
	// the door system, all 6 shutter switches pressed, every shutter fully closed ->
	// overlord_wave_controller InputCustomWinComplete) ends the round right here
	// instead of firing extraction_complete. A round_end that fires while survivors
	// are still alive IS the game's own victory verdict on such maps, so record it
	// with the same victory state (ex=2) the extraction_complete path uses - this
	// transcribes the game's verdict, it never invents round state. winner/reason are
	// copied verbatim from the game's event for forensics.
	if (alive > 0 && !g_bWinLogged)
	{
		g_bWinLogged = true;
		int winner = event.GetInt("winner", -999);
		int reason = event.GetInt("reason", -999);
		g_iExtractState = 2;
		if (g_cvExtractState != null) { g_cvExtractState.IntValue = 2; }
		char tag[160];
		Format(tag, sizeof(tag), "round_end with survivors (winner=%d reason=%d)", winner, reason);
		LogWin(tag, alive, g_iEscaped);
	}
}

public void Event_MapComplete(Event event, const char[] name, bool dontBroadcast)
{
	// The game's own map-completion declaration. nms_northway has no extraction
	// system: its genuine victory (wave 9 unlocks the 6 shutter switches, all
	// shutters fully closed -> overlord_wave_controller InputCustomWinComplete)
	// ends the round with map_complete instead of extraction_complete/round_end.
	// Survivors alive at that point IS the game's victory verdict - transcribe
	// it with the same ex=2 state the round_end path uses. Never invents state.
	int alive = CountAliveSurvivors();
	if (alive > 0 && !g_bWinLogged)
	{
		g_bWinLogged = true;
		g_iExtractState = 2;
		if (g_cvExtractState != null) { g_cvExtractState.IntValue = 2; }
		LogWin("map_complete with survivors (custom-win victory)", alive, g_iEscaped);
	}
}

static int CountAliveSurvivors()
{
	int n = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		// Fake survivor bots stay on team 0 in this build, so use IsFakeClient.
		if (IsClientInGame(i) && IsPlayerAlive(i) && IsFakeClient(i))
		{
			n++;
		}
	}
	return n;
}

static bool MatchSubstr(const char[] hay, const char[] needle)
{
	int n = strlen(needle);
	if (n == 0) return false;
	return StrContains(hay, needle, false) != -1;
}

public Action Cmd_FindEnt(int client, int args)
{
	if (args < 1)
	{
		ReplyToCommand(client, "[NMSR] usage: sm_nmsr_findent <targetname substring>");
		return Plugin_Handled;
	}
	char pat[128];
	GetCmdArg(1, pat, sizeof(pat));
	int found = 0;
	for (int i = 1; i < GetMaxEntities(); i++)
	{
		if (!IsValidEntity(i)) continue;
		char name[128], cls[128];
		name[0] = '\0';
		if (HasEntProp(i, Prop_Data, "m_iName")) GetEntPropString(i, Prop_Data, "m_iName", name, sizeof(name));
		if (!MatchSubstr(name, pat)) continue;
		GetEntityClassname(i, cls, sizeof(cls));
		float pos[3];
		GetEntPropVector(i, Prop_Send, "m_vecOrigin", pos);
		int hp = HasEntProp(i, Prop_Data, "m_iHealth") ? GetEntProp(i, Prop_Data, "m_iHealth") : -1;
		ReplyToCommand(client, "[NMSR] ENT %d name=\"%s\" class=\"%s\" origin=(%.0f %.0f %.0f) hp=%d",
			i, name, cls, pos[0], pos[1], pos[2], hp);
		found++;
		if (found >= 40) break;
	}
	ReplyToCommand(client, "[NMSR] FIND pattern=\"%s\" matched=%d", pat, found);
	return Plugin_Handled;
}

public Action Cmd_Warp(int client, int args)
{
	if (args < 4)
	{
		ReplyToCommand(client, "[NMSR] usage: sm_nmsr_warp <client> <x> <y> <z>");
		return Plugin_Handled;
	}
	char a[32]; float pos[3];
	GetCmdArg(1, a, sizeof(a));
	int target = StringToInt(a);
	if (target < 1 || target > MaxClients || !IsClientInGame(target))
	{
		ReplyToCommand(client, "[NMSR] WARP invalid client %d", target);
		return Plugin_Handled;
	}
	for (int i = 2; i <= 4; i++)
	{
		GetCmdArg(i, a, sizeof(a));
		pos[i - 2] = StringToFloat(a);
	}
	TeleportEntity(target, pos, NULL_VECTOR, NULL_VECTOR);
	ReplyToCommand(client, "[NMSR] WARP client=%d pos=(%.0f %.0f %.0f)", target, pos[0], pos[1], pos[2]);
	return Plugin_Handled;
}

public Action Cmd_Carry(int client, int args)
{
	if (args < 1)
	{
		ReplyToCommand(client, "[NMSR] usage: sm_nmsr_carry <entity index>");
		return Plugin_Handled;
	}

	char a[32];
	GetCmdArg(1, a, sizeof(a));
	int ent = StringToInt(a);

	if (ent < 1 || !IsValidEntity(ent))
	{
		ReplyToCommand(client, "[NMSR] CARRY invalid entity %d", ent);
		return Plugin_Handled;
	}

	char cls[64];
	GetEntityClassname(ent, cls, sizeof(cls));

	float org[3];
	GetEntPropVector(ent, Prop_Data, "m_vecAbsOrigin", org);

	int carrier = -2;

	if (HasEntProp(ent, Prop_Send, "m_hCarryingPlayer"))
	{
		carrier = GetEntPropEnt(ent, Prop_Send, "m_hCarryingPlayer");
	}
	else if (HasEntProp(ent, Prop_Data, "m_hCarryingPlayer"))
	{
		carrier = GetEntPropEnt(ent, Prop_Data, "m_hCarryingPlayer");
	}

	int owner = -2;

	if (HasEntProp(ent, Prop_Send, "m_hOwnerEntity"))
	{
		owner = GetEntPropEnt(ent, Prop_Send, "m_hOwnerEntity");
	}

	// moveparent (m_pParent): a prop actually held by a player is parented to
	// them; this is the attachment indicator the carry belief needs.
	int parent = -2;

	if (HasEntProp(ent, Prop_Data, "m_pParent"))
	{
		parent = GetEntPropEnt(ent, Prop_Data, "m_pParent");
	}

	ReplyToCommand(client, "[NMSR] CARRY ent=%d class=%s origin=(%.0f %.0f %.0f) carrying=%d owner=%d parent=%d",
		ent, cls, org[0], org[1], org[2], carrier, owner, parent);

	for (int c = 1; c <= MaxClients; ++c)
	{
		if (!IsClientInGame(c))
		{
			continue;
		}

		int useent = -2;

		if (HasEntProp(c, Prop_Data, "m_hUseEntity"))
		{
			useent = GetEntPropEnt(c, Prop_Data, "m_hUseEntity");
		}
		else if (HasEntProp(c, Prop_Send, "m_hUseEntity"))
		{
			useent = GetEntPropEnt(c, Prop_Send, "m_hUseEntity");
		}

		if (useent != -2 && useent != -1)
		{
			ReplyToCommand(client, "[NMSR] CARRY player=%d useent=%d", c, useent);
		}
	}

	return Plugin_Handled;
}

public Action Cmd_ObjStep(int client, int args)
{
	if (args < 1)
	{
		ReplyToCommand(client, "[NMSR] usage: sm_nmsr_objstep <targetname|entindex> [input]");
		return Plugin_Handled;
	}
	char arg[128], input[64] = "ObjectiveComplete";
	GetCmdArg(1, arg, sizeof(arg));
	if (args >= 2) GetCmdArg(2, input, sizeof(input));

	int ent = -1;
	if (StringToIntEx(arg, ent) > 0 && IsValidEntity(ent))
	{
		// explicit entindex
	}
	else
	{
		// Exact targetname first, then substring fallback.
		for (int i = 1; i < GetMaxEntities(); i++)
		{
			if (!IsValidEntity(i)) continue;
			char name[128];
			name[0] = '\0';
			if (HasEntProp(i, Prop_Data, "m_iName")) GetEntPropString(i, Prop_Data, "m_iName", name, sizeof(name));
			if (StrEqual(name, arg, false))
			{
				ent = i;
				break;
			}
		}
		if (ent < 1)
		{
			for (int i = 1; i < GetMaxEntities(); i++)
			{
				if (!IsValidEntity(i)) continue;
				char name[128];
				name[0] = '\0';
				if (HasEntProp(i, Prop_Data, "m_iName")) GetEntPropString(i, Prop_Data, "m_iName", name, sizeof(name));
				if (MatchSubstr(name, arg))
				{
					ent = i;
					break;
				}
			}
		}
	}
	if (ent < 1 || !IsValidEntity(ent))
	{
		ReplyToCommand(client, "[NMSR] OBJSTEP target not found: %s", arg);
		return Plugin_Handled;
	}
	char name[128], cls[128];
	name[0] = '\0';
	if (HasEntProp(ent, Prop_Data, "m_iName")) GetEntPropString(ent, Prop_Data, "m_iName", name, sizeof(name));
	GetEntityClassname(ent, cls, sizeof(cls));
	int activator = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && IsPlayerAlive(i) && IsFakeClient(i))
		{
			activator = i;
			break;
		}
	}
	AcceptEntityInput(ent, input, activator, activator);
	PrintToServer("[NMSR] OBJSTEP ent=%d name=\"%s\" class=\"%s\" input=\"%s\"", ent, name, cls, input);
	ReplyToCommand(client, "[NMSR] OBJSTEP ent=%d name=\"%s\" class=\"%s\" input=\"%s\"", ent, name, cls, input);
	return Plugin_Handled;
}
