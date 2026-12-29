#include <sourcemod>
#include <sdktools>

// Read-only ground-truth dump for the trigger_progress_weapon weld objectives.
// Never touches objective state: only prints what the game currently sees
// (active weapon, buttons, trigger-side progress fields).

public Plugin myinfo =
{
	name = "nmrih weld diag",
	author = "nbwork",
	description = "read-only weld/progress diagnostics",
	version = "1.0",
	url = ""
};

// Guesses for the trigger's accumulated-progress field (datamap name unknown).
// "use_length" / "m_flUseLength" double as a naming probe: whichever reads the
// map value (15/20) tells us which naming style this game build uses.
static const char kProgProps[][] = {
	"use_length", "m_flUseLength",
	"progress", "m_flProgress", "m_flUseProgress", "m_flProgressTime",
	"m_flAccumulatedTime", "m_flValue", "m_flAmount", "m_flPercent",
	"m_flHeldTime", "m_flTimeUseStarted", "m_flBarProgress", "m_flProgressAccum",
	"m_flNextDepression", "m_flTime"
};

static const char kIntProps[][] = {
	"spawnflags", "m_spawnFlags", "m_nSpawnFlags", "m_spawnflags",
	"m_bDisabled", "m_bIsDisabled"
};

public void OnPluginStart()
{
	RegConsoleCmd("sm_diag_weld", Cmd_DiagWeld, "dump weld/progress ground truth (read-only)");
}

public Action Cmd_DiagWeld(int client, int args)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i))
		{
			continue;
		}

		char name[32];
		GetClientName(i, name, sizeof(name));

		if (!IsPlayerAlive(i))
		{
			PrintToServer("[DIAG] %s (#%d) dead", name, i);
			continue;
		}

		int weap = GetEntPropEnt(i, Prop_Send, "m_hActiveWeapon");
		char wcls[64];
		wcls[0] = '\0';

		if (weap > 0)
		{
			GetEntityClassname(weap, wcls, sizeof(wcls));
		}

		if (wcls[0] == '\0')
		{
			strcopy(wcls, sizeof(wcls), "none");
		}

		int clip = -1;
		float nextatk = -1.0;

		if (weap > 0)
		{
			if (HasEntProp(weap, Prop_Send, "m_iClip1"))
			{
				clip = GetEntProp(weap, Prop_Send, "m_iClip1");
			}

			if (HasEntProp(weap, Prop_Send, "m_flNextPrimaryAttack"))
			{
				nextatk = GetEntPropFloat(weap, Prop_Send, "m_flNextPrimaryAttack");
			}
		}

		int buttons = GetClientButtons(i);
		float pos[3];
		GetClientAbsOrigin(i, pos);

		int usingprog = -1;

		if (HasEntProp(i, Prop_Send, "m_bUsingProgressTrigger"))
		{
			usingprog = GetEntProp(i, Prop_Send, "m_bUsingProgressTrigger");
		}
		else if (HasEntProp(i, Prop_Data, "m_bUsingProgressTrigger"))
		{
			usingprog = GetEntProp(i, Prop_Data, "m_bUsingProgressTrigger");
		}

		float stamina = -1.0;

		if (HasEntProp(i, Prop_Send, "m_flStamina"))
		{
			stamina = GetEntPropFloat(i, Prop_Send, "m_flStamina");
		}
		else if (HasEntProp(i, Prop_Data, "m_flStamina"))
		{
			stamina = GetEntPropFloat(i, Prop_Data, "m_flStamina");
		}

		float nextatk_p = -999.0;
		float idle = -999.0;
		int hoseEq = -1;
		int hoseFire = -1;
		int hp = -1;

		if (HasEntProp(i, Prop_Send, "m_iHealth"))
		{
			hp = GetEntProp(i, Prop_Send, "m_iHealth");
		}
		else if (HasEntProp(i, Prop_Data, "m_iHealth"))
		{
			hp = GetEntProp(i, Prop_Data, "m_iHealth");
		}

		if (weap > 0)
		{
			if (HasEntProp(weap, Prop_Send, "m_bHoseEquipped"))
			{
				hoseEq = GetEntProp(weap, Prop_Send, "m_bHoseEquipped");
			}

			if (HasEntProp(weap, Prop_Send, "m_bHoseFiring"))
			{
				hoseFire = GetEntProp(weap, Prop_Send, "m_bHoseFiring");
			}
		}

		if (HasEntProp(i, Prop_Data, "m_flNextAttack"))
		{
			nextatk_p = GetEntPropFloat(i, Prop_Data, "m_flNextAttack");
		}
		else if (HasEntProp(i, Prop_Send, "m_flNextAttack"))
		{
			nextatk_p = GetEntPropFloat(i, Prop_Send, "m_flNextAttack");
		}

		if (weap > 0 && HasEntProp(weap, Prop_Send, "m_flTimeWeaponIdle"))
		{
			idle = GetEntPropFloat(weap, Prop_Send, "m_flTimeWeaponIdle");
		}
		else if (weap > 0 && HasEntProp(weap, Prop_Data, "m_flTimeWeaponIdle"))
		{
			idle = GetEntPropFloat(weap, Prop_Data, "m_flTimeWeaponIdle");
		}

		float eye[3];
		GetClientEyeAngles(i, eye);

		PrintToServer("[DIAG] %s (#%d) weap=%s clip=%d nextatk=%.2f pnextatk=%.2f idle=%.2f t=%.1f hp=%d hose=%d firing=%d buttons=0x%x atk=%d use=%d duck=%d usingprog=%d stamina=%.1f pos=(%.0f %.0f %.0f) eye=(%.0f %.0f)",
			name, i, wcls, clip, nextatk, nextatk_p, idle, GetGameTime(), hp, hoseEq, hoseFire, buttons, (buttons & 1) ? 1 : 0, (buttons & 32) ? 1 : 0, (buttons & 4) ? 1 : 0,
			usingprog, stamina, pos[0], pos[1], pos[2], eye[0], eye[1]);
	}

	int ent = -1;

	while ((ent = FindEntityByClassname(ent, "trigger_progress_weapon")) != -1)
	{
		char tn[64];
		tn[0] = '\0';

		if (HasEntProp(ent, Prop_Data, "m_iName"))
		{
			GetEntPropString(ent, Prop_Data, "m_iName", tn, sizeof(tn));
		}

		float org[3];
		GetEntPropVector(ent, Prop_Send, "m_vecOrigin", org);

		char extra[512];
		extra[0] = '\0';

		for (int p = 0; p < sizeof(kProgProps); p++)
		{
			if (HasEntProp(ent, Prop_Data, kProgProps[p]))
			{
				float v = GetEntPropFloat(ent, Prop_Data, kProgProps[p]);
				Format(extra, sizeof(extra), "%s %s=%.2f", extra, kProgProps[p], v);
			}
		}

		for (int p = 0; p < sizeof(kIntProps); p++)
		{
			if (HasEntProp(ent, Prop_Data, kIntProps[p]))
			{
				int v = GetEntProp(ent, Prop_Data, kIntProps[p]);
				Format(extra, sizeof(extra), "%s %s=%d", extra, kIntProps[p], v);
			}
		}

		int act = -2;

		if (HasEntProp(ent, Prop_Send, "m_hActivator"))
		{
			act = GetEntPropEnt(ent, Prop_Send, "m_hActivator");
		}
		else if (HasEntProp(ent, Prop_Data, "m_hActivator"))
		{
			act = GetEntPropEnt(ent, Prop_Data, "m_hActivator");
		}

		int filt = -2;

		if (HasEntProp(ent, Prop_Data, "m_hFilter"))
		{
			filt = GetEntPropEnt(ent, Prop_Data, "m_hFilter");
		}

		float mins[3], maxs[3];
		bool hasBounds = false;

		if (HasEntProp(ent, Prop_Send, "m_vecMins") && HasEntProp(ent, Prop_Send, "m_vecMaxs"))
		{
			GetEntPropVector(ent, Prop_Send, "m_vecMins", mins);
			GetEntPropVector(ent, Prop_Send, "m_vecMaxs", maxs);
			hasBounds = true;
		}

		if (hasBounds)
		{
			Format(extra, sizeof(extra), "%s ctr=(%.0f %.0f %.0f) box=(%.0f %.0f %.0f)-(%.0f %.0f %.0f)", extra,
				org[0] + (mins[0] + maxs[0]) * 0.5,
				org[1] + (mins[1] + maxs[1]) * 0.5,
				org[2] + (mins[2] + maxs[2]) * 0.5,
				org[0] + mins[0], org[1] + mins[1], org[2] + mins[2],
				org[0] + maxs[0], org[1] + maxs[1], org[2] + maxs[2]);
		}

		if (HasEntProp(ent, Prop_Data, "m_flProgress"))
		{
			Format(extra, sizeof(extra), "%s prog=%.2f", extra, GetEntPropFloat(ent, Prop_Data, "m_flProgress"));
		}
		else if (HasEntProp(ent, Prop_Send, "m_flProgress"))
		{
			Format(extra, sizeof(extra), "%s progS=%.2f", extra, GetEntPropFloat(ent, Prop_Send, "m_flProgress"));
		}

		PrintToServer("[DIAG] TRIG ent=%d name=\"%s\" origin=(%.0f %.0f %.0f) activator=%d filter=%d%s",
			ent, tn, org[0], org[1], org[2], act, filt, extra);
	}

	int to = -1;

	while ((to = FindEntityByClassname(to, "trigger_once")) != -1)
	{
		char ton[64];
		ton[0] = '\0';

		if (HasEntProp(to, Prop_Data, "m_iName"))
		{
			GetEntPropString(to, Prop_Data, "m_iName", ton, sizeof(ton));
		}

		int dis = -1;

		if (HasEntProp(to, Prop_Data, "m_bDisabled"))
		{
			dis = GetEntProp(to, Prop_Data, "m_bDisabled");
		}

		int sf = -1;

		if (HasEntProp(to, Prop_Data, "m_spawnflags"))
		{
			sf = GetEntProp(to, Prop_Data, "m_spawnflags");
		}

		float org2[3];
		GetEntPropVector(to, Prop_Send, "m_vecOrigin", org2);

		char box[160];
		box[0] = '\0';

		if (HasEntProp(to, Prop_Send, "m_vecMins") && HasEntProp(to, Prop_Send, "m_vecMaxs"))
		{
			float mins[3], maxs[3];
			GetEntPropVector(to, Prop_Send, "m_vecMins", mins);
			GetEntPropVector(to, Prop_Send, "m_vecMaxs", maxs);
			Format(box, sizeof(box), " box=(%.0f %.0f %.0f)-(%.0f %.0f %.0f)",
				org2[0] + mins[0], org2[1] + mins[1], org2[2] + mins[2],
				org2[0] + maxs[0], org2[1] + maxs[1], org2[2] + maxs[2]);
		}

		PrintToServer("[DIAG] ONCE ent=%d name=\"%s\" origin=(%.0f %.0f %.0f) disabled=%d spawnflags=%d%s",
			to, ton, org2[0], org2[1], org2[2], dis, sf, box);
	}

	int h = -1;

	while ((h = FindEntityByClassname(h, "trigger_hurt")) != -1)
	{
		char hn[64];
		hn[0] = '\0';

		if (HasEntProp(h, Prop_Data, "m_iName"))
		{
			GetEntPropString(h, Prop_Data, "m_iName", hn, sizeof(hn));
		}

		float horg[3];
		GetEntPropVector(h, Prop_Send, "m_vecOrigin", horg);

		float hmin[3], hmax[3];
		bool hb = false;

		if (HasEntProp(h, Prop_Send, "m_vecMins") && HasEntProp(h, Prop_Send, "m_vecMaxs"))
		{
			GetEntPropVector(h, Prop_Send, "m_vecMins", hmin);
			GetEntPropVector(h, Prop_Send, "m_vecMaxs", hmax);
			hb = true;
		}

		float dmg = -1.0;
		int dtype = -1;

		if (HasEntProp(h, Prop_Data, "m_flDamage"))
		{
			dmg = GetEntPropFloat(h, Prop_Data, "m_flDamage");
		}

		if (HasEntProp(h, Prop_Data, "m_bitsDamageType"))
		{
			dtype = GetEntProp(h, Prop_Data, "m_bitsDamageType");
		}

		if (hb)
		{
			PrintToServer("[DIAG] HURT ent=%d name=\"%s\" box=(%.0f %.0f %.0f)-(%.0f %.0f %.0f) dmg=%.1f dtype=%d",
				h, hn,
				horg[0] + hmin[0], horg[1] + hmin[1], horg[2] + hmin[2],
				horg[0] + hmax[0], horg[1] + hmax[1], horg[2] + hmax[2],
				dmg, dtype);
		}
		else
		{
			PrintToServer("[DIAG] HURT ent=%d name=\"%s\" origin=(%.0f %.0f %.0f) nobounds dmg=%.1f dtype=%d",
				h, hn, horg[0], horg[1], horg[2], dmg, dtype);
		}
	}

	return Plugin_Handled;
}
