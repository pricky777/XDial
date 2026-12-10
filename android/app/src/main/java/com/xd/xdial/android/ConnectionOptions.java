package com.xd.xdial.android;

import android.content.Context;
import android.content.SharedPreferences;

final class ConnectionOptions {
 static final String OPEN="connect_on_open", RETRY="retry_transient_error", HANDOVER="resume_on_network_change";
 private static SharedPreferences prefs(Context context){return context.getSharedPreferences("connection_options",Context.MODE_PRIVATE);}
 static boolean enabled(Context context,String option){return prefs(context).getBoolean(option,!OPEN.equals(option));}
 static void set(Context context,String option,boolean enabled){prefs(context).edit().putBoolean(option,enabled).apply();}
}
