/**
 * nmrih.sp - NMRiH-exclusive support plugin for NavBot (MOD_NMRIH).
 *
 * Provides:
 *  - zombie class list synchronization with NavBot's sensor scan list
 *  - objective / extraction / survival safe-zone tracking & forwards
 *  - NMRiH-aware bot quota & "joingame" watchdog
 *  - diagnostic commands: sm_nmrih_status / sm_nmrih_reload / sm_nmrih_objectives
 *
 * Compatible with SourceMod 1.12+, NavBot extension with MOD_NMRIH support.
 */
#define PLUGIN_VERSION "1.0.0"

#include <sourcemod>
#include <sdktools>
#include <navbot>

#include "nmrih/zombies.sp"
#include "nmrih/objective.sp"
#include "nmrih/quota.sp"
#include "nmrih/loadout.sp"
#include "nmrih/filecmd.sp"

public Plugin myinfo =
{
	name = "NMRiH NavBot Support",
	author = "nmrih-navbot-support",
	description = "NMRiH exclusive game support for NavBot",
	version = PLUGIN_VERSION,
	url = "https://github.com/caxanga334/NavBot"
};

ConVar g_cvarEnabled;
ConVar g_cvarDebug;

public void OnPluginStart()
{
	g_cvarEnabled = CreateConVar("nmrih_enabled", "1", "Enable NMRiH NavBot support plugin.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvarDebug   = CreateConVar("nmrih_debug", "0", "Log verbose NMRiH NavBot diagnostics.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	AutoExecConfig(true, "nmrih");

	RegAdminCmd("sm_nmrih_status", Cmd_Status, ADMFLAG_GENERIC, "Print NMRiH NavBot support status.");
	RegAdminCmd("sm_nmrih_reload", Cmd_Reload, ADMFLAG_GENERIC, "Reload NMRiH zombie class list.");
	RegAdminCmd("sm_nmrih_objectives", Cmd_Objectives, ADMFLAG_GENERIC, "List NMRiH map objective entities.");

	NMRiH_Zombies_OnPluginStart();
	NMRiH_Objective_OnPluginStart();
	NMRiH_Quota_OnPluginStart();
	NMRiH_Loadout_OnPluginStart();
	NMRiH_FileCmd_OnPluginStart();

	HookEventEx("teamplay_round_start", Event_RoundStart);
	HookEventEx("round_start", Event_RoundStart);
	HookEventEx("round_end", Event_RoundEnd);
	HookEventEx("objective_complete", Event_ObjectiveComplete);
	HookEventEx("objective_fail", Event_ObjectiveFail);
	HookEventEx("extraction_begin", Event_ExtractionBegin);
	HookEventEx("extraction_complete", Event_ExtractionComplete);
	HookEventEx("extraction_expire", Event_ExtractionExpire);
	HookEventEx("player_join_game", Event_PlayerJoinGame);
	HookEventEx("player_death", Event_PlayerDeath);
	HookEventEx("npc_killed", Event_NpcKilled);

	LogMessage("[nmrih] plugin loaded (v%s)", PLUGIN_VERSION);
}

public void OnConfigsExecuted()
{
	if (!g_cvarEnabled.BoolValue)
		return;

	NMRiH_Zombies_LoadConfig();
	NMRiH_Quota_Apply();
	NMRiH_Loadout_StartTimer();
	NMRiH_FileCmd_StartTimer();
}

public void OnMapStart()
{
	NMRiH_Objective_OnMapStart();
	NMRiH_Quota_OnMapStart();
	NMRiH_Loadout_StartTimer();
	NMRiH_FileCmd_OnMapStart();
}

public void OnMapEnd()
{
	NMRiH_Objective_OnMapEnd();
	NMRiH_Quota_OnMapEnd();
}

public Action Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	if (!g_cvarEnabled.BoolValue)
		return Plugin_Continue;

	NMRiH_Objective_Refresh();
	NMRiH_Quota_Apply();
	return Plugin_Continue;
}

public Action Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
	NMRiH_Objective_SetRoundActive(false);
	return Plugin_Continue;
}

public Action Event_ObjectiveComplete(Event event, const char[] name, bool dontBroadcast)
{
	NMRiH_Objective_Refresh();
	NMRiH_Objective_FireCompleted();
	return Plugin_Continue;
}

public Action Event_ObjectiveFail(Event event, const char[] name, bool dontBroadcast)
{
	NMRiH_Objective_Refresh();
	return Plugin_Continue;
}

public Action Event_ExtractionBegin(Event event, const char[] name, bool dontBroadcast)
{
	NMRiH_Objective_SetExtraction(true);
	return Plugin_Continue;
}

public Action Event_ExtractionComplete(Event event, const char[] name, bool dontBroadcast)
{
	NMRiH_Objective_SetExtraction(false);
	return Plugin_Continue;
}

public Action Event_ExtractionExpire(Event event, const char[] name, bool dontBroadcast)
{
	NMRiH_Objective_SetExtraction(false);
	return Plugin_Continue;
}

public Action Event_PlayerJoinGame(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (g_cvarDebug.BoolValue && client > 0 && IsFakeClient(client))
	{
		LogMessage("[nmrih] bot '%N' joined survivors (team=%d)", client, GetClientTeam(client));
	}
	return Plugin_Continue;
}

public Action Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
	if (g_cvarDebug.BoolValue)
	{
		int victim = GetClientOfUserId(event.GetInt("userid"));
		int attacker = GetClientOfUserId(event.GetInt("attacker"));
		char wpn[64];
		event.GetString("weapon", wpn, sizeof(wpn));
		if (victim > 0 && IsFakeClient(victim))
		{
			LogMessage("[nmrih] bot '%N' died (attacker=%N weapon=%s)", victim, attacker, wpn);
		}
	}
	return Plugin_Continue;
}

public Action Event_NpcKilled(Event event, const char[] name, bool dontBroadcast)
{
	if (g_cvarDebug.BoolValue)
	{
		char classname[64];
		event.GetString("classname", classname, sizeof(classname));
		LogMessage("[nmrih] zombie killed: %s", classname);
	}
	return Plugin_Continue;
}

public Action Cmd_Status(int client, int args)
{
	char modname[64];
	NavBotModInterface.GetModName(modname, sizeof(modname));

	char map[PLATFORM_MAX_PATH];
	GetCurrentMap(map, sizeof(map));

	char modename[32];
	NMRiH_Objective_GetModeName(modename, sizeof(modename));
	ReplyToCommand(client, "[nmrih] NavBot mod: %s | map: %s | mode: %s",
		modname, map, modename);
	ReplyToCommand(client, "[nmrih] objectives=%d extraction=%d zombies_registered=%d bots=%d quota=%d",
		NMRiH_Objective_Count(), NMRiH_Objective_IsExtractionActive() ? 1 : 0,
		NMRiH_Zombies_Count(), NMRiH_Quota_GetBotCount(), NMRiH_Quota_GetTarget());
	return Plugin_Handled;
}

public Action Cmd_Reload(int client, int args)
{
	int count = NMRiH_Zombies_LoadConfig();
	ReplyToCommand(client, "[nmrih] reloaded %d zombie classnames into NavBot sensor list.", count);
	return Plugin_Handled;
}

public Action Cmd_Objectives(int client, int args)
{
	NMRiH_Objective_Dump(client);
	return Plugin_Handled;
}


