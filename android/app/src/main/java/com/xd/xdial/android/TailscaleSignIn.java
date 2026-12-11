package com.xd.xdial.android;

import android.content.Context;
import org.json.JSONObject;

/** Whether this device has signed in a Tailscale line, like iOS's per-device
 * tailscaleAuthenticated. The flag is a device fact, so it stays out of the
 * profile (which the Go library owns and does not carry it); the encrypted
 * identity itself remains in IdentityStore. */
final class TailscaleSignIn {
 private static final String STORE="tailscale_sign_in";
 private TailscaleSignIn(){}

 static boolean signedIn(Context context,String lineID){
  return lineID!=null&&!lineID.isEmpty()&&context.getSharedPreferences(STORE,Context.MODE_PRIVATE).getBoolean(lineID,false);
 }
 static void record(Context context,String lineID,boolean signedIn){
  if(lineID==null||lineID.isEmpty())return;
  android.content.SharedPreferences.Editor editor=context.getSharedPreferences(STORE,Context.MODE_PRIVATE).edit();
  if(signedIn){editor.putBoolean(lineID,true);}else editor.remove(lineID);
  editor.apply();
 }
 /** The core's LocalAPI status reports a signed-in node as "Running". */
 static boolean running(String statusJSON){
  try{return statusJSON!=null&&!statusJSON.isEmpty()&&"Running".equals(new JSONObject(statusJSON).optString("backend_state"));}
  catch(Exception invalid){return false;}
 }
}
