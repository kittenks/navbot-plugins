#include <sourcemod>
#include <navbot>
#include <navbot_stocks>

#pragma newdecls required
#pragma semicolon 1

public Plugin myinfo =
{
	name = "Nav Diag",
	author = "diag",
	description = "Diagnoses blocked areas and path failures between two points.",
	version = "1.0.0",
	url = ""
};

int g_Team;
bool g_BlockAware;
bool g_FullCost;
int g_LogClient;
int g_RejectCount;

public void OnPluginStart()
{
	RegAdminCmd("sm_navdiag", Cmd_NavDiag, ADMFLAG_CHEATS,
		"sm_navdiag <x1> <y1> <z1> <x2> <y2> <z2> [team]");
	RegAdminCmd("sm_navdiag_bot", Cmd_NavDiagBot, ADMFLAG_CHEATS,
		"sm_navdiag_bot <client> <x> <y> <z> - mirrors the live bot path call");
	RegAdminCmd("sm_navdiag_model", Cmd_NavDiagModel, ADMFLAG_CHEATS,
		"sm_navdiag_model <model> - finds live entities using a brush model (e.g. *456)");
}

// Finds every live entity whose collision model matches, so a table trigmodel like *456
// can be verified against the running map (the offline .obj was built from the BSP lump).
Action Cmd_NavDiagModel(int client, int args)
{
	if (args < 1)
	{
		ReplyToCommand(client, "[NavDiag] usage: sm_navdiag_model <model>");
		return Plugin_Handled;
	}

	char want[64];
	GetCmdArg(1, want, sizeof(want));

	int found = 0;
	int shown = 0;
	int hasprop = 0;
	int nonempty = 0;

	for (int ent = 1; ent < 2048; ent++)
	{
		if (!IsValidEntity(ent))
		{
			continue;
		}

		char mdl[64];
		mdl[0] = '\0';

		if (!HasEntProp(ent, Prop_Data, "model"))
		{
			continue;
		}

		hasprop++;
		GetEntPropString(ent, Prop_Data, "model", mdl, sizeof(mdl));

		if (mdl[0] == '\0')
		{
			continue;
		}

		nonempty++;

		// debug: show a sample of what the lookup actually sees
		if (shown < 8)
		{
			char cls0[64];
			GetEntityClassname(ent, cls0, sizeof(cls0));
			ReplyToCommand(client, "[NavDiag] sample ent=%d cls=%s model=%s", ent, cls0, mdl);
			shown++;
		}

		if (!StrEqual(mdl, want) && !(StrEqual(want, "*") && mdl[0] == '*' && mdl[1] != '\0'))
		{
			continue;
		}

		char cls[64];
		GetEntityClassname(ent, cls, sizeof(cls));
		char tn[64];
		tn[0] = '\0';

		if (HasEntProp(ent, Prop_Data, "targetname"))
		{
			GetEntPropString(ent, Prop_Data, "targetname", tn, sizeof(tn));
		}

		float origin[3];
		origin[0] = origin[1] = origin[2] = 0.0;

		if (HasEntProp(ent, Prop_Data, "m_vecOrigin"))
		{
			GetEntPropVector(ent, Prop_Data, "m_vecOrigin", origin);
		}

		int disabled = HasEntProp(ent, Prop_Data, "m_bDisabled") ? GetEntProp(ent, Prop_Data, "m_bDisabled") : -1;

		ReplyToCommand(client, "[NavDiag] model %s -> ent=%d cls=%s tn=%s origin=(%.0f %.0f %.0f) disabled=%d",
			want, ent, cls, tn, origin[0], origin[1], origin[2], disabled);
		found++;
	}

	ReplyToCommand(client, "[NavDiag] model %s: %d entit%s (hasprop=%d nonempty=%d)", want, found, found == 1 ? "y" : "ies", hasprop, nonempty);
	return Plugin_Handled;
}

Address g_BotMoveIface;

// mirrors the live bot: bot movement interface traversability (blocked + dead areas) + jump/drop/gap
float GCostBot(Address toArea, Address fromArea, Address ladder, Address offmesh, Address elevator)
{
	if (fromArea == Address_Null)
	{
		return 0.0;
	}

	if (!NavBotMovementInterface.IsAreaTraversable(g_BotMoveIface, toArea))
	{
		LogReject(fromArea, toArea, "NOT TRAVERSABLE (blocked or dead area)");
		return -1.0;
	}

	if (ladder == Address_Null && offmesh == Address_Null && elevator == Address_Null)
	{
		float deltaZ = NavBotNavArea.ComputeAdjacentConnectionHeightChange(fromArea, toArea);

		if (deltaZ >= STEP_HEIGHT)
		{
			if (deltaZ > MAX_JUMP)
			{
				LogReject(fromArea, toArea, "jump too high", deltaZ, MAX_JUMP);
				return -1.0;
			}
		}
		else if (deltaZ < -MAX_DROP)
		{
			LogReject(fromArea, toArea, "drop too far", deltaZ, -MAX_DROP);
			return -1.0;
		}

		float gap = NavBotNavArea.ComputeAdjacentConnectionGapDistance(fromArea, toArea);

		if (gap >= MAX_GAP)
		{
			LogReject(fromArea, toArea, "gap too wide", gap, MAX_GAP);
			return -1.0;
		}
	}

	float c1[3];
	float c2[3];
	NavBotNavArea.GetCenter(toArea, c1);
	NavBotNavArea.GetCenter(fromArea, c2);
	return GetVectorDistance(c1, c2);
}

Action Cmd_NavDiagBot(int client, int args)
{
	if (args < 4)
	{
		ReplyToCommand(client, "[NavDiag] usage: sm_navdiag_bot <client> <x> <y> <z>");
		return Plugin_Handled;
	}

	char buf[32];
	GetCmdArg(1, buf, sizeof(buf));
	int target = StringToInt(buf);

	if (target < 1 || target > MaxClients || !IsClientInGame(target))
	{
		ReplyToCommand(client, "[NavDiag] invalid client");
		return Plugin_Handled;
	}

	float goal[3];
	for (int i = 0; i < 3; i++)
	{
		GetCmdArg(i + 2, buf, sizeof(buf));
		goal[i] = StringToFloat(buf);
	}

	g_Team = GetClientTeam(target);
	g_LogClient = client;

	NavBot bot = view_as<NavBot>(target);
	NavBotBasePlayer base = NavBotBasePlayer(target);
	g_BotMoveIface = bot.GetMovementInterface();

	base.ForceUpdateLastKnownNavArea();
	Address lastArea = base.GetLastKnownNavArea();
	float origin[3];
	GetClientAbsOrigin(target, origin);
	Address nearest = NavBotNavMesh.GetNearestNavArea(origin, 512.0, false, true);
	Address goalArea = NavBotNavMesh.GetNearestNavArea(goal, 200.0, true, true);

	ReplyToCommand(client, "[NavDiag] bot %d team=%d origin=<%.0f %.0f %.0f> iface=%s stuck=%d stuckdur=%.1f",
		target, g_Team, origin[0], origin[1], origin[2], g_BotMoveIface == Address_Null ? "NULL" : "OK",
		NavBotMovementInterface.IsStuck(g_BotMoveIface) ? 1 : 0,
		NavBotMovementInterface.GetStuckDuration(g_BotMoveIface));
	PrintAreaInfo(client, "lastKnownNavArea", lastArea);
	PrintAreaInfo(client, "nearest(from origin)", nearest);
	PrintAreaInfo(client, "goalArea (LOS+ground,200)", goalArea);

	if (lastArea == Address_Null)
	{
		ReplyToCommand(client, "[NavDiag] bot has NULL last known area <- live fails with different message, so not this");
		return Plugin_Handled;
	}

	// traversability probe on the debug route areas
	int probe[] = {2131, 1354, 1741, 2135, 21362, 21363, 1450, 1451, 23766, 23765, 18627, 1950, 17863, 1066, 1650, 1651, 1627, 3908};
	ReplyToCommand(client, "[NavDiag] IsAreaTraversable(bot) probe:");
	for (int i = 0; i < sizeof(probe); i++)
	{
		Address a = NavBotNavMesh.GetNavAreaByID(probe[i]);
		if (a == Address_Null)
		{
			ReplyToCommand(client, "[NavDiag]   #%d: NOT FOUND", probe[i]);
			continue;
		}
		bool trav = NavBotMovementInterface.IsAreaTraversable(g_BotMoveIface, a);
		ReplyToCommand(client, "[NavDiag]   #%d: traversable=%d", probe[i], trav ? 1 : 0);
	}

	// full live-mirror search from the bot's last known area
	g_RejectCount = 0;
	NavBotNavAStarSearch search = new NavBotNavAStarSearch();
	search.GCostCallback = GCostBot;
	search.HCostCallback = HCost;
	search.StartArea = lastArea;
	search.SetGoalPosition(goal);
	search.RunSearch();

	if (search.FoundPath)
	{
		NavBotNavAreaVector path = search.GetPath();
		ReplyToCommand(client, "[NavDiag] LIVE-MIRROR search: FOUND %d areas, %d rejections", path.Size, g_RejectCount);
		delete path;
	}
	else
	{
		ReplyToCommand(client, "[NavDiag] LIVE-MIRROR search: NO PATH, %d rejections <- reproduces live failure", g_RejectCount);
	}

	delete search;
	g_LogClient = 0;
	return Plugin_Handled;
}

// mirrors IGroundPathCost defaults for NMRiH (IMovement base): step 18, jump 57, drop 450, gap 200
const float STEP_HEIGHT = 18.0;
const float MAX_JUMP = 57.0;
const float MAX_DROP = 450.0;
const float MAX_GAP = 200.0;

void LogReject(Address fromArea, Address toArea, const char[] reason, float v1 = 0.0, float v2 = 0.0)
{
	g_RejectCount++;
	if (g_RejectCount > 40 || g_LogClient <= 0)
	{
		return;
	}
	int fid = NavBotNavArea.GetID(fromArea);
	int tid = NavBotNavArea.GetID(toArea);
	ReplyToCommand(g_LogClient, "[NavDiag]   REJECT #%d -> #%d: %s (%.1f vs %.1f)", fid, tid, reason, v1, v2);
}

float GCost(Address toArea, Address fromArea, Address ladder, Address offmesh, Address elevator)
{
	if (fromArea == Address_Null)
	{
		return 0.0;
	}

	if (g_BlockAware && NavBotNavArea.IsBlocked(toArea, g_Team, false))
	{
		LogReject(fromArea, toArea, "blocked");
		return -1.0;
	}

	if (g_FullCost && ladder == Address_Null && offmesh == Address_Null && elevator == Address_Null)
	{
		// bot: HandleJumpsAndDrops + CheckGapJump
		float deltaZ = NavBotNavArea.ComputeAdjacentConnectionHeightChange(fromArea, toArea);

		if (deltaZ >= STEP_HEIGHT)
		{
			if (deltaZ > MAX_JUMP)
			{
				LogReject(fromArea, toArea, "jump too high", deltaZ, MAX_JUMP);
				return -1.0;
			}
		}
		else if (deltaZ < -MAX_DROP)
		{
			LogReject(fromArea, toArea, "drop too far", deltaZ, -MAX_DROP);
			return -1.0;
		}

		float gap = NavBotNavArea.ComputeAdjacentConnectionGapDistance(fromArea, toArea);

		if (gap >= MAX_GAP)
		{
			LogReject(fromArea, toArea, "gap too wide", gap, MAX_GAP);
			return -1.0;
		}
	}
	else if (g_BlockAware && ladder == Address_Null && offmesh == Address_Null && elevator == Address_Null)
	{
		float heightdiff = NavBotNavArea.ComputeAdjacentConnectionHeightChange(fromArea, toArea);

		if (heightdiff > 72.0 || heightdiff < -900.0)
		{
			return -1.0;
		}
	}

	float c1[3];
	float c2[3];
	NavBotNavArea.GetCenter(toArea, c1);
	NavBotNavArea.GetCenter(fromArea, c2);
	return GetVectorDistance(c1, c2);
}

float HCost(Address area, const float goal[3])
{
	float c[3];
	NavBotNavArea.GetCenter(area, c);
	return GetVectorDistance(c, goal);
}

void PrintBlockedTeams(int client, Address area)
{
	// explicit false for ignoreNavBlockers: reads m_navblockers, volume, teamCanUse, m_isBlocked
	char buf[128];
	buf[0] = 0;
	for (int t = 0; t <= 5; t++)
	{
		int b = NavBotNavArea.IsBlocked(area, t, false) ? 1 : 0;
		char piece[24];
		Format(piece, sizeof(piece), " t%d=%d", t, b);
		StrCat(buf, sizeof(buf), piece);
	}
	ReplyToCommand(client, "[NavDiag]   blocked-by-team:%s any=%d",
		buf, NavBotNavArea.IsBlocked(area, NAVBOT_NAV_TEAM_ANY, false) ? 1 : 0);
}

void PrintAreaInfo(int client, const char[] label, Address area)
{
	if (area == Address_Null)
	{
		ReplyToCommand(client, "[NavDiag] %s: NULL", label);
		return;
	}

	int id = NavBotNavArea.GetID(area);
	float c[3];
	NavBotNavArea.GetCenter(area, c);
	ReplyToCommand(client, "[NavDiag] %s: #%d center=<%.0f %.0f %.0f>",
		label, id, c[0], c[1], c[2]);
	PrintBlockedTeams(client, area);
}

Action Cmd_NavDiag(int client, int args)
{
	if (args < 6)
	{
		ReplyToCommand(client, "[NavDiag] usage: sm_navdiag <x1> <y1> <z1> <x2> <y2> <z2> [team]");
		return Plugin_Handled;
	}

	char buf[32];
	float start[3];
	float goal[3];

	for (int i = 0; i < 3; i++)
	{
		GetCmdArg(i + 1, buf, sizeof(buf));
		start[i] = StringToFloat(buf);
	}

	for (int i = 0; i < 3; i++)
	{
		GetCmdArg(i + 4, buf, sizeof(buf));
		goal[i] = StringToFloat(buf);
	}

	if (args >= 7)
	{
		GetCmdArg(7, buf, sizeof(buf));
		g_Team = StringToInt(buf);
	}
	else
	{
		g_Team = 0;

		for (int i = 1; i <= MaxClients; i++)
		{
			if (IsClientInGame(i))
			{
				g_Team = GetClientTeam(i);
				break;
			}
		}
	}

	ReplyToCommand(client, "[NavDiag] in-game client teams:");
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
		{
			char name[32];
			GetClientName(i, name, sizeof(name));
			ReplyToCommand(client, "[NavDiag]   client %d \"%s\" team=%d", i, name, GetClientTeam(i));
		}
	}

	if (!NavBotNavMesh.IsLoaded())
	{
		ReplyToCommand(client, "[NavDiag] nav mesh not loaded!");
		return Plugin_Handled;
	}

	// mirror the bot: start = nearest area, goal uses the bot's LOS+ground parameters
	Address startArea = NavBotNavMesh.GetNearestNavArea(start, 512.0, false, true);
	Address goalLos = NavBotNavMesh.GetNearestNavArea(goal, 200.0, true, true);
	Address goalPlain = NavBotNavMesh.GetNearestNavArea(goal, 200.0, false, true);

	ReplyToCommand(client, "[NavDiag] team=%d start=<%.0f %.0f %.0f> goal=<%.0f %.0f %.0f>",
		g_Team, start[0], start[1], start[2], goal[0], goal[1], goal[2]);
	PrintAreaInfo(client, "startArea", startArea);
	PrintAreaInfo(client, "goalArea (bot params: LOS+ground, 200)", goalLos);
	PrintAreaInfo(client, "goalArea (plain, 200)", goalPlain);

	if (startArea == Address_Null)
	{
		ReplyToCommand(client, "[NavDiag] no start area, aborting.");
		return Plugin_Handled;
	}

	// Search A: graph only (ignore blocked), to see the raw route and its blocked areas
	NavBotNavAStarSearch searchA = new NavBotNavAStarSearch();
	searchA.GCostCallback = GCost;
	searchA.HCostCallback = HCost;
	searchA.StartArea = startArea;
	searchA.SetGoalPosition(goal);
	g_BlockAware = false;
	searchA.RunSearch();

	if (!searchA.FoundPath)
	{
		ReplyToCommand(client, "[NavDiag] Search A (graph): NO PATH");
	}
	else
	{
		NavBotNavAreaVector path = searchA.GetPath();
		ReplyToCommand(client, "[NavDiag] Search A (graph): FOUND, %d areas (end -> start):", path.Size);

		for (int i = 0; i < path.Size; i++)
		{
			Address area = path.At(i);
			int id = NavBotNavArea.GetID(area);
			float c[3];
			NavBotNavArea.GetCenter(area, c);
			ReplyToCommand(client, "[NavDiag]   #%d <%.0f %.0f %.0f>", id, c[0], c[1], c[2]);
			PrintBlockedTeams(client, area);
		}

		delete path;
	}

	delete searchA;

	// Search B: bot-like (blocked areas + height limits are dead ends)
	NavBotNavAStarSearch searchB = new NavBotNavAStarSearch();
	searchB.GCostCallback = GCost;
	searchB.HCostCallback = HCost;
	searchB.StartArea = startArea;
	searchB.SetGoalPosition(goal);
	g_BlockAware = true;
	searchB.RunSearch();

	if (searchB.FoundPath)
	{
		ReplyToCommand(client, "[NavDiag] Search B (blocked-aware): FOUND");
	}
	else
	{
		ReplyToCommand(client, "[NavDiag] Search B (blocked-aware): NO PATH <- bot cost sees no route");
	}

	delete searchB;

	// Search C: full bot cost (blocked + jump/drop/gap with IMovement defaults)
	g_LogClient = client;
	g_RejectCount = 0;
	NavBotNavAStarSearch searchC = new NavBotNavAStarSearch();
	searchC.GCostCallback = GCost;
	searchC.HCostCallback = HCost;
	searchC.StartArea = startArea;
	searchC.SetGoalPosition(goal);
	g_BlockAware = true;
	g_FullCost = true;
	searchC.RunSearch();
	g_FullCost = false;

	if (searchC.FoundPath)
	{
		NavBotNavAreaVector path = searchC.GetPath();
		ReplyToCommand(client, "[NavDiag] Search C (full bot cost): FOUND, %d areas, %d rejections", path.Size, g_RejectCount);
		for (int i = 0; i < path.Size; i++)
		{
			Address area = path.At(i);
			ReplyToCommand(client, "[NavDiag]   #%d", NavBotNavArea.GetID(area));
		}
		delete path;
	}
	else
	{
		ReplyToCommand(client, "[NavDiag] Search C (full bot cost): NO PATH, %d rejections <- matches live bot failure", g_RejectCount);
	}

	delete searchC;
	g_LogClient = 0;
	return Plugin_Handled;
}
