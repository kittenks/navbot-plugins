/**
 * File command channel for the headless NMRiH test server.
 *
 * The server runs under cdb with no attached console, so console input can be
 * lost at any moment. This module polls a plain text file and executes every
 * line of it as a server command, then empties the file. It is only a control
 * channel for local debugging, it never touches gameplay state on its own.
 */

#define FILE_CMD_MAX_LINE 1024

ConVar g_cvFileCmdPath;
ConVar g_cvFileCmdDebug;
Handle g_hFileCmdTimer = INVALID_HANDLE;

void NMRiH_FileCmd_OnPluginStart()
{
	g_cvFileCmdPath = CreateConVar("nm_filecmd_path", "D:\\nmrih\\cmd.txt", "Path of the file polled for console commands.", FCVAR_NONE);
	g_cvFileCmdDebug = CreateConVar("nm_filecmd_debug", "1", "Print executed file commands to the server console.", FCVAR_NONE);

	RegAdminCmd("sm_filecmd", Cmd_FileCmd, ADMFLAG_ROOT, "sm_filecmd <command...> | sm_filecmd status");
	NMRiH_FileCmd_StartTimer();
}

void NMRiH_FileCmd_OnMapStart()
{
	NMRiH_FileCmd_StartTimer();
}

void NMRiH_FileCmd_StartTimer()
{
	if (g_hFileCmdTimer != INVALID_HANDLE)
	{
		KillTimer(g_hFileCmdTimer);
		g_hFileCmdTimer = INVALID_HANDLE;
	}

	g_hFileCmdTimer = CreateTimer(1.0, Timer_FileCmd, _, TIMER_REPEAT);
}

Action Timer_FileCmd(Handle timer)
{
	char path[PLATFORM_MAX_PATH];
	g_cvFileCmdPath.GetString(path, sizeof(path));

	if (!FileExists(path))
	{
		return Plugin_Continue;
	}

	File file = OpenFile(path, "r");

	if (file == null)
	{
		return Plugin_Continue;
	}

	char line[FILE_CMD_MAX_LINE];
	int executed = 0;

	while (!IsEndOfFile(file) && ReadFileLine(file, line, sizeof(line)))
	{
		TrimString(line);

		if (line[0] == '\0' || StrContains(line, "//", false) == 0)
		{
			continue;
		}

		if (g_cvFileCmdDebug.BoolValue)
		{
			PrintToServer("[FILECMD] %s", line);
		}

		ServerCommand("%s", line);
		executed++;
	}

	file.Close();

	File truncate = OpenFile(path, "w");

	if (truncate != null)
	{
		truncate.Close();
	}

	if (executed > 0 && g_cvFileCmdDebug.BoolValue)
	{
		PrintToServer("[FILECMD] executed %d command(s)", executed);
	}

	return Plugin_Continue;
}

Action Cmd_FileCmd(int client, int args)
{
	char path[PLATFORM_MAX_PATH];
	g_cvFileCmdPath.GetString(path, sizeof(path));

	if (args == 0)
	{
		ReplyToCommand(client, "[FILECMD] path=%s debug=%d active=%d", path, g_cvFileCmdDebug.IntValue, g_hFileCmdTimer != INVALID_HANDLE);
		return Plugin_Handled;
	}

	char arg1[64];
	GetCmdArg(1, arg1, sizeof(arg1));

	if (StrEqual(arg1, "status", false))
	{
		ReplyToCommand(client, "[FILECMD] path=%s debug=%d active=%d", path, g_cvFileCmdDebug.IntValue, g_hFileCmdTimer != INVALID_HANDLE);
		return Plugin_Handled;
	}

	char command[512];
	GetCmdArgString(command, sizeof(command));

	if (g_cvFileCmdDebug.BoolValue)
	{
		PrintToServer("[FILECMD] exec %s", command);
	}

	ServerCommand("%s", command);

	return Plugin_Handled;
}
