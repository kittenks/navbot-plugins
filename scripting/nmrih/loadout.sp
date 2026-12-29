#if defined _nmrih_loadout_included
 #endinput
#endif
#define _nmrih_loadout_included

// NMRiH never arms a fake client: the engine's spawn path hands the class weapon
// to a real client only, so every NavBot survivor spawns holding me_fists and
// gets eaten by 350 hp runners. Hand the loadout over from the plugin side.
//
// Slot discovery must use entity-level m_hMyWeapons reads: SM's GetPlayerWeaponSlot()
// finds nothing for NMRiH fake clients, so slot-scanning there concludes "unarmed"
// forever and re-hands the whole loadout every timer tick (observed: 5495
// GivePlayerItem calls in 35 minutes, with duplicate-entity failures on top).

// Random kit pools — classnames verified against the NMRiH server binary and the
// v4.1.0 field tests (GivePlayerItem accepts the short fa_/me_/exp_ names).
// v4.1.0's melee set excluded me_pickaxe / chainsaws; stick to that proven subset.
static const char g_szKitPistols[6][] =
{
	"fa_glock17", "fa_m92fs", "fa_1911", "fa_mkiii", "fa_sw686", "fa_500a"
};

static const char g_szKitPrimaries[10][] =
{
	"fa_mac10", "fa_mp5a3",              // SMGs
	"fa_870", "fa_superx3", "fa_sv10",   // shotguns
	"fa_sks", "fa_cz858", "fa_fnfal", "fa_m16a4", "fa_winchester1892" // battle rifles / DMRs
};

static const char g_szKitMelees[13][] =
{
	"me_kitknife", "me_crowbar", "me_hatchet", "me_machete", "me_cleaver",
	"me_fubar", "me_pipe_lead", "me_wrench", "me_shovel", "me_sledge",
	"me_bat_metal", "me_etool", "me_axe_fire"
};

static const char g_szKitGrenades[1][] = { "exp_grenade" };
static const char g_szKitMolotovs[1][] = { "exp_molotov" };

ConVar g_cvarBotLoadout;
ConVar g_cvarBotLoadoutRandom;
ConVar g_cvarDebugLoadout;
Handle g_hKeepArmedTimer = INVALID_HANDLE;

// Per-client re-arm throttle: only relevant when a bot somehow ends up with no
// firearm at all; without this a persistent GivePlayerItem failure would spin the
// 2s timer into an entity-spam loop again.
float g_fNextRearm[MAXPLAYERS + 1];

void NMRiH_Loadout_OnPluginStart()
{
	g_cvarBotLoadoutRandom = CreateConVar("nmrih_bot_loadout_random", "1",
		"1 = every survivor gets a randomized kit on spawn (pistol always, 60% SMG/shotgun/rifle, melee incl. knife, 45% grenade / 15% molotov). 0 = use the fixed nmrih_bot_loadout list.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvarBotLoadout = CreateConVar("nmrih_bot_loadout", "fa_glock17 fa_m16a4 me_hatchet",
		"Space separated weapons given to every NavBot survivor on spawn (fixed-list mode); leave empty for fists only.", FCVAR_NOTIFY);
	g_cvarDebugLoadout = CreateConVar("nmrih_loadout_debug", "1", "Log every loadout action.", FCVAR_NOTIFY, true, 0.0, true, 1.0);

	HookEventEx("player_spawn", NMRiH_Loadout_EventPlayerSpawn, EventHookMode_Post);
	RegAdminCmd("sm_nmrih_arm", Cmd_Arm, ADMFLAG_GENERIC, "Give the bot loadout to every fake client right now.");
	NMRiH_Loadout_StartTimer();
}

void NMRiH_Loadout_StartTimer()
{
	if (g_hKeepArmedTimer != INVALID_HANDLE)
	{
		KillTimer(g_hKeepArmedTimer);
		g_hKeepArmedTimer = INVALID_HANDLE;
	}
	g_hKeepArmedTimer = CreateTimer(2.0, Timer_KeepArmed, _, TIMER_REPEAT);
}

// A NavBot survivor has no reserve ammo pool: once a clip runs dry the engine falls
// back to me_fists and the bot is defenceless. Keep clips topped up and make sure a
// firearm is the active weapon. Firearm discovery goes through m_hMyWeapons entity
// reads — GetPlayerWeaponSlot() finds nothing on fake clients.
public Action Timer_KeepArmed(Handle timer, any data)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || GetClientTeam(i) != 0 || !IsPlayerAlive(i))
			continue;

		int firearm = 0;
		int bestClip = -1;

		int size = GetEntPropArraySize(i, Prop_Send, "m_hMyWeapons");
		for (int slot = 0; slot < size; slot++)
		{
			int wep = GetEntPropEnt(i, Prop_Send, "m_hMyWeapons", slot);
			if (wep <= 0 || !IsValidEntity(wep))
				continue;

			char wcls[64];
			GetEntityClassname(wep, wcls, sizeof(wcls));
			if (StrContains(wcls, "fa_") != 0)
				continue; // melee / throwable / tool: not a firearm

			int clip = GetEntProp(wep, Prop_Data, "m_iClip1");
			if (clip < 0)
				continue;

			// Highest raw clip wins: rifles (30) beat pistols (15-18) beat shotguns.
			if (clip > bestClip)
			{
				firearm = wep;
				bestClip = clip;
			}

			if (clip < 30)
				SetEntProp(wep, Prop_Data, "m_iClip1", 30);
		}

		int active = GetEntPropEnt(i, Prop_Data, "m_hActiveWeapon");
		if (firearm > 0 && active != firearm)
			EquipPlayerWeapon(i, firearm);

		// NMRiH fake clients never receive the class loadout from the engine spawn
		// path. Re-hand the kit whenever a bot has no firearm at all (throttled).
		if (firearm == 0)
		{
			float now = GetEngineTime();
			if (now >= g_fNextRearm[i])
			{
				g_fNextRearm[i] = now + 10.0;
				NMRiH_Loadout_Give(i);
			}
		}
	}
	return Plugin_Continue;
}

public Action Cmd_Arm(int client, int args)
{
	int processed = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && GetClientTeam(i) == 0 && IsPlayerAlive(i))
		{
			NMRiH_Loadout_Give(i);
			processed++;
		}
	}
	ReplyToCommand(client, "[nmrih] arm: processed %d fake client(s)", processed);
	return Plugin_Handled;
}

public Action NMRiH_Loadout_EventPlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client > 0)
		NMRiH_Loadout_Give(client);
	return Plugin_Continue;
}

bool NMRiH_Loadout_HasWeapon(int client, const char[] cls)
{
	int size = GetEntPropArraySize(client, Prop_Send, "m_hMyWeapons");
	if (size <= 0)
		return false;

	for (int slot = 0; slot < size; slot++)
	{
		int wep = GetEntPropEnt(client, Prop_Send, "m_hMyWeapons", slot);
		if (wep <= 0 || !IsValidEntity(wep))
			continue;

		char wcls[64];
		GetEntityClassname(wep, wcls, sizeof(wcls));
		if (StrEqual(wcls, cls))
			return true;
	}

	return false;
}

// Hand out one weapon with probability fChance; returns the entity given, or -1.
// Short names are the verified form; the weapon_ prefixed retry is cheap insurance
// for future builds (v4.1.0 lesson).
int NMRiH_Loadout_GiveOne(int client, const char[] cls, float fChance)
{
	if (GetURandomFloat() > fChance)
		return -1;

	if (NMRiH_Loadout_HasWeapon(client, cls))
		return -1;

	int ent = GivePlayerItem(client, cls);
	if (ent > 0)
		return ent;

	char alt[64];
	Format(alt, sizeof(alt), "weapon_%s", cls);
	return GivePlayerItem(client, alt);
}

// v4.1.0-style randomized kit: pistol always, primary 60%, melee (knife included)
// always without a primary / 50% with one (NMRiH ammo is scarce, a blade is the
// last-resort lifeline), throwable 45% grenade else 15% molotov. The client index
// is mixed into the pick so bots spawned on the same frame don't all roll the same
// weapon.
void NMRiH_Loadout_GiveRandomKit(int client)
{
	int iPistol = (GetURandomInt() + client * 31) % sizeof(g_szKitPistols);
	int pistol = NMRiH_Loadout_GiveOne(client, g_szKitPistols[iPistol], 1.0);

	int iPrimary = (GetURandomInt() + client * 17) % sizeof(g_szKitPrimaries);
	int primary = NMRiH_Loadout_GiveOne(client, g_szKitPrimaries[iPrimary], 0.6);

	int iMelee = (GetURandomInt() + client * 7) % sizeof(g_szKitMelees);
	NMRiH_Loadout_GiveOne(client, g_szKitMelees[iMelee], primary > 0 ? 0.5 : 1.0);

	if (GetURandomFloat() < 0.45)
		NMRiH_Loadout_GiveOne(client, g_szKitGrenades[0], 1.0);
	else if (GetURandomFloat() < 0.15)
		NMRiH_Loadout_GiveOne(client, g_szKitMolotovs[0], 1.0);

	// Keep a firearm active right away; the 2s KeepArmed timer is the backstop.
	int firearm = primary > 0 ? primary : pistol;
	if (firearm > 0 && IsValidEntity(firearm))
		EquipPlayerWeapon(client, firearm);
}

// Regression evidence: log the kit a bot actually ended up holding.
void NMRiH_Loadout_LogKit(int client)
{
	char inv[256];
	inv[0] = '\0';
	int n = 0;

	int size = GetEntPropArraySize(client, Prop_Send, "m_hMyWeapons");
	for (int slot = 0; slot < size && n < 8; slot++)
	{
		int wep = GetEntPropEnt(client, Prop_Send, "m_hMyWeapons", slot);
		if (wep <= 0 || !IsValidEntity(wep))
			continue;

		char wcls[64];
		GetEntityClassname(wep, wcls, sizeof(wcls));
		if (StrEqual(wcls, "me_fists"))
			continue;

		if (n > 0)
			StrCat(inv, sizeof(inv), "+");
		StrCat(inv, sizeof(inv), wcls);
		n++;
	}

	if (n == 0)
		strcopy(inv, sizeof(inv), "-");

	LogMessage("[nmrih] loadout: #%d kit: %s", client, inv);
}

void NMRiH_Loadout_Give(int client)
{
	if (!IsClientInGame(client) || GetClientTeam(client) != 0 || !IsPlayerAlive(client))
		return;

	if (g_cvarBotLoadoutRandom.IntValue == 1)
	{
		NMRiH_Loadout_GiveRandomKit(client);
		NMRiH_Loadout_LogKit(client);
		return;
	}

	// Fixed-list mode.
	char list[256];
	g_cvarBotLoadout.GetString(list, sizeof(list));
	TrimString(list);
	if (list[0] == '\0')
		return;

	char parts[8][64];
	int count = ExplodeString(list, " ", parts, sizeof(parts), sizeof(parts[]));

	int given = 0;
	for (int i = 0; i < count; i++)
	{
		TrimString(parts[i]);
		if (parts[i][0] == '\0')
			continue;

		if (NMRiH_Loadout_HasWeapon(client, parts[i]))
			continue;

		int ent = GivePlayerItem(client, parts[i]);
		if (ent > 0)
		{
			EquipPlayerWeapon(client, ent);
			given++;
		}
		else if (g_cvarDebugLoadout.BoolValue)
		{
			LogMessage("[nmrih] loadout: GivePlayerItem('%s') failed for #%d", parts[i], client);
		}
	}

	if (g_cvarDebugLoadout.BoolValue)
		LogMessage("[nmrih] loadout: #%d armed with %d/%d item(s)", client, given, count);
}
