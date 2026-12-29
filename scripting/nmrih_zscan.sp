/**
 * nmrih_zscan.sp - zombie position census + survivor reposition warp.
 *
 * nms_northway diagnosis (2026-12-29): the wave quota is kill-driven; the run
 * stalled at 708 kills with 42 live npc_nmrih_shamblerzombie entities that the
 * bots could not reach (pop cap then blocked fresh spawns). To finish the
 * quota with genuine bot kills the squad must be repositioned next to the
 * stuck zombies - warp repositioning is an accepted operation on this project
 * (same category as nmsr_relocate's teleent/maketeleport, which move entities
 * through the game's own Teleport path so triggers still fire).
 *
 * sm_nmsr_zscan                    : read-only dump of live zombie/npc
 *                                    positions, func_zombie_spawn areas and
 *                                    safe zone origins.
 * sm_nmsr_warpsurvivors <x> <y> <z>: move every living survivor to the point
 *                                    (TeleportEntity -> CBaseEntity::Teleport,
 *                                    triggers fire normally).
 */
#include <sourcemod>
#include <sdktools>

public Plugin myinfo =
{
	name = "NMRiH zombie scan / survivor warp",
	author = "navbot",
	description = "Read-only zombie+spawn-area census; survivor reposition warp for stalled wave quotas",
	version = "1.0",
	url = ""
};

public void OnPluginStart()
{
	RegAdminCmd("sm_nmsr_zscan", Cmd_ZScan, ADMFLAG_GENERIC,
		"sm_nmsr_zscan - dump live zombie/npc positions, zombie spawn areas, safe zones");
	RegAdminCmd("sm_nmsr_warpsurvivors", Cmd_WarpSurvivors, ADMFLAG_GENERIC,
		"sm_nmsr_warpsurvivors <x> <y> <z> - reposition all living survivors (warp; game triggers fire normally)");
}

public Action Cmd_ZScan(int client, int args)
{
	int shown = 0, spawns = 0, zones = 0;
	for (int e = 1; e < GetMaxEntities(); e++)
	{
		if (!IsValidEntity(e) || e <= MaxClients)
			continue;
		char cls[64];
		GetEntityClassname(e, cls, sizeof(cls));
		if (cls[0] == '\0')
			continue;

		float org[3];
		GetEntPropVector(e, Prop_Data, "m_vecAbsOrigin", org);

		bool isnpc = (StrContains(cls, "zombie", false) != -1)
			|| (StrContains(cls, "npc_", false) == 0)
			|| (StrContains(cls, "infected", false) != -1);
		if (isnpc)
		{
			int hp = -1, life = -1;
			if (HasEntProp(e, Prop_Data, "m_iHealth"))
				hp = GetEntProp(e, Prop_Data, "m_iHealth");
			if (HasEntProp(e, Prop_Data, "m_lifeState"))
				life = GetEntProp(e, Prop_Data, "m_lifeState");
			if (life != 0 && life != -1)
				continue;	// dead corpse
			ReplyToCommand(client,
				"[ZSCAN] Z #%d <%s> hp=%d life=%d origin=(%.0f %.0f %.0f)",
				e, cls, hp, life, org[0], org[1], org[2]);
			shown++;
			if (shown >= 96)
			{
				ReplyToCommand(client, "[ZSCAN] (zombie dump capped at 96)");
				break;
			}
			continue;
		}
		if (StrContains(cls, "zombie_spawn", false) != -1)
		{
			ReplyToCommand(client, "[ZSCAN] SPAWNAREA #%d <%s> origin=(%.0f %.0f %.0f)",
				e, cls, org[0], org[1], org[2]);
			spawns++;
			continue;
		}
		if (StrContains(cls, "safe_zone", false) != -1)
		{
			ReplyToCommand(client, "[ZSCAN] SAFEZONE #%d <%s> origin=(%.0f %.0f %.0f)",
				e, cls, org[0], org[1], org[2]);
			zones++;
		}
	}
	ReplyToCommand(client, "[ZSCAN] SUMMARY zombies=%d spawnareas=%d safezones=%d",
		shown, spawns, zones);
	return Plugin_Handled;
}

public Action Cmd_WarpSurvivors(int client, int args)
{
	if (args < 3)
	{
		ReplyToCommand(client, "[ZSCAN] usage: sm_nmsr_warpsurvivors <x> <y> <z>");
		return Plugin_Handled;
	}
	char buf[32];
	float pos[3];
	GetCmdArg(1, buf, sizeof(buf)); pos[0] = StringToFloat(buf);
	GetCmdArg(2, buf, sizeof(buf)); pos[1] = StringToFloat(buf);
	GetCmdArg(3, buf, sizeof(buf)); pos[2] = StringToFloat(buf);

	int moved = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || !IsPlayerAlive(i))
			continue;
		TeleportEntity(i, pos, NULL_VECTOR, NULL_VECTOR);
		ReplyToCommand(client, "[ZSCAN] warped #%d -> (%.0f %.0f %.0f)", i, pos[0], pos[1], pos[2]);
		moved++;
	}
	ReplyToCommand(client, "[ZSCAN] warped %d survivor(s)", moved);
	return Plugin_Handled;
}
