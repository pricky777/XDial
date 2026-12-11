package com.xd.xdial.android;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Iterator;
import java.util.regex.Pattern;
import libbox.Libbox;
import org.json.JSONArray;
import org.json.JSONObject;

final class SafeProfileExport {
 private static final String[] OMIT_LINE={"identity_profile_id","identity_hostname","vpn_username","vpn_password","ss_password","trojan_password","vmess_uuid","anytls_password","tailscale_auth_key","group_url"};
 // Names the app itself writes use separators such as "·" (scenario templates,
 // cloud host lines). ":", "/" and "@", which form addresses or credentials,
 // stay rejected; numeric networks are checked by NETWORK.
 private static final Pattern TEXT=Pattern.compile("[\\p{L}\\p{M}\\p{N} _.*(),\\-·・（）【】「」、，。&+']*");
 private static final Pattern NETWORK=Pattern.compile("[0-9a-fA-F:.]+(?:/[0-9]{1,3})?");

 static byte[] encode(String runtime,int limit)throws Exception{
  String exported=Libbox.exportProfile(prepareProfile(runtime).toString());
  byte[] bytes=exported.getBytes(StandardCharsets.UTF_8);
  if(bytes.length>limit)throw new IOException();
  JSONObject document=new JSONObject(exported);
  if(!document.getJSONObject("xdial").getBoolean("requires_input"))throw new IOException();
  checkText(document,false);
  return bytes;
 }

 static JSONObject prepareProfile(String runtime)throws Exception{
  JSONObject profile=new JSONObject(runtime);
  profile.remove("region_scenarios");
  checkFieldNames(profile);
  for(String field:new String[]{"subscriptions","import_warnings","import_adjustments"}){
   if(!profile.isNull(field)&&profile.getJSONArray(field).length()!=0)throw new IOException();
  }
  JSONArray lines=profile.getJSONArray("lines");
  for(int index=0;index<lines.length();index++){
   JSONObject line=lines.getJSONObject(index);
   if(!line.isNull("native_options"))throw new IOException();
   for(String field:OMIT_LINE)line.remove(field);
  }
  if(!profile.isNull("rule_sets"))checkRules(profile.getJSONArray("rule_sets"));
  return profile;
 }

 private static void checkRules(JSONArray rules)throws Exception{
  for(int index=0;index<rules.length();index++){
   JSONObject rule=rules.getJSONObject(index);
   if(!rule.isNull("native_rule")||"native".equals(rule.getString("type")))throw new IOException();
   if(!rule.isNull("conditions"))checkRules(rule.getJSONArray("conditions"));
  }
 }

 private static void checkFieldNames(Object value)throws Exception{
  if(value instanceof JSONObject){
   JSONObject object=(JSONObject)value;
   for(Iterator<String> keys=object.keys();keys.hasNext();){
    String key=keys.next();
    if(!key.equals(key.toLowerCase(java.util.Locale.ROOT))||!key.matches("[a-z0-9_]+"))throw new IOException();
    checkFieldNames(object.get(key));
   }
  }else if(value instanceof JSONArray){
   JSONArray array=(JSONArray)value;
   for(int index=0;index<array.length();index++)checkFieldNames(array.get(index));
  }
 }

 static void checkText(Object value,boolean cidr)throws Exception{
  if(value instanceof JSONObject){
   JSONObject object=(JSONObject)value;
   for(Iterator<String> keys=object.keys();keys.hasNext();){
    String key=keys.next();checkText(key,false);
    Object entry=object.get(key);
    if((key.equals("url")||key.endsWith("_url"))&&!(entry instanceof String&&((String)entry).isEmpty()))throw new IOException();
    checkText(entry,key.equals("cidrs")||key.equals("ip_cidr"));
   }
  }else if(value instanceof JSONArray){
   JSONArray array=(JSONArray)value;
   for(int index=0;index<array.length();index++)checkText(array.get(index),cidr);
  }else if(value instanceof String){
   String text=(String)value;
   if(!TEXT.matcher(text).matches()&&!((cidr||text.indexOf('/')<0)&&NETWORK.matcher(text).matches()))throw new IOException();
  }
 }
}
