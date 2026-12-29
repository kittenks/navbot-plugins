/**
 * File command channel for the headless NMRiH test server.
 *
 * The server runs under cdb with no attached console, so console input can be
 * lost at any moment. This module polls a plain text file and executes every
 * line of it as a server command, then empties the file. It is only a control
 * channel for local debugging, it never touches gameplay state on its own.
 *
 * Cross-platform notes (Windows and Linux servers):
 *  - The default path "cmd.txt" is relative. SourceMod resolves relative
 *    paths against the game directory on both operating systems, so the same
 *    plugin and config work everywhere (Windows test server:
 *    D:\nmrih\nmrih\cmd.txt, Linux: <install>/nmrih/cmd.txt).
 *  - Backslashes in the configured path are converted to forward slashes
 *    before use. Both operating systems accept "/" as a separator, so a
 *    config written for one system keeps working on the other.
 *  - Absolute paths (drive letter or leading "/") are also honored. SourceMod
 *    would otherwise prepend the game directory to them, so they are passed
 *    with the "file://" prefix that makes FileExists/OpenFile skip the join.
 */

#define FILE_CMD_MAX_LINE 1024

ConVar g_cvFileCmdPath;
ConVar g_cvFileCmdDebug;
Handle g_hFileCmdTimer = INVALID_HANDLE;
bool g_bFileCmdTruncateWarned = false;

void NMRiH_FileCmd_OnPluginStart()
{
	g_cvFileCmdPath = CreateConVar("nm_filecmd_path", "cmd.txt", "Path of the file polled for console commands. Relative paths resolve against the game directory; absolute paths are used as-is; backslashes are treated as forward slashes.", FCVAR_NONE);
	g_cvFileCmdDebug = CreateConVar("nm_filecmd_debug", "1", "Print executed file commands to the server console.", FCVAR_NONE);

	RegAdminCmd("sm_filecmd", Cmd_FileCmd, ADMFLAG_ROOT, "sm_filecmd <command...> | sm_filecmd status");
	NMRiH_FileCmd_StartTimer();
}

void NMRiH_FileCmd_OnMapStart()
{
	NMRiH_FileCmd_StartTimer();
}

/**
 * Converts Windows-style separators to forward slashes so a single path
 * configuration works on both operating systems. Win32 accepts "/" too, and
 * Linux cannot open a path that still contains backslashes.
 */
void NMRiH_FileCmd_NormalizePath(char[] path, int maxlen)
{
	for (int i = 0; path[i] != '\0' && i < maxlen; i++)
	{
		if (path[i] == '\\')
		{
			path[i] = '/';
		}
	}
}

/**
 * True for Windows drive paths (D:\...), UNC paths (\\server\share) and
 * POSIX absolute paths (/...).
 */
bool NMRiH_FileCmd_IsAbsolute(const char[] path)
{
	if (path[0] == '/' || path[0] == '\\')
	{
		return true;
	}

	// Drive letter followed by a separator, e.g. "D:/..." or "D:\...".
	return (path[0] != '\0' && path[1] == ':' && (path[2] == '/' || path[2] == '\\'));
}

/**
 * SourceMod's FileExists/OpenFile prepend the game directory to the path
 * unconditionally; the "file://" prefix makes them use the path as-is.
 * Relative paths are returned unchanged so they resolve against the game
 * directory on every platform.
 */
void NMRiH_FileCmd_ResolvePath(const char[] path, char[] resolved, int maxlen)
{
	if (strncmp(path, "file://", 7) == 0 || !NMRiH_FileCmd_IsAbsolute(path))
	{
		strcopy(resolved, maxlen, path);
		return;
	}

	Format(resolved, maxlen, "file://%s", path);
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
	NMRiH_FileCmd_NormalizePath(path, sizeof(path));

	if (path[0] == '\0')
	{
		return Plugin_Continue;
	}

	char resolved[PLATFORM_MAX_PATH];
	NMRiH_FileCmd_ResolvePath(path, resolved, sizeof(resolved));

	if (!FileExists(resolved))
	{
		return Plugin_Continue;
	}

	File file = OpenFile(resolved, "r");

	if (file == null)
	{
		if (g_cvFileCmdDebug.BoolValue)
		{
			PrintToServer("[FILECMD] WARNING: %s exists but could not be opened for reading (locked by another process?).", path);
		}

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

	// Clear the file so consumed commands are not executed again on the next
	// tick. On Windows the writer may hold the file briefly; if the truncate
	// fails we warn once instead of silently re-running the same commands.
	File truncate = OpenFile(resolved, "w");

	if (truncate != null)
	{
		truncate.Close();
		g_bFileCmdTruncateWarned = false;
	}
	else if (!g_bFileCmdTruncateWarned)
	{
		PrintToServer("[FILECMD] WARNING: could not clear %s after %d command(s); it will be retried next second.", path, executed);
		g_bFileCmdTruncateWarned = true;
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
	NMRiH_FileCmd_NormalizePath(path, sizeof(path));

	if (args == 0)
	{
		ReplyToCommand(client, "[FILECMD] path=%s debug=%d active=%d", path, g_cvFileCmdDebug.IntValue, g_hFileCmdTimer != INVALID_HANDLE);
		return Plugin_Handled;
	}

	char arg1[64];
	GetCmdArg(1, arg1, sizeof(arg1));

	if (StrEqual(arg1, "status", false))
	{
		char resolved[PLATFORM_MAX_PATH];
		NMRiH_FileCmd_ResolvePath(path, resolved, sizeof(resolved));
		ReplyToCommand(client, "[FILECMD] path=%s debug=%d active=%d exists=%d", path, g_cvFileCmdDebug.IntValue, g_hFileCmdTimer != INVALID_HANDLE, FileExists(resolved));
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
