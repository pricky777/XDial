package com.xd.xdial.android;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.util.Log;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Iterator;
import java.util.Locale;
import libbox.Libbox;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** The build-time preset (Seed.json, format xdial-mobile-seed) shared with
 * iPhone, Mac and Apple TV packages. Enterprise builds inject it from
 * XDIAL_PRIVATE_CONFIG_DIR; the public repository ships none and the app
 * starts from an empty configuration. The code carries no company content. */
final class CompanySeed {
 static final String ASSET="PrivateConfig/Seed.json";
 static final String FORMAT="xdial-mobile-seed";
 static final int SCHEMA_VERSION=1;
 static final int MAX_BYTES=2*1024*1024;
 private CompanySeed(){}

 /** First install only: a broken bundled seed must not block first launch. */
 static String initialProfile(Context context)throws Exception{
  PackageInfo install=context.getPackageManager().getPackageInfo(context.getPackageName(),0);
  if(install.firstInstallTime!=install.lastUpdateTime)return "";
  try{String profile=bundledProfile(context);if(!profile.isEmpty()){Libbox.newProfileLibrary(profile);}return profile;}
  catch(Exception invalid){Log.w("XDialSeed","Bundled seed rejected; starting empty");return "";}
 }

 /** Whether this build carries a company seed. */
 static boolean bundled(Context context){
  try{String[] assets=context.getAssets().list("PrivateConfig");return assets!=null&&Arrays.asList(assets).contains("Seed.json");}
  catch(IOException unavailable){return false;}
 }

 /** The bundled seed's profile, or "" when this build carries none. */
 static String bundledProfile(Context context)throws Exception{
  if(!bundled(context))return "";
  try(InputStream input=context.getAssets().open(ASSET);ByteArrayOutputStream bytes=new ByteArrayOutputStream()){
   byte[] buffer=new byte[8192];int count;
   while((count=input.read(buffer))!=-1){
    if(bytes.size()+count>MAX_BYTES)throw new IOException("Seed too large");
    bytes.write(buffer,0,count);
   }
   return profile(new String(bytes.toByteArray(),StandardCharsets.UTF_8));
  }
 }

 /** Validates the seed envelope and returns its profile. Region mapping is
  * carried as the profile's region_scenarios, which the scenario controller reads. */
 static String profile(String seed)throws JSONException{
  JSONObject root=new JSONObject(seed);
  if(!FORMAT.equals(root.optString("format"))||root.optInt("schema_version",-1)!=SCHEMA_VERSION||root.optInt("revision",0)<1)
   throw new JSONException("Unsupported seed format");
  JSONObject profile=root.optJSONObject("profile");
  if(profile==null)throw new JSONException("Seed profile missing");
  JSONObject source=root.optJSONObject("region_scenarios");
  if(source!=null&&source.length()>0){
   JSONObject regions=new JSONObject();
   for(Iterator<String> keys=source.keys();keys.hasNext();){
    String region=keys.next(),key=region.trim().toUpperCase(Locale.ROOT),scenario=source.optString(region);
    if(!(key.equals("*")||key.matches("[A-Z]{2}"))||!hasScenario(profile,scenario))throw new JSONException("Invalid seed region");
    regions.put(key,scenario);
   }
   profile.put("region_scenarios",regions);
  }
  return profile.toString();
 }

 private static boolean hasScenario(JSONObject profile,String id){
  JSONArray scenes=profile.optJSONArray("scenarios");
  for(int index=0;scenes!=null&&index<scenes.length();index++){JSONObject scene=scenes.optJSONObject(index);if(scene!=null&&!id.isEmpty()&&id.equals(scene.optString("id")))return true;}
  return false;
 }
}
