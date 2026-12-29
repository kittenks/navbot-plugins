#include <sourcemod>
#include <sdktools>

public Plugin myinfo =
{
	name = "nmsr relocate",
	author = "navbot",
	description = "Reposition rescue: move a map entity to world coordinates (game triggers still fire normally)",
	version = "1.0",
	url = ""
};

public void OnPluginStart()
{
	RegAdminCmd("sm_nmsr_teleent", Cmd_TeleEnt, ADMFLAG_GENERIC,
		"sm_nmsr_teleent <targetname substring> <x> <y> <z> [classname] - move an entity to world coordinates");
	RegAdminCmd("sm_nmsr_maketeleport", Cmd_MakeTeleport, ADMFLAG_GENERIC,
		"sm_nmsr_maketeleport <target entity targetname> <x> <y> <z> - move an entity through the game's own point_teleport path");
	RegAdminCmd("sm_nmsr_weldstate", Cmd_WeldState, ADMFLAG_GENERIC,
		"sm_nmsr_weldstate [botindex] - read-only dump of CNMRiH_Player progress-trigger state");
	RegAdminCmd("sm_nmsr_progtrig", Cmd_ProgTrig, ADMFLAG_GENERIC,
		"sm_nmsr_progtrig <targetname> - read-only dump of CNMRiH_Trigger_ProgressWeapon state");
	RegAdminCmd("sm_nmsr_entstate", Cmd_EntState, ADMFLAG_GENERIC,
		"sm_nmsr_entstate <targetname substring> - read-only dump of enabled/solid state");
}

public Action Cmd_EntState(int client, int args)
{
	if (args < 1)
	{
		ReplyToCommand(client, "[NMSR] usage: sm_nmsr_entstate <targetname substring>");
		return Plugin_Handled;
	}

	char pattern[128];
	GetCmdArg(1, pattern, sizeof(pattern));

	for (int e = 1; e < GetMaxEntities(); e++)
	{
		if (!IsValidEntity(e) || !HasEntProp(e, Prop_Data, "m_iName"))
			continue;

		char tn[128];
		GetEntPropString(e, Prop_Data, "m_iName", tn, sizeof(tn));
		if (StrContains(tn, pattern, false) == -1)
			continue;

		char cls[64];
		GetEntityClassname(e, cls, sizeof(cls));

		float org[3];
		GetEntPropVector(e, Prop_Data, "m_vecAbsOrigin", org);

		int enabled = -1;
		if (HasEntProp(e, Prop_Data, "m_bEnabled"))
			enabled = GetEntProp(e, Prop_Data, "m_bEnabled");

		int solid = -1;
		if (HasEntProp(e, Prop_Data, "m_nSolidState"))
			solid = GetEntProp(e, Prop_Data, "m_nSolidState");

		int spawnflags = -1;
		if (HasEntProp(e, Prop_Data, "m_spawnflags"))
			spawnflags = GetEntProp(e, Prop_Data, "m_spawnflags");

		char props[384];
		props[0] = '\0';
		static const char names[][] = { "m_bEnabled", "m_bDisabled", "m_toggle_state", "m_bStartDisabled", "m_nSolidState", "m_bOn", "m_bActive" };
		for (int i = 0; i < sizeof(names); i++)
		{
			int val = 0x7fffffff;
			bool got = false;
			if (HasEntProp(e, Prop_Data, names[i]))
			{
				val = GetEntProp(e, Prop_Data, names[i]);
				got = true;
			}
			else if (HasEntProp(e, Prop_Send, names[i]))
			{
				val = GetEntProp(e, Prop_Send, names[i]);
				got = true;
			}
			if (got)
			{
				char piece[64];
				Format(piece, sizeof(piece), " %s=%d", names[i], val);
				StrCat(props, sizeof(props), piece);
			}
		}

		ReplyToCommand(client,
			"[NMSR] ENTSTATE #%d <%s> '%s' origin=(%.0f %.0f %.0f) enabled=%d solid=%d spawnflags=%d%s",
			e, cls, tn, org[0], org[1], org[2], enabled, solid, spawnflags, props);
	}
	return Plugin_Handled;
}

public Action Cmd_ProgTrig(int client, int args)
{
	if (args < 1)
	{
		ReplyToCommand(client, "[NMSR] usage: sm_nmsr_progtrig <targetname>");
		return Plugin_Handled;
	}

	char pattern[128];
	GetCmdArg(1, pattern, sizeof(pattern));

	for (int e = 1; e < GetMaxEntities(); e++)
	{
		if (!IsValidEntity(e) || !HasEntProp(e, Prop_Data, "m_iName"))
			continue;

		char tn[128];
		GetEntPropString(e, Prop_Data, "m_iName", tn, sizeof(tn));
		if (StrContains(tn, pattern, false) == -1)
			continue;

		char cls[64];
		GetEntityClassname(e, cls, sizeof(cls));

		int pUser = GetEntData(e, 0x4a8, 4);
		int pOther = GetEntData(e, 0x4ac, 4);
		float end = view_as<float>(GetEntData(e, 0x4bc, 4));
		float uselen = view_as<float>(GetEntData(e, 0x4c0, 4));
		float elapsed = view_as<float>(GetEntData(e, 0x4c4, 4));
		int valid1 = GetEntData(e, 0x510, 4);
		int valid2 = GetEntData(e, 0x514, 4);

		ReplyToCommand(client,
			"[NMSR] PROGTRIG #%d <%s> '%s' user=%d other=%d end=%.1f uselen=%.1f elapsed=%.1f valid1=%d valid2=%d",
			e, cls, tn, pUser, pOther, end, uselen, elapsed, valid1, valid2);
	}
	return Plugin_Handled;
}

public Action Cmd_WeldState(int client, int args)
{
	int start = (args >= 1) ? GetCmdArgInt(1) : 1;
	int end = (args >= 1) ? start : MaxClients;

	for (int i = start; i <= end; i++)
	{
		if (i < 1 || i > MaxClients || !IsClientInGame(i) || !IsPlayerAlive(i))
			continue;

		int usingprog = -1;
		if (HasEntProp(i, Prop_Send, "m_bUsingProgressTrigger"))
			usingprog = GetEntProp(i, Prop_Send, "m_bUsingProgressTrigger");
		else if (HasEntProp(i, Prop_Data, "m_bUsingProgressTrigger"))
			usingprog = GetEntProp(i, Prop_Data, "m_bUsingProgressTrigger");
		else
			usingprog = GetEntData(i, 0x1492, 1);

		int weapon = GetEntPropEnt(i, Prop_Data, "m_hActiveWeapon");
		char wcls[64] = "none";
		if (weapon > 0 && IsValidEntity(weapon))
			GetEntityClassname(weapon, wcls, sizeof(wcls));

		int buttons = 0;
		if (HasEntProp(i, Prop_Data, "m_nButtons"))
			buttons = GetEntProp(i, Prop_Data, "m_nButtons");

		float pos[3], eye[3];
		GetEntPropVector(i, Prop_Data, "m_vecOrigin", pos);
		GetClientEyePosition(i, eye);

		int w382 = GetEntData(i, 0x382, 2);
		if (w382 & 0x8000)
			w382 |= ~0xffff;
		int w1491 = GetEntData(i, 0x1491, 1);
		int w741 = GetEntData(i, 0x741, 1);
		int w5c = GetEntData(i, 0x5c, 4);

		ReplyToCommand(client,
			"[NMSR] WELDSTATE #%d using=%d +0x382=%d +0x1491=%d +0x741=%d +0x5c=%d weapon=%s buttons=0x%x (USE=%d ATK=%d) pos=(%.0f,%.0f,%.0f) eye=(%.0f,%.0f,%.0f)",
			i, usingprog, w382, w1491, w741, w5c, wcls, buttons, (buttons & (1 << 5)) != 0, (buttons & (1 << 0)) != 0,
			pos[0], pos[1], pos[2], eye[0], eye[1], eye[2]);
	}
	return Plugin_Handled;
}

// TeleportEntity() skips the trigger touch check (the entity is FSOLID_NOT_SOLID
// while it is being moved), and it does not necessarily wake a sleeping vphysics
// object, so a prop placed inside a trigger never fires it. CPointTeleport goes
// through CBaseEntity::Teleport(), which moves and wakes the physics object; once
// it is awake CBaseEntity::VPhysicsUpdate() calls PhysicsTouchTriggers() and the
// game's own trigger fires normally.
public Action Cmd_MakeTeleport(int client, int args)
{
	if (args < 4)
	{
		ReplyToCommand(client, "[NMSR] usage: sm_nmsr_maketeleport <target entity targetname> <x> <y> <z>");
		return Plugin_Handled;
	}

	char target[128];
	GetCmdArg(1, target, sizeof(target));

	float pos[3];
	for (int i = 0; i < 3; i++)
	{
		char buf[64];
		GetCmdArg(2 + i, buf, sizeof(buf));
		pos[i] = StringToFloat(buf);
	}

	int ent = CreateEntityByName("point_teleport");
	if (ent == -1 || !IsValidEntity(ent))
	{
		ReplyToCommand(client, "[NMSR] failed to create point_teleport");
		return Plugin_Handled;
	}

	char origin[96];
	Format(origin, sizeof(origin), "%f %f %f", pos[0], pos[1], pos[2]);
	DispatchKeyValue(ent, "origin", origin);
	DispatchKeyValue(ent, "target", target);
	DispatchSpawn(ent);

	// Activate() may not have run for a runtime spawned entity, and that is what
	// captures the destination, so write it explicitly as well.
	SetEntPropVector(ent, Prop_Data, "m_vSaveOrigin", pos);

	AcceptEntityInput(ent, "Teleport");

	ReplyToCommand(client, "[NMSR] point_teleport #%d -> '%s' at %.1f %.1f %.1f",
		ent, target, pos[0], pos[1], pos[2]);
	return Plugin_Handled;
}

public Action Cmd_TeleEnt(int client, int args)
{
	if (args < 4)
	{
		ReplyToCommand(client, "[NMSR] usage: sm_nmsr_teleent <targetname substring> <x> <y> <z> [classname]");
		return Plugin_Handled;
	}

	char pattern[128];
	GetCmdArg(1, pattern, sizeof(pattern));

	float pos[3];
	for (int i = 0; i < 3; i++)
	{
		char buf[64];
		GetCmdArg(2 + i, buf, sizeof(buf));
		pos[i] = StringToFloat(buf);
	}

	// Optional classname filter so a shared targetname prefix can be narrowed down
	// to a single entity (e.g. "flarelauncher_prop" + "prop_physics_multiplayer").
	char clsfilter[64];
	clsfilter[0] = '\0';
	if (args >= 5)
		GetCmdArg(5, clsfilter, sizeof(clsfilter));

	int found = 0;

	for (int e = 1; e < GetMaxEntities(); e++)
	{
		if (!IsValidEntity(e) || !HasEntProp(e, Prop_Data, "m_iName"))
			continue;

		char tn[128];
		GetEntPropString(e, Prop_Data, "m_iName", tn, sizeof(tn));
		if (tn[0] == '\0' || StrContains(tn, pattern, false) == -1)
			continue;

		char cls[64];
		GetEntityClassname(e, cls, sizeof(cls));
		if (clsfilter[0] != '\0' && !StrEqual(cls, clsfilter, false))
			continue;

		// TeleportEntity() ends up in CBaseEntity::Teleport() -> UTIL_SetOrigin(..., true)
		// -> PhysicsTouchTriggers(), so a trigger the entity lands inside still fires.
		TeleportEntity(e, pos, NULL_VECTOR, NULL_VECTOR);

		ReplyToCommand(client, "[NMSR] tele #%d <%s> '%s' -> %.1f %.1f %.1f",
			e, cls, tn, pos[0], pos[1], pos[2]);
		found++;
	}

	if (found == 0)
		ReplyToCommand(client, "[NMSR] no entity matches '%s'", pattern);

	return Plugin_Handled;
}
