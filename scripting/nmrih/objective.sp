#if defined _nmrih_objective_included
 #endinput
#endif
#define _nmrih_objective_included

forward void OnNMRiHObjectiveChanged(const char[] mode, int objectiveCount, bool extractionActive);
forward void OnNMRiHExtractionStateChanged(bool active);

static bool g_bRoundActive = false;
static bool g_bExtractionActive = false;
static int g_iObjectiveCount = 0;
static int g_iExtractionCount = 0;
static int g_iHealthStationCount = 0;
static float g_fObjectiveOrigin[3];
static float g_fExtractionOrigin[3];
static float g_fRallyOrigin[3];
static bool g_bHasObjective = false;
static bool g_bHasExtraction = false;
static bool g_bHasRally = false;
static Handle g_fwdObjectiveChanged = null;
static Handle g_fwdExtractionChanged = null;

void NMRiH_Objective_OnPluginStart()
{
	g_fwdObjectiveChanged = CreateGlobalForward("OnNMRiHObjectiveChanged", ET_Ignore, Param_String, Param_Cell, Param_Cell);
	g_fwdExtractionChanged = CreateGlobalForward("OnNMRiHExtractionStateChanged", ET_Ignore, Param_Cell);
	CreateTimer(3.0, Timer_ObjectivePoll, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_ObjectivePoll(Handle timer, any data)
{
	if (g_bRoundActive)
		NMRiH_Objective_Refresh();
	return Plugin_Continue;
}

void NMRiH_Objective_OnMapStart()
{
	g_bRoundActive = false;
	g_bExtractionActive = false;
	g_bHasObjective = false;
	g_bHasExtraction = false;
	g_bHasRally = false;
	NMRiH_Objective_Refresh();
}

void NMRiH_Objective_OnMapEnd()
{
	g_bRoundActive = false;
}

void NMRiH_Objective_SetRoundActive(bool active)
{
	g_bRoundActive = active;
	if (active)
		NMRiH_Objective_Refresh();
}

void NMRiH_Objective_SetExtraction(bool active)
{
	if (g_bExtractionActive != active)
	{
		g_bExtractionActive = active;
		if (g_fwdExtractionChanged != null)
		{
			Call_StartForward(g_fwdExtractionChanged);
			Call_PushCell(active);
			Call_Finish();
		}
	}
	NMRiH_Objective_Refresh();
}

void NMRiH_Objective_FireCompleted()
{
	NMRiH_Objective_Refresh();
	if (g_fwdObjectiveChanged != null)
	{
		Call_StartForward(g_fwdObjectiveChanged);
		char modename[32];
		NMRiH_Objective_GetModeName(modename, sizeof(modename));
		Call_PushString(modename);
		Call_PushCell(g_iObjectiveCount);
		Call_PushCell(g_bExtractionActive);
		Call_Finish();
	}
}

void NMRiH_Objective_Refresh()
{
	char map[PLATFORM_MAX_PATH];
	GetCurrentMap(map, sizeof(map));

	g_iObjectiveCount = 0;
	g_iExtractionCount = 0;
	g_iHealthStationCount = 0;
	g_bHasObjective = false;
	g_bHasExtraction = false;
	g_bHasRally = false;

	int ent = -1;
	while ((ent = FindEntityByClassname(ent, "nmrih_objective_boundary")) != INVALID_ENT_REFERENCE)
	{
		g_iObjectiveCount++;
		if (!g_bHasObjective)
		{
			GetEntPropVector(ent, Prop_Send, "m_vecOrigin", g_fObjectiveOrigin);
			g_bHasObjective = true;
		}
	}

	ent = -1;
	while ((ent = FindEntityByClassname(ent, "func_nmrih_extractionzone")) != INVALID_ENT_REFERENCE)
	{
		g_iExtractionCount++;
		if (!g_bHasExtraction)
		{
			GetEntPropVector(ent, Prop_Send, "m_vecOrigin", g_fExtractionOrigin);
			g_bHasExtraction = true;
		}
	}

	ent = -1;
	while ((ent = FindEntityByClassname(ent, "nmrih_health_station_location")) != INVALID_ENT_REFERENCE)
	{
		g_iHealthStationCount++;
		if (!g_bHasRally)
		{
			GetEntPropVector(ent, Prop_Send, "m_vecOrigin", g_fRallyOrigin);
			g_bHasRally = true;
		}
	}
}

void NMRiH_Objective_GetModeName(char[] buffer, int maxlen)
{
	char map[PLATFORM_MAX_PATH];
	GetCurrentMap(map, sizeof(map));
	if (strncmp(map, "nmo_", 4) == 0)
		strcopy(buffer, maxlen, "objective");
	else if (strncmp(map, "nms_", 4) == 0)
		strcopy(buffer, maxlen, "survival");
	else
		strcopy(buffer, maxlen, "other");
}

int NMRiH_Objective_Count()
{
	return g_iObjectiveCount + g_iExtractionCount + g_iHealthStationCount;
}

bool NMRiH_Objective_IsExtractionActive()
{
	return g_bExtractionActive;
}

void NMRiH_Objective_Dump(int client)
{
	NMRiH_Objective_Refresh();
	char modename[32];
	NMRiH_Objective_GetModeName(modename, sizeof(modename));
	ReplyToCommand(client, "[nmrih] map mode=%s objective_boundary=%d extractionzone=%d healthstation=%d extraction_active=%d",
		modename, g_iObjectiveCount, g_iExtractionCount, g_iHealthStationCount,
		g_bExtractionActive ? 1 : 0);

	int ent = -1;
	while ((ent = FindEntityByClassname(ent, "nmrih_objective_boundary")) != INVALID_ENT_REFERENCE)
	{
		char targetname[128];
		GetEntPropString(ent, Prop_Data, "m_iName", targetname, sizeof(targetname));
		float pos[3];
		GetEntPropVector(ent, Prop_Send, "m_vecOrigin", pos);
		ReplyToCommand(client, "  objective_boundary '%s' @ (%.0f, %.0f, %.0f)", targetname, pos[0], pos[1], pos[2]);
	}
	ent = -1;
	while ((ent = FindEntityByClassname(ent, "func_nmrih_extractionzone")) != INVALID_ENT_REFERENCE)
	{
		float pos[3];
		GetEntPropVector(ent, Prop_Send, "m_vecOrigin", pos);
		ReplyToCommand(client, "  extractionzone @ (%.0f, %.0f, %.0f)", pos[0], pos[1], pos[2]);
	}
}
