package com.xd.xdial.android;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.provider.Settings;

public final class SystemVpnSettings {
 private SystemVpnSettings() {}

 enum Grant { ALLOWED, NOT_ALLOWED, UNKNOWN }
 static Grant grant(Activity activity){
  android.app.AppOpsManager ops=activity.getSystemService(android.app.AppOpsManager.class);
  if(ops==null)return Grant.UNKNOWN;
  try{
   int mode=ops.checkOpNoThrow("android:activate_vpn",android.os.Process.myUid(),activity.getPackageName());
   if(mode==android.app.AppOpsManager.MODE_ALLOWED)return Grant.ALLOWED;
   if(mode==android.app.AppOpsManager.MODE_IGNORED || mode==android.app.AppOpsManager.MODE_ERRORED || mode==android.app.AppOpsManager.MODE_DEFAULT)return Grant.NOT_ALLOWED;
  }catch(SecurityException | IllegalArgumentException unavailable){}
  return Grant.UNKNOWN;
 }
 public static boolean open(Activity activity) {
  try {
   activity.startActivity(new Intent(Settings.ACTION_VPN_SETTINGS));
   return true;
  } catch (ActivityNotFoundException | SecurityException unavailable) {
   new AlertDialog.Builder(activity)
    .setTitle(R.string.hh_vpn_settings)
    .setMessage(R.string.hh_vpn_help)
    .setPositiveButton(R.string.hh_ok, null).show();
   return false;
  }
 }
}
