#if defined _nmrih_quota_included
 #endinput
#endif
#define _nmrih_quota_included

ConVar g_cvarBotQuota;
ConVar g_cvarForceJoinGame;
ConVar g_cvarBotsAdd;
Handle g_hQuotaTimer;
bool g_bAddingBots = false;
static float g_fJoinBorn[MAXPLAYERS + 1];

void NMRiH_Quota_StartTimer()
{
	if (g_hQuotaTimer != null)
	{
		KillTimer(g_hQuotaTimer);
		g_hQuotaTimer = null;
	}
	// No TIMER_FLAG_NO_MAPCHANGE: the previous version created the timer only in
	// OnPluginStart, so every changelevel silently stopped the quota and no bot was
	// ever added again. OnMapStart restarts it now.
	g_hQuotaTimer = CreateTimer(2.0, Timer_Quota, _, TIMER_REPEAT);
}

void NMRiH_Quota_OnPluginStart()
{
	g_cvarBotQuota = CreateConVar("nmrih_bot_quota", "0", "Desired number of NavBot survivors in NMRiH (0 = disabled).", FCVAR_NOTIFY, true, 0.0, true, 32.0);
	g_cvarForceJoinGame = CreateConVar("nmrih_force_joingame", "1", "Send joingame as fallback for fake clients that are bodiless or still team 0.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvarBotsAdd = CreateConVar("nmrih_bots_add", "0", "Set to N>0 to immediately create N NavBot survivors, then the cvar resets to 0. Works without changing the quota.", FCVAR_NOTIFY, true, 0.0, true, 32.0);
	g_cvarBotsAdd.AddChangeHook(NMRiH_Quota_OnBotsAddChanged);

	RegAdminCmd("sm_nmrih_bots", Cmd_Bots, ADMFLAG_GENERIC, "List NavBot survivors currently in game.");
	RegAdminCmd("sm_nmrih_team", Cmd_Team, ADMFLAG_GENERIC, "Report fake client teams; with an argument, move every fake client to that team.");
	RegAdminCmd("sm_nmrih_addbot", Cmd_AddBot, ADMFLAG_GENERIC, "Create N NavBot survivors right now. Usage: sm_nmrih_addbot [n]");

	NMRiH_Quota_StartTimer();
}

void NMRiH_Quota_OnMapStart()
{
	for (int i = 1; i <= MaxClients; i++)
		g_fJoinBorn[i] = 0.0;

	NMRiH_Quota_StartTimer();
}

void NMRiH_Quota_OnMapEnd()
{
	if (g_hQuotaTimer != null)
	{
		KillTimer(g_hQuotaTimer);
		g_hQuotaTimer = null;
	}
}

public void NMRiH_Quota_OnBotsAddChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
	if (g_bAddingBots)
		return;

	int n = convar.IntValue;
	if (n <= 0)
		return;

	g_bAddingBots = true;
	int created = NMRiH_Quota_AddBots(n);
	convar.IntValue = 0;
	g_bAddingBots = false;

	LogMessage("[nmrih] nmrih_bots_add=%d -> created %d bot(s)", n, created);
}

int NMRiH_Quota_AddBots(int amount)
{
	int created = 0;
	for (int i = 0; i < amount; i++)
	{
		NavBot bot = NavBot();
		if (bot.IsNull)
		{
			LogError("[nmrih] failed to create NavBot (requested=%d, created=%d)", amount, created);
			break;
		}
		created++;
	}
	return created;
}

public Action Timer_Quota(Handle timer, any data)
{
	NMRiH_Quota_Apply();
	NMRiH_Quota_WatchJoin();
	return Plugin_Continue;
}

int NMRiH_Quota_GetBotCount()
{
	int count = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == 0 && IsPlayerAlive(i))
			count++;
	}
	return count;
}

int NMRiH_Quota_GetTarget()
{
	return g_cvarBotQuota != null ? g_cvarBotQuota.IntValue : 0;
}

void NMRiH_Quota_Apply()
{
	ConVar enabled = FindConVar("nmrih_enabled");
	if (enabled != null && !enabled.BoolValue)
		return;

	int target = NMRiH_Quota_GetTarget();
	if (target <= 0)
		return;

	// Count bots queued/in game (including those still joining).
	int count = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && IsFakeClient(i))
			count++;
	}

	if (count < target)
	{
		int toAdd = target - count;
		int created = NMRiH_Quota_AddBots(toAdd);
		if (created > 0)
			LogMessage("[nmrih] quota: added %d bot(s) (now %d/%d)", created, count + created, target);
	}
	else if (count > target)
	{
		for (int i = 1; i <= MaxClients && count > target; i++)
		{
			if (IsClientInGame(i) && IsFakeClient(i))
			{
				KickClient(i, "NMRiH bot quota");
				count--;
			}
		}
	}
}

void NMRiH_Quota_WatchJoin()
{
	if (g_cvarForceJoinGame == null || !g_cvarForceJoinGame.BoolValue)
		return;

	float now = GetGameTime();
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || !IsFakeClient(i))
		{
			g_fJoinBorn[i] = 0.0;
			continue;
		}

		// A bot that already has a body on the survivor team needs nothing.
		if (IsPlayerAlive(i) && GetClientTeam(i) != 0)
		{
			g_fJoinBorn[i] = 0.0;
			continue;
		}

		// Bodiless or team 0 bots are pushed into joingame as well; the old code
		// skipped team 0 entirely, so a bot that never joined was never helped.
		if (g_fJoinBorn[i] == 0.0)
		{
			g_fJoinBorn[i] = now;
			continue;
		}

		if (now - g_fJoinBorn[i] > 5.0)
		{
			FakeClientCommand(i, "joingame");
			g_fJoinBorn[i] = now;
		}
	}
}

public Action Cmd_AddBot(int client, int args)
{
	int amount = 8;
	if (args >= 1)
	{
		char arg[16];
		GetCmdArg(1, arg, sizeof(arg));
		amount = StringToInt(arg);
	}
	if (amount < 1)
		amount = 1;
	if (amount > 32)
		amount = 32;

	int created = NMRiH_Quota_AddBots(amount);
	ReplyToCommand(client, "[nmrih] addbot: requested %d, created %d", amount, created);
	LogMessage("[nmrih] addbot: requested %d, created %d", amount, created);
	return Plugin_Handled;
}

public Action Cmd_Team(int client, int args)
{
	char arg[16];
	int target = -1;
	if (args >= 1)
	{
		GetCmdArg(1, arg, sizeof(arg));
		target = StringToInt(arg);
	}

	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || !IsFakeClient(i))
			continue;

		ReplyToCommand(client, "  #%d team=%d alive=%d", i, GetClientTeam(i), IsPlayerAlive(i) ? 1 : 0);

		if (target >= 0)
			ChangeClientTeam(i, target);
	}
	return Plugin_Handled;
}

public Action Cmd_Bots(int client, int args)
{
	int count = 0;
	ReplyToCommand(client, "[nmrih] NavBot survivors:");
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && IsFakeClient(i))
		{
			char wpn[64];
			wpn = "none";
			int wep = GetEntPropEnt(i, Prop_Data, "m_hActiveWeapon");
			if (wep > 0)
				GetEdictClassname(wep, wpn, sizeof(wpn));

			ReplyToCommand(client, "  #%d '%N' team=%d alive=%d hp=%d active=%s clip=%d",
				i, i, GetClientTeam(i), IsPlayerAlive(i) ? 1 : 0,
				IsPlayerAlive(i) ? GetClientHealth(i) : 0, wpn, wep > 0 ? GetEntProp(wep, Prop_Data, "m_iClip1") : -1);
			count++;
		}
	}
	ReplyToCommand(client, "[nmrih] total fake clients: %d (alive survivors: %d)", count, NMRiH_Quota_GetBotCount());
	return Plugin_Handled;
}


