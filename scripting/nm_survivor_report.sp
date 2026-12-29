/**
 * nm_survivor_report.sp - standalone SourceMod reporter for NMRiH survivor combat / extraction.
 *
 * Events and fields verified against nmrih/resource/modevents.res:
 *   npc_killed        : entidx killeridx isturned weaponid npctype
 *   player_extracted  : player_id from_zone
 *   extraction_begin / extraction_complete / extraction_expire
 *   objective_complete: id name force_extract
 *   objective_fail    : id name
 *   state_change      : state game_type
 *
 * All output uses the [NMSR] prefix and prints to the server console only - no chat, no game state changes.
 * Note: killeridx is an entity index (1..MaxClients is a player/bot), not a userid.
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>

#define PLUGIN_VERSION "1.2.0"
#define STR_LEN 128

public Plugin myinfo =
{
	name = "NMRiH Survivor Kill / Extract Reporter",
	author = "NavBot",
	description = "Console reporting for survivor bot NPC kills, objectives, extraction success and failure.",
	version = PLUGIN_VERSION,
	url = ""
};

ConVar g_cvVerbose = null;
ConVar g_cvDiag = null;
ConVar g_cvEyeDiag = null;
int g_iEyeDiagCursor = 0;
int g_iEyeDiagClient = 0;
// Read-only bridge for the C module (NavBot extension): ConVars are engine objects, no SourceMod API hook involved.
ConVar g_cvObjDone = null;
ConVar g_cvObjLastId = null;
ConVar g_cvObjLastName = null;
ConVar g_cvExtractState = null;

int g_iKills[MAXPLAYERS + 1];
int g_iNpcKillsByType[32];
int g_iTotalKills = 0;
int g_iEscaped = 0;
int g_iDeaths = 0;
int g_iObjectives = 0;
int g_iObjectiveFails = 0;
int g_iEscapeEnts = 0;
bool g_bFailReported = false;
bool g_bExtractionOpen = false;
// Per-round win dedup: set by the first victory path that fires (extraction_complete,
// round_end with survivors, or map_complete) so the others cannot double-log.
bool g_bWinLogged = false;
float g_fRoundStartTime = 0.0;
char g_szMap[64];

// sm_nmsr_diag diagnostic: is the OnTakeDamage hook firing? (distinguishes "hook inactive" from "zombies not losing HP").
int g_iDmgEvents = 0;

// npc_killed is unreliable in NMRiH for script/environment kills: NPC HP can reach zero and the entity be removed without firing the event.
// Kill attribution therefore uses SDKHook_OnTakeDamage for lethal damage; npc_killed is diagnostic only.
#define MAX_NPC_TRACK 2048
int g_iNpcLastAttacker[MAX_NPC_TRACK];
float g_fNpcLastHitTime[MAX_NPC_TRACK];
bool g_bNpcCounted[MAX_NPC_TRACK];

// Survivor damage tracking: player_death carries no NPC attacker, so record the last damaging entity
// (an NPC entindex > MaxClients, a player, or 0 = world/environment) to expand DEATH lines with
// zombie type / cause of death / headshot / distance.
int g_iPlLastAttackerEnt[MAXPLAYERS + 1];
float g_fPlLastHitTime[MAXPLAYERS + 1];
int g_iPlLastDmgType[MAXPLAYERS + 1];
float g_fPlLastHitPos[MAXPLAYERS + 1][3];
bool g_bPlDmgHooked[MAXPLAYERS + 1];

public void OnPluginStart()
{
	g_cvVerbose = CreateConVar("sm_nmsr_verbose", "1", "1 = print every kill/extract/objective to server console", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvDiag = CreateConVar("sm_nmsr_diag", "0", "1 = print OnTakeDamage hook activity every 5s to server console", FCVAR_NONE, true, 0.0, true, 1.0);
	g_cvEyeDiag = CreateConVar("sm_nmsr_eyed", "0", "1 = trace each bot's eye direction and log what it hits + aim error to nearest zombie (SM log)", FCVAR_NONE, true, 0.0, true, 1.0);
	CreateTimer(5.0, Timer_Diag, _, TIMER_REPEAT);
	g_cvObjDone = CreateConVar("sm_nmsr_obj_done", "0", "number of completed objectives (written by this plugin, read by the NavBot C module)", FCVAR_NOTIFY, true, 0.0, true, 512.0);
	g_cvObjLastId = CreateConVar("sm_nmsr_obj_last_id", "-1", "last completed objective id (read by the NavBot C module)", FCVAR_NOTIFY);
	g_cvObjLastName = CreateConVar("sm_nmsr_obj_last_name", "", "last completed objective name (read by the NavBot C module)", FCVAR_NOTIFY);
	g_cvExtractState = CreateConVar("sm_nmsr_extract_state", "0", "extraction state: 0 idle 1 window open 2 success 3 failure (read by the NavBot C module)", FCVAR_NOTIFY, true, 0.0, true, 3.0);

	HookEvent("npc_killed", Event_NpcKilled, EventHookMode_Post);
	HookEvent("player_death", Event_PlayerDeath, EventHookMode_Post);
	HookEventEx("player_spawn", Event_PlayerSpawn, EventHookMode_Post);
	HookEventEx("player_extracted", Event_PlayerExtracted, EventHookMode_Post);
	HookEventEx("extraction_begin", Event_ExtractionBegin, EventHookMode_Post);
	HookEventEx("extraction_complete", Event_ExtractionComplete, EventHookMode_Post);
	HookEventEx("extraction_expire", Event_ExtractionExpire, EventHookMode_Post);
	HookEventEx("objective_complete", Event_ObjectiveComplete, EventHookMode_Post);
	HookEventEx("objective_fail", Event_ObjectiveFail, EventHookMode_Post);
	HookEventEx("state_change", Event_StateChange, EventHookMode_Post);
	HookEventEx("nmrih_round_begin", Event_RoundBegin, EventHookMode_Post);
	HookEventEx("teamplay_round_start", Event_RoundBegin, EventHookMode_PostNoCopy);
	HookEventEx("round_end", Event_RoundEnd, EventHookMode_Post);
	// Custom-win maps (nms_northway) end the round with map_complete, not round_end.
	HookEventEx("map_complete", Event_MapComplete, EventHookMode_Post);

	RegConsoleCmd("sm_nmsr_status", Cmd_Status, "print survivor kills / objectives / extraction stats");
	RegConsoleCmd("sm_nmsr_reset", Cmd_Reset, "reset stats");
	RegConsoleCmd("sm_nmsr_spawntest", Cmd_SpawnTest, "spawn test zombies");
	RegConsoleCmd("sm_nmsr_killtest", Cmd_KillTest, "let a bot deal a lethal hit to the nearest npc");
	RegConsoleCmd("sm_nmsr_scan", Cmd_Scan, "scan entities by classname substring");
	RegConsoleCmd("sm_nmsr_gr", Cmd_GameRules, "dump gamerules / game state datamap state fields");

	g_szMap[0] = '\0';
	GetCurrentMap(g_szMap, sizeof(g_szMap));

	PrintToServer("[NMSR] reporter loaded v%s (npc_killed / player_extracted / extraction_* / objective_*)", PLUGIN_VERSION);
	ScanEscapeEntities();
}

public Action Timer_Diag(Handle timer)
{
	if (g_cvDiag == null || !g_cvDiag.BoolValue)
	{
		return Plugin_Continue;
	}

	int npcs = 0;
	int zombies = 0;
	int zombiehp = 0;
	int maxents = GetMaxEntities();

	for (int i = MaxClients + 1; i < maxents; i++)
	{
		if (!IsValidEntity(i) || i >= MAX_NPC_TRACK)
		{
			continue;
		}

		if (g_iNpcLastAttacker[i] != 0)
		{
			npcs++;
		}

		char cls[64];
		cls[0] = '\0';
		GetEdictClassname(i, cls, sizeof(cls));

		if (StrContains(cls, "npc_nmrih", false) != -1)
		{
			int hp = GetEntProp(i, Prop_Data, "m_iHealth");

			if (hp > 0)
			{
				zombies++;
				zombiehp += hp;
			}
		}
	}

	// LogMessage goes to the SM log file (logs/L*.log), NOT the server console:
	// periodic diagnostics must never flood console.log.
	LogMessage("[NMSR] DIAG dmg_events=%d npcs_seen=%d total_kills=%d zombies_alive=%d zombie_hp=%d",
		g_iDmgEvents, npcs, g_iTotalKills, zombies, zombiehp);
	g_iDmgEvents = 0;

	if (g_cvEyeDiag != null && g_cvEyeDiag.BoolValue)
	{
		RunEyeDiag();
	}

	return Plugin_Continue;
}

// Trace-filter callback for the eye-direction trace: skip the tracing bot itself
// so its own hitbox / viewmodel never blocks the sample.
public bool EyeDiagTraceFilter(int entity, int contentsMask)
{
	if (entity == g_iEyeDiagClient)
	{
		return false;
	}

	return true;
}

// Samples up to 3 live bots per tick: traces forward from each bot's real eye
// position along its real eye angles and logs the first thing hit, plus the
// angular error between the view direction and the nearest alive zombie. This
// separates "aim is wrong" from "shots don't connect" definitively.
void RunEyeDiag()
{
	int sampled = 0;
	int maxClients = MaxClients;

	for (int attempt = 0; attempt < maxClients && sampled < 3; attempt++)
	{
		int client = (g_iEyeDiagCursor % maxClients) + 1;
		g_iEyeDiagCursor++;

		if (!IsClientInGame(client) || !IsPlayerAlive(client))
		{
			continue;
		}

		sampled++;
		g_iEyeDiagClient = client;

		float eyePos[3];
		float eyeAng[3];
		GetClientEyePosition(client, eyePos);
		GetClientEyeAngles(client, eyeAng);

		float fwd[3];
		GetAngleVectors(eyeAng, fwd, NULL_VECTOR, NULL_VECTOR);

		float endPos[3];
		endPos[0] = eyePos[0] + fwd[0] * 3000.0;
		endPos[1] = eyePos[1] + fwd[1] * 3000.0;
		endPos[2] = eyePos[2] + fwd[2] * 3000.0;

		// Trace the eye direction.
		TR_TraceRayFilter(eyePos, endPos, MASK_SHOT, RayType_Infinite, EyeDiagTraceFilter);

		char hitCls[64];
		hitCls = "none/world";
		float hitDist = -1.0;
		int hitEnt = 0;

		if (TR_DidHit())
		{
			hitEnt = TR_GetEntityIndex();
			float hitPos[3];
			TR_GetEndPosition(hitPos);
			hitDist = GetVectorDistance(eyePos, hitPos);

			if (hitEnt > 0 && hitEnt <= GetMaxEntities())
			{
				GetEdictClassname(hitEnt, hitCls, sizeof(hitCls));
			}
			else
			{
				hitCls = "world";
			}
		}

		// Nearest alive zombie + angular error to its world-space center.
		float nearestDist = -1.0;
		int nearestZombie = 0;
		float nearestCenter[3] = { 0.0, 0.0, 0.0 };
		int maxEnts = GetMaxEntities();

		for (int i = MaxClients + 1; i < maxEnts; i++)
		{
			if (!IsValidEntity(i) || i >= MAX_NPC_TRACK)
			{
				continue;
			}

			char cls[64];
			GetEdictClassname(i, cls, sizeof(cls));

			if (StrContains(cls, "npc_nmrih", false) == -1)
			{
				continue;
			}

			if (GetEntProp(i, Prop_Data, "m_iHealth") <= 0)
			{
				continue;
			}

			float org[3];
			GetEntPropVector(i, Prop_Send, "m_vecOrigin", org);
			float d = GetVectorDistance(eyePos, org);

			if (nearestDist < 0.0 || d < nearestDist)
			{
				nearestDist = d;
				nearestZombie = i;
				// Approximate world-space center: origin + human-half-height.
				nearestCenter[0] = org[0];
				nearestCenter[1] = org[1];
				nearestCenter[2] = org[2] + 36.0;
			}
		}

		float aimErrDeg = -1.0;

		if (nearestZombie > 0)
		{
			float toTarget[3];
			toTarget[0] = nearestCenter[0] - eyePos[0];
			toTarget[1] = nearestCenter[1] - eyePos[1];
			toTarget[2] = nearestCenter[2] - eyePos[2];
			NormalizeVector(toTarget, toTarget);
			float dot = GetVectorDotProduct(fwd, toTarget);

			if (dot > 1.0)
			{
				dot = 1.0;
			}

			if (dot < -1.0)
			{
				dot = -1.0;
			}

			aimErrDeg = ArcCosine(dot) * (180.0 / 3.141592653589793);
		}

		LogMessage("[NMSR] EYEDIAG bot#%d eye=[%.0f %.0f %.0f] ang=[%.1f %.1f] hit=%s dist=%.0f nearestZ=%d zdist=%.0f aimErr=%.1fdeg",
			client, eyePos[0], eyePos[1], eyePos[2], eyeAng[0], eyeAng[1],
			hitCls, hitDist, nearestZombie, nearestDist, aimErrDeg);
	}
}

public void OnMapStart()
{
	ResetStats(false);
	GetCurrentMap(g_szMap, sizeof(g_szMap));
	ScanEscapeEntities();
	PrintToServer("[NMSR] map start: %s | escape anchors=%d", g_szMap, g_iEscapeEnts);
}

public void OnEntityCreated(int entity, const char[] classname)
{
	if (entity <= MaxClients || entity < 0)
	{
		return;
	}

	if (IsEscapeClass(classname))
	{
		SDKHook(entity, SDKHook_StartTouch, OnEscapeTouch);
	}

	if (StrContains(classname, "npc_nmrih", false) != -1 && entity < MAX_NPC_TRACK)
	{
		g_bNpcCounted[entity] = false;
		g_iNpcLastAttacker[entity] = 0;
		SDKHook(entity, SDKHook_OnTakeDamage, OnNpcTakeDamage);
	}
}

// NMRiH's npc_killed event does not fire reliably when HP reaches zero via script/environment damage.
// Lethal damage is detected in OnTakeDamage instead; npc_killed is only printed for diagnostics.
public Action OnNpcTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype, int &weapon, float damageForce[3], float damagePosition[3], int damagecustom)
{
	if (victim < 0 || victim >= MAX_NPC_TRACK)
	{
		return Plugin_Continue;
	}

	g_iDmgEvents++;

	if (attacker > 0 && attacker <= MaxClients)
	{
		g_iNpcLastAttacker[victim] = attacker;
		g_fNpcLastHitTime[victim] = GetGameTime();
	}

// Lethal hit detected when damage >= current HP; g_bNpcCounted prevents double counting the same NPC.
// OnEntityCreated clears that flag when the entity index is reused.
	if (!g_bNpcCounted[victim])
	{
		int hp = GetEntProp(victim, Prop_Data, "m_iHealth");

		if (hp > 0 && damage >= float(hp))
		{
			g_bNpcCounted[victim] = true;
			g_iTotalKills++;

			if (attacker > 0 && attacker <= MaxClients && IsClientInGame(attacker))
			{
				g_iKills[attacker]++;

				char tag[STR_LEN];
				GetSurvivorTag(attacker, tag, sizeof(tag));

// Unknown weapon classname (e.g. fa_glock17): NMRiH's damage event carries weapon=-1.
// Fall back to the attacker's currently active weapon.
				char wname[48];

				if (weapon > MaxClients && IsValidEntity(weapon))
				{
					GetEdictClassname(weapon, wname, sizeof(wname));
				}
				else
				{
					int activeWeapon = GetEntPropEnt(attacker, Prop_Send, "m_hActiveWeapon");

					if (activeWeapon > MaxClients && IsValidEntity(activeWeapon))
					{
						GetEdictClassname(activeWeapon, wname, sizeof(wname));
					}
					else
					{
						Format(wname, sizeof(wname), "id%d", weapon);
					}
				}

// Zombie type + kill attribution (world/environment vs. NPC origin).
				char vcls[64];
				vcls[0] = '\0';
				if (IsValidEntity(victim))
				{
					GetEdictClassname(victim, vcls, sizeof(vcls));
				}

				float dist = -1.0;
				float aeye[3], vorg[3];
				// SM 1.13 treats these as void returns, so they cannot be chained
				// with && in a condition; call them as separate statements.
				GetClientEyePosition(attacker, aeye);
				if (GetEntPropVector(victim, Prop_Send, "m_vecOrigin", vorg))
				{
					dist = GetVectorDistance(aeye, vorg);
				}

				PrintToServer("[NMSR] KILL %s -> npc#%d class=%s weapon=%s dist=%.0f | kills=%d total=%d alive=%d",
					tag, victim, vcls[0] != '\0' ? vcls : "unknown", wname, dist,
					g_iKills[attacker], g_iTotalKills, CountAliveSurvivors());
			}
			else
			{
				char vcls[64];
				vcls[0] = '\0';
				if (IsValidEntity(victim))
				{
					GetEdictClassname(victim, vcls, sizeof(vcls));
				}

				char dtxt[24];
				GetDamageTypeText(damagetype, dtxt, sizeof(dtxt));

				PrintToServer("[NMSR] KILL world -> npc#%d class=%s cause=%s | total=%d",
					victim, vcls[0] != '\0' ? vcls : "unknown", dtxt, g_iTotalKills);
			}
		}
	}

	return Plugin_Continue;
}

// Survivor damage tracking: record the last damaging entity to expand player_death.
// Expansion adds zombie class / cause of death / distance; attacker is an NPC entity index
// (> MaxClients). When attacker <= 0, only the cause is recorded and Plugin_Continue is returned.
public Action OnPlayerTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype, int &weapon, float damageForce[3], float damagePosition[3], int damagecustom)
{
	if (victim <= 0 || victim > MaxClients)
	{
		return Plugin_Continue;
	}

	g_iPlLastAttackerEnt[victim] = (attacker > 0) ? attacker : 0;
	g_fPlLastHitTime[victim] = GetGameTime();
	g_iPlLastDmgType[victim] = damagetype;
	g_fPlLastHitPos[victim] = damagePosition;

	return Plugin_Continue;
}

public void Event_NpcKilled(Event event, const char[] name, bool dontBroadcast)
{
	int victim = GetEventInt(event, "entidx", -1);
	int killer = GetEventInt(event, "killeridx", -1);
	int npctype = GetEventInt(event, "npctype", -1);
	int weaponid = GetEventInt(event, "weaponid", -1);

// Verify npc_killed fields: entidx = killed NPC entity, killeridx = killer entity index (> MaxClients for survivor/other NPC).
	if (npctype >= 0 && npctype < sizeof(g_iNpcKillsByType))
	{
		g_iNpcKillsByType[npctype]++;
	}

// damage-track already counted this NPC - do not accumulate again.
	bool alreadyCounted = victim > 0 && victim < MAX_NPC_TRACK && g_bNpcCounted[victim];

	if (!alreadyCounted)
	{
		g_iTotalKills++;
	}

	char cls[64];
	cls[0] = '\0';

	if (victim > MaxClients && victim < MAX_NPC_TRACK && g_iNpcLastAttacker[victim] > 0)
	{
// Event did not report a kill - do not count it.
		if (killer <= 0 || killer > MaxClients)
		{
			killer = g_iNpcLastAttacker[victim];
		}
	}

	if (killer <= 0 || killer > MaxClients || !IsClientInGame(killer))
	{
		if (g_cvVerbose.BoolValue)
		{
			PrintToServer("[NMSR] KILL world/npc -> npc#%d npctype=%d weapon=%d | total=%d",
				victim, npctype, weaponid, g_iTotalKills);
		}

		return;
	}

	if (!alreadyCounted)
	{
		g_iKills[killer]++;
	}

// damage-track already printed the detailed KILL line (type/cause/distance); do not print a duplicate here.
	if (alreadyCounted)
	{
		return;
	}

	if (!g_cvVerbose.BoolValue)
	{
		return;
	}

	if (victim > MaxClients && IsValidEntity(victim))
	{
		GetEdictClassname(victim, cls, sizeof(cls));
	}

	char tag[STR_LEN];
	GetSurvivorTag(killer, tag, sizeof(tag));

	PrintToServer("[NMSR] KILL %s -> npc#%d class=%s npctype=%d weapon=%d | kills=%d total=%d alive=%d",
		tag, victim, cls[0] != '\0' ? cls : "unknown", npctype, weaponid,
		g_iKills[killer], g_iTotalKills, CountAliveSurvivors());
}


public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(GetEventInt(event, "userid", -1));

	if (client <= 0 || client > MaxClients)
	{
		return;
	}

	g_iDeaths++;
	int alive = CountAliveSurvivors();

	char tag[STR_LEN];
	GetSurvivorTag(client, tag, sizeof(tag));

// Last attacker / damage type may still be stale; only trust records within 10 seconds.
	char cause[128];
	cause[0] = '\0';
	int killerEnt = g_iPlLastAttackerEnt[client];
	float sinceHit = GetGameTime() - g_fPlLastHitTime[client];

	if (g_fPlLastHitTime[client] > 0.0 && sinceHit < 10.0)
	{
		if (killerEnt > MaxClients && IsValidEntity(killerEnt))
		{
			char zcls[64];
			GetEdictClassname(killerEnt, zcls, sizeof(zcls));

			float dist = -1.0;
			float vorg[3], zorg[3];
			// SM 1.13: GetEntPropVector is a void native, so it cannot be used as
			// a boolean expression; read both origins unconditionally.
			GetEntPropVector(client, Prop_Send, "m_vecOrigin", vorg);
			GetEntPropVector(killerEnt, Prop_Send, "m_vecOrigin", zorg);
			dist = GetVectorDistance(vorg, zorg);

			char dtxt[24];
			GetDamageTypeText(g_iPlLastDmgType[client], dtxt, sizeof(dtxt));
			Format(cause, sizeof(cause), "zombie %s (%s, dist=%.0f)", zcls, dtxt, dist);
		}
		else if (killerEnt > 0 && killerEnt <= MaxClients && IsClientInGame(killerEnt))
		{
			char aname[MAX_NAME_LENGTH];
			GetClientName(killerEnt, aname, sizeof(aname));
			Format(cause, sizeof(cause), "player %s", aname);
		}
		else
		{
			char dtxt[24];
			GetDamageTypeText(g_iPlLastDmgType[client], dtxt, sizeof(dtxt));
			Format(cause, sizeof(cause), "world (%s)", dtxt);
		}
	}

	PrintToServer("[NMSR] DEATH %s | by %s | deaths=%d alive=%d",
		tag, cause[0] != '\0' ? cause : "unknown", g_iDeaths, alive);

	if (alive <= 0 && !g_bFailReported)
	{
		g_bFailReported = true;
		if (g_cvExtractState != null) { g_cvExtractState.IntValue = 3; }
	PrintToServer("[NMSR] EXTRACTION FAILED reason=%s deaths=%d elapsed=%.1fs total_kills=%d",
			g_iEscaped > 0 ? "team_wiped_after_partial_escape" : "team_wiped",
			g_iDeaths,
			g_fRoundStartTime > 0.0 ? GetGameTime() - g_fRoundStartTime : -1.0,
			g_iTotalKills);
	}
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(GetEventInt(event, "userid", -1));

	if (client <= 0 || client > MaxClients)
	{
		return;
	}

// Every damage hit may track + lethal damage may fire OnTakeDamage hooks (SDKHook ordering).
	g_iPlLastAttackerEnt[client] = 0;
	g_fPlLastHitTime[client] = 0.0;
	g_iPlLastDmgType[client] = 0;

	if (!g_bPlDmgHooked[client])
	{
		SDKHook(client, SDKHook_OnTakeDamage, OnPlayerTakeDamage);
		g_bPlDmgHooked[client] = true;
	}

	if (!g_cvVerbose.BoolValue)
	{
		return;
	}

	char tag[STR_LEN];
	GetSurvivorTag(client, tag, sizeof(tag));
	PrintToServer("[NMSR] SPAWN %s | alive=%d", tag, CountAliveSurvivors());
}

public void Event_PlayerExtracted(Event event, const char[] name, bool dontBroadcast)
{
	int raw = GetEventInt(event, "player_id", -1);
	int client = -1;

	if (raw > 0 && raw <= MaxClients && IsClientInGame(raw))
	{
		client = raw;
	}
	else if (raw > 0)
	{
		client = GetClientOfUserId(raw);
	}

	bool fromzone = GetEventInt(event, "from_zone", 0) != 0;
	g_iEscaped++;

	char tag[STR_LEN];
	tag[0] = '\0';

	if (client > 0 && client <= MaxClients && IsClientInGame(client))
	{
		GetSurvivorTag(client, tag, sizeof(tag));
	}
	else
	{
		Format(tag, sizeof(tag), "unknown#%d", raw);
	}

	PrintToServer("[NMSR] ESCAPED %s from_zone=%d | escaped=%d alive=%d total_kills=%d",
		tag, fromzone ? 1 : 0, g_iEscaped, CountAliveSurvivors(), g_iTotalKills);
}

public void Event_ExtractionBegin(Event event, const char[] name, bool dontBroadcast)
{
	g_bExtractionOpen = true;
	if (g_cvExtractState != null) { g_cvExtractState.IntValue = 1; }
	PrintToServer("[NMSR] EXTRACTION WINDOW OPEN | alive=%d total_kills=%d", CountAliveSurvivors(), g_iTotalKills);
}

public void Event_ExtractionComplete(Event event, const char[] name, bool dontBroadcast)
{
	g_bExtractionOpen = false;
	g_bWinLogged = true;
	if (g_cvExtractState != null) { g_cvExtractState.IntValue = 2; }
	PrintToServer("[NMSR] EXTRACTION SUCCESS escaped=%d alive=%d deaths=%d elapsed=%.1fs total_kills=%d",
		g_iEscaped, CountAliveSurvivors(), g_iDeaths,
		g_fRoundStartTime > 0.0 ? GetGameTime() - g_fRoundStartTime : -1.0,
		g_iTotalKills);

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && g_iKills[i] > 0)
		{
			char tag[STR_LEN];
			GetSurvivorTag(i, tag, sizeof(tag));
			PrintToServer("[NMSR]   scoreboard %s kills=%d", tag, g_iKills[i]);
		}
	}
}

public void Event_ExtractionExpire(Event event, const char[] name, bool dontBroadcast)
{
	g_bExtractionOpen = false;
	if (g_cvExtractState != null) { g_cvExtractState.IntValue = 0; }

	if (!g_bFailReported)
	{
		g_bFailReported = true;
		if (g_cvExtractState != null) { g_cvExtractState.IntValue = 3; }
	PrintToServer("[NMSR] EXTRACTION FAILED reason=extraction_expired escaped=%d alive=%d deaths=%d total_kills=%d",
			g_iEscaped, CountAliveSurvivors(), g_iDeaths, g_iTotalKills);
	}
}

public void Event_ObjectiveComplete(Event event, const char[] name, bool dontBroadcast)
{
	int id = GetEventInt(event, "id", -1);
	char objname[STR_LEN];
	char force[STR_LEN];
	GetEventString(event, "name", objname, sizeof(objname), "");
	GetEventString(event, "force_extract", force, sizeof(force), "");

	g_iObjectives++;

	if (g_cvObjDone != null)
	{
		g_cvObjDone.IntValue = g_iObjectives;
		g_cvObjLastId.IntValue = id;
		g_cvObjLastName.SetString(objname);
	}

	PrintToServer("[NMSR] OBJECTIVE COMPLETE id=%d name=\"%s\" force_extract=\"%s\" | completed=%d alive=%d",
		id, objname, force, g_iObjectives, CountAliveSurvivors());
}

public void Event_ObjectiveFail(Event event, const char[] name, bool dontBroadcast)
{
	int id = GetEventInt(event, "id", -1);
	char objname[STR_LEN];
	GetEventString(event, "name", objname, sizeof(objname), "");

	g_iObjectiveFails++;
	PrintToServer("[NMSR] OBJECTIVE FAILED id=%d name=\"%s\" | fails=%d", id, objname, g_iObjectiveFails);
}

public void Event_StateChange(Event event, const char[] name, bool dontBroadcast)
{
	if (!g_cvVerbose.BoolValue)
	{
		return;
	}

	PrintToServer("[NMSR] STATE CHANGE state=%d game_type=%d", GetEventInt(event, "state", -1), GetEventInt(event, "game_type", -1));
}

public void Event_RoundBegin(Event event, const char[] name, bool dontBroadcast)
{
	ResetStats(false);
	g_fRoundStartTime = GetGameTime();
	PrintToServer("[NMSR] ROUND BEGIN map=%s survivors=%d", g_szMap, CountAliveSurvivors());
}

public void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
	char reason[STR_LEN];
	GetEventString(event, "reason", reason, sizeof(reason), "");

	int alive = CountAliveSurvivors();

	PrintToServer("[NMSR] ROUND END reason=\"%s\" alive=%d escaped=%d deaths=%d kills=%d objectives=%d",
		reason, alive, g_iEscaped, g_iDeaths, g_iTotalKills, g_iObjectives);

	if (alive > 0)
	{
		g_bWinLogged = true;
		PrintToServer("[NMSR] EXTRACTION SUCCESS survivors_alive=%d escaped=%d total_kills=%d", alive, g_iEscaped, g_iTotalKills);
	}
	else if (!g_bFailReported)
	{
		g_bFailReported = true;
		if (g_cvExtractState != null) { g_cvExtractState.IntValue = 3; }
	PrintToServer("[NMSR] EXTRACTION FAILED reason=no_survivors_alive deaths=%d escaped=%d total_kills=%d",
			g_iDeaths, g_iEscaped, g_iTotalKills);
	}
}

// The game's own map-completion declaration. Maps without an extraction system
// (nms_northway: custom-win survival - wave 9 unlocks the 6 shutter switches,
// all shutters fully closed -> overlord_wave_controller InputCustomWinComplete)
// end the round with map_complete instead of extraction_complete/round_end.
// Survivors still alive when the game declares the map complete IS the victory
// verdict; transcribe it with the same EXTRACTION SUCCESS line the other paths
// use. Observer-only: reads state, never touches it. Deduped per round.
public void Event_MapComplete(Event event, const char[] name, bool dontBroadcast)
{
	if (g_bWinLogged)
	{
		return;
	}

	int alive = CountAliveSurvivors();
	if (alive <= 0)
	{
		return;
	}

	g_bWinLogged = true;
	if (g_cvExtractState != null) { g_cvExtractState.IntValue = 2; }
	PrintToServer("[NMSR] EXTRACTION SUCCESS survivors_alive=%d escaped=%d total_kills=%d (custom-win map_complete)",
		alive, g_iEscaped, g_iTotalKills);

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && g_iKills[i] > 0)
		{
			char tag[STR_LEN];
			GetSurvivorTag(i, tag, sizeof(tag));
			PrintToServer("[NMSR]   scoreboard %s kills=%d", tag, g_iKills[i]);
		}
	}
}

public Action OnEscapeTouch(int entity, int other)
{
	if (other <= 0 || other > MaxClients || !IsClientInGame(other) || !IsPlayerAlive(other))
	{
		return Plugin_Continue;
	}

	char tag[STR_LEN];
	GetSurvivorTag(other, tag, sizeof(tag));
	PrintToServer("[NMSR] ESCAPE ZONE TOUCH %s at #%d | open=%d", tag, entity, g_bExtractionOpen ? 1 : 0);

	return Plugin_Continue;
}

void ScanEscapeEntities()
{
	g_iEscapeEnts = 0;
	int maxents = GetMaxEntities();

	for (int i = MaxClients + 1; i < maxents; i++)
	{
		if (!IsValidEntity(i))
		{
			continue;
		}

		char cls[STR_LEN];
		GetEdictClassname(i, cls, sizeof(cls));

		char tname[STR_LEN];
		GetEntPropString(i, Prop_Data, "m_iName", tname, sizeof(tname));

		if (IsEscapeClass(cls) || IsEscapeName(tname))
		{
			SDKHook(i, SDKHook_StartTouch, OnEscapeTouch);
			g_iEscapeEnts++;
		}
	}

	if (g_iEscapeEnts > 0)
	{
		PrintToServer("[NMSR] escape anchors hooked: %d", g_iEscapeEnts);
	}
}

bool IsEscapeClass(const char[] cls)
{
	if (StrContains(cls, "escape", false) != -1)
	{
		return true;
	}

	if (StrContains(cls, "evac", false) != -1)
	{
		return true;
	}

	if (StrContains(cls, "extraction", false) != -1)
	{
		return true;
	}

	return false;
}

bool IsEscapeName(const char[] tname)
{
	if (tname[0] == '\0')
	{
		return false;
	}

	if (StrContains(tname, "escape", false) != -1)
	{
		return true;
	}

	if (StrContains(tname, "evac", false) != -1)
	{
		return true;
	}

	if (StrContains(tname, "extract", false) != -1)
	{
		return true;
	}

	if (StrContains(tname, "leavestation", false) != -1)
	{
		return true;
	}

	return false;
}

int CountAliveSurvivors()
{
	int alive = 0;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || IsClientObserver(i))
		{
			continue;
		}

		if (IsPlayerAlive(i))
		{
			alive++;
		}
	}

	return alive;
}

// Decode damage type flags into a readable cause of death / damage source (priority order).
void GetDamageTypeText(int damagetype, char[] buffer, int maxlen)
{
	if (damagetype & DMG_BLAST) { strcopy(buffer, maxlen, "explosion"); return; }
	if (damagetype & DMG_BURN) { strcopy(buffer, maxlen, "burn"); return; }
	if (damagetype & DMG_SHOCK) { strcopy(buffer, maxlen, "shock"); return; }
	if (damagetype & DMG_DROWN) { strcopy(buffer, maxlen, "drown"); return; }
	if (damagetype & DMG_POISON) { strcopy(buffer, maxlen, "poison"); return; }
	if (damagetype & DMG_FALL) { strcopy(buffer, maxlen, "fall"); return; }
	if (damagetype & DMG_SLASH) { strcopy(buffer, maxlen, "slash"); return; }
	if (damagetype & DMG_BULLET) { strcopy(buffer, maxlen, "bullet"); return; }
	if (damagetype & DMG_CLUB) { strcopy(buffer, maxlen, "blunt"); return; }
	if (damagetype & DMG_CRUSH) { strcopy(buffer, maxlen, "crush"); return; }
	if (damagetype & DMG_SONIC) { strcopy(buffer, maxlen, "sonic"); return; }
	strcopy(buffer, maxlen, "generic");
}

void GetSurvivorTag(int client, char[] buffer, int maxlen)
{
	char cname[MAX_NAME_LENGTH];
	GetClientName(client, cname, sizeof(cname));
	Format(buffer, maxlen, "%s#%d(%s)", IsFakeClient(client) ? "bot" : "survivor", client, cname);
}

void ResetStats(bool announce)
{
	g_iTotalKills = 0;
	g_iEscaped = 0;
	g_iDeaths = 0;
	g_iObjectives = 0;
	g_iObjectiveFails = 0;
	g_bFailReported = false;
	g_bExtractionOpen = false;
	g_bWinLogged = false;
	if (g_cvExtractState != null) { g_cvExtractState.IntValue = 0; }
	g_fRoundStartTime = 0.0;

	for (int i = 0; i <= MaxClients; i++)
	{
		g_iKills[i] = 0;
	}

	for (int i = 0; i < sizeof(g_iNpcKillsByType); i++)
	{
		g_iNpcKillsByType[i] = 0;
	}

	if (announce)
	{
		PrintToServer("[NMSR] stats reset.");
	}
}

public Action Cmd_Status(int client, int args)
{
	PrintToServer("[NMSR] STATUS map=%s alive=%d escaped=%d deaths=%d kills=%d objectives=%d obj_fails=%d extraction_open=%d escape_anchors=%d",
		g_szMap, CountAliveSurvivors(), g_iEscaped, g_iDeaths, g_iTotalKills, g_iObjectives, g_iObjectiveFails,
		g_bExtractionOpen ? 1 : 0, g_iEscapeEnts);

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
		{
			char tag[STR_LEN];
			GetSurvivorTag(i, tag, sizeof(tag));
			PrintToServer("[NMSR]   %s alive=%d kills=%d fake=%d", tag, IsPlayerAlive(i) ? 1 : 0, g_iKills[i], IsFakeClient(i) ? 1 : 0);
		}
	}

	return Plugin_Handled;
}

public Action Cmd_Reset(int client, int args)
{
	ResetStats(true);
	return Plugin_Handled;
}

public Action Cmd_SpawnTest(int client, int args)
{
	char cls[64] = "npc_nmrih_shamblerzombie";

	if (args >= 1)
	{
		GetCmdArg(1, cls, sizeof(cls));
	}

	int count = 3;

	if (args >= 2)
	{
		count = GetCmdArgInt(2);
	}

	float pos[3];
	bool havepos = false;

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && IsPlayerAlive(i))
		{
			GetClientAbsOrigin(i, pos);
			havepos = true;
			break;
		}
	}

	int made = 0;

	for (int n = 0; n < count; n++)
	{
		int ent = CreateEntityByName(cls);

		if (ent <= 0 || !IsValidEntity(ent))
		{
			break;
		}

		if (havepos)
		{
			float spawn[3];
			spawn[0] = pos[0] + GetRandomFloat(-64.0, 64.0);
			spawn[1] = pos[1] + GetRandomFloat(-64.0, 64.0);
			spawn[2] = pos[2] + 16.0;
			TeleportEntity(ent, spawn, NULL_VECTOR, NULL_VECTOR);
		}

		DispatchSpawn(ent);
		made++;
	}

	PrintToServer("[NMSR] spawntest class=%s made=%d", cls, made);
	return Plugin_Handled;
}

public Action Cmd_KillTest(int client, int args)
{
	int attacker = 1;

	if (args >= 1)
	{
		attacker = GetCmdArgInt(1);
	}

	if (attacker < 1 || attacker > MaxClients || !IsClientInGame(attacker))
	{
		PrintToServer("[NMSR] killtest: invalid attacker");
		return Plugin_Handled;
	}

	int victim = 0;
	int maxents = GetMaxEntities();

	for (int i = MaxClients + 1; i < maxents; i++)
	{
		if (!IsValidEntity(i))
		{
			continue;
		}

		char cls[64];
		GetEdictClassname(i, cls, sizeof(cls));

		if (StrContains(cls, "npc_nmrih", false) != -1)
		{
			victim = i; // entity index of the victim (the one taking damage, i.e. npc)
		}
	}

	if (victim == 0)
	{
		PrintToServer("[NMSR] killtest: no npc found");
		return Plugin_Handled;
	}

	int hp_before = GetEntProp(victim, Prop_Data, "m_iHealth");
	int inflictor = GetEntPropEnt(attacker, Prop_Send, "m_hActiveWeapon");
	if (inflictor <= MaxClients || !IsValidEntity(inflictor))
	{
		inflictor = attacker;
	}

	SDKHooks_TakeDamage(victim, inflictor, attacker, 9999.0, DMG_SLASH | DMG_CLUB | DMG_NEVERGIB, inflictor);
	int hp_after = IsValidEntity(victim) ? GetEntProp(victim, Prop_Data, "m_iHealth") : -999;
	PrintToServer("[NMSR] killtest: bot#%d damaged npc#%d hp %d -> %d inflictor=#%d", attacker, victim, hp_before, hp_after, inflictor);

	int saved_victim = victim;
	CreateTimer(0.6, Timer_KillCheck, GetClientUserId(attacker));
	CreateTimer(1.2, Timer_KillCheckDead, saved_victim);
	return Plugin_Handled;
}

public Action Timer_KillCheck(Handle timer, any userid)
{
	int client = GetClientOfUserId(userid);
	PrintToServer("[NMSR] killcheck: attacker=%d valid=%d total_kills=%d", client > 0 ? client : 0, client > 0 && IsClientInGame(client) ? 1 : 0, g_iTotalKills);
	return Plugin_Stop;
}

public Action Timer_KillCheckDead(Handle timer, any ent)
{
	int e = ent;
	PrintToServer("[NMSR] killcheck: entity #%d valid=%d total_kills=%d", e, IsValidEntity(e) ? 1 : 0, g_iTotalKills);
	return Plugin_Stop;
}
public Action Cmd_Scan(int client, int args)
{
	char pat[64];
	GetCmdArgString(pat, sizeof(pat));
	StripQuotes(pat);

	int n = 0;

	for (int i = 0; i < GetMaxEntities(); i++)
	{
		if (!IsValidEntity(i))
		{
			continue;
		}

		char cls[64];
		GetEdictClassname(i, cls, sizeof(cls));

		if (pat[0] != '\0' && StrContains(cls, pat, false) == -1)
		{
			continue;
		}

		char tn[64];
		tn[0] = '\0';
		GetEntPropString(i, Prop_Data, "m_iName", tn, sizeof(tn));

		float o[3];
		o[0] = 0.0; o[1] = 0.0; o[2] = 0.0;
		if (HasEntProp(i, Prop_Send, "m_vecOrigin"))
		{
			GetEntPropVector(i, Prop_Send, "m_vecOrigin", o);
		}

		int hp = GetEntProp(i, Prop_Data, "m_iHealth");

		PrintToServer("[NMSR] SCAN #%d %s name=\"%s\" origin=%.0f %.0f %.0f hp=%d", i, cls, tn, o[0], o[1], o[2], hp);
		n++;

		if (n > 120)
		{
			break;
		}
	}

	PrintToServer("[NMSR] SCAN pattern=\"%s\" matched=%d maxents=%d", pat, n, GetMaxEntities());
	return Plugin_Handled;
}



// Read gamerules / game state datamap fields to verify the actual state values we can read.
public Action Cmd_GameRules(int client, int args)
{
	int found = 0;

	for (int i = 0; i < GetMaxEntities(); i++)
	{
		if (!IsValidEntity(i))
		{
			continue;
		}

		char cls[64];
		GetEdictClassname(i, cls, sizeof(cls));

		if (StrContains(cls, "gamerules", false) == -1 && StrContains(cls, "game_state", false) == -1)
		{
			continue;
		}

		found++;

		int istate = ReadPropInt(i, "m_iState");
		int nstate = ReadPropInt(i, "m_nState");
		int round = ReadPropInt(i, "m_iRoundState");
		int gstate = ReadPropInt(i, "m_iGameState");
		int practice = ReadPropInt(i, "m_bPracticeMode");
		int objindex = ReadPropInt(i, "m_iObjectiveIndex");
		int objcount = ReadPropInt(i, "m_iObjectiveCount");

		char tn[64];
		tn[0] = '\0';
		GetEntPropString(i, Prop_Data, "m_iName", tn, sizeof(tn));

		PrintToServer("[NMSR] GR #%d %s name=\"%s\" m_iState=%d m_nState=%d m_iRoundState=%d m_iGameState=%d m_bPracticeMode=%d",
			i, cls, tn, istate, nstate, round, gstate, practice);
		PrintToServer("[NMSR] GR #%d objindex=%d objcount=%d", i, objindex, objcount);
	}

	ConVar cvPractice = FindConVar("sv_practice_mode");
	ConVar cvCheats = FindConVar("sv_cheats");
	ConVar cvTranstime = FindConVar("sv_practice_transtime");

	PrintToServer("[NMSR] GR cvars: sv_cheats=%d sv_practice_mode=%d sv_practice_transtime=%.1f found=%d",
		cvCheats != null ? cvCheats.IntValue : -1,
		cvPractice != null ? cvPractice.IntValue : -2,
		cvTranstime != null ? cvTranstime.FloatValue : -1.0,
		found);

	return Plugin_Handled;
}


// Safely read datamap fields; return -999 on failure for anomaly detection.
int ReadPropInt(int entity, const char[] prop)
{
	if (!HasEntProp(entity, Prop_Data, prop))
	{
		return -999;
	}

	return GetEntProp(entity, Prop_Data, prop);
}
