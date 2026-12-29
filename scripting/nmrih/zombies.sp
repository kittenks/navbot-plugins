#if defined _nmrih_zombies_included
 #endinput
#endif
#define _nmrih_zombies_included

static int g_iZombieClasses = 0;
static char g_szZombieClasses[64][64];

void NMRiH_Zombies_OnPluginStart()
{
	RegAdminCmd("sm_nmrih_zombies", Cmd_ListZombies, ADMFLAG_GENERIC, "List zombie classnames registered with NavBot.");
}

public Action Cmd_ListZombies(int client, int args)
{
	ReplyToCommand(client, "[nmrih] %d zombie classnames registered:", g_iZombieClasses);
	for (int i = 0; i < g_iZombieClasses; i++)
	{
		ReplyToCommand(client, "  %s", g_szZombieClasses[i]);
	}
	return Plugin_Handled;
}

int NMRiH_Zombies_Count()
{
	return g_iZombieClasses;
}

int NMRiH_Zombies_LoadConfig()
{
	char path[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, path, sizeof(path), "configs/nmrih_zombies.txt");

	g_iZombieClasses = 0;
	if (!FileExists(path))
	{
		LogError("[nmrih] missing zombie class list: %s", path);
		return 0;
	}

	File f = OpenFile(path, "r");
	if (f == null)
		return 0;

	char line[128];
	while (f.ReadLine(line, sizeof(line)))
	{
		TrimString(line);
		if (line[0] == '\0' || line[0] == '#' || line[0] == ';')
			continue;

		if (strlen(line) >= sizeof(g_szZombieClasses[]))
			continue;

		if (g_iZombieClasses >= sizeof(g_szZombieClasses))
			break;

		strcopy(g_szZombieClasses[g_iZombieClasses], sizeof(g_szZombieClasses[]), line);
		// Register into NavBot's NPC scan list so CNMRiHBotSensor can see them.
		NavBotModInterface.AddClassnameToNPCScanList(line);
		g_iZombieClasses++;
	}
	delete f;

	LogMessage("[nmrih] registered %d zombie classnames from %s", g_iZombieClasses, path);
	return g_iZombieClasses;
}
