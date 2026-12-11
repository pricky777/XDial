package com.xd.xdial.android;

import java.io.IOException;
import java.util.ArrayDeque;
import java.util.HashSet;
import java.util.LinkedHashMap;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** VPN account views and edits, matching iOS AppState account handling.
 * Views carry only identity, name, user name and state, never the password;
 * the edited document is validated again when the profile library stores it. */
final class VpnAccounts {
 private VpnAccounts(){}

 static boolean complete(JSONObject line){
  return !line.optString("vpn_server").trim().isEmpty()&&!line.optString("vpn_username").trim().isEmpty()&&!line.optString("vpn_password").isEmpty();
 }
 private static JSONObject view(JSONObject line)throws JSONException{
  return new JSONObject().put("id",line.optString("id")).put("name",line.optString("name")).put("username",line.optString("vpn_username").trim()).put("complete",complete(line));
 }
 private static boolean enabledVpn(JSONObject line){return line!=null&&"vpn".equals(line.optString("type"))&&line.optBoolean("enabled");}

 /** Every enabled VPN line with its sign-in state. */
 static JSONArray list(String profile)throws JSONException{
  JSONArray lines=new JSONObject(profile).optJSONArray("lines"),result=new JSONArray();
  for(int index=0;lines!=null&&index<lines.length();index++){JSONObject line=lines.optJSONObject(index);if(enabledVpn(line))result.put(view(line));}
  return result;
 }

 /** The enabled VPN accounts a scenario references through its default line
  * and enabled rule bindings, groups expanded; default line first, then profile
  * order. "required" is the first one that still needs sign-in. */
 static JSONObject forScenario(String profile,String scenarioID)throws JSONException{
  JSONObject root=new JSONObject(profile);JSONObject result=new JSONObject().put("accounts",new JSONArray()).put("preferred","").put("required","");
  JSONObject scenario=null;JSONArray scenes=root.optJSONArray("scenarios");
  for(int index=0;scenes!=null&&index<scenes.length();index++){JSONObject item=scenes.optJSONObject(index);if(item!=null&&scenarioID.equals(item.optString("id")))scenario=item;}
  if(scenario==null)return result;
  LinkedHashMap<String,JSONObject> lines=new LinkedHashMap<>();JSONArray catalog=root.optJSONArray("lines");
  for(int index=0;catalog!=null&&index<catalog.length();index++){JSONObject line=catalog.optJSONObject(index);if(line!=null)lines.put(line.optString("id"),line);}
  HashSet<String> activeRules=new HashSet<>();JSONArray rules=root.optJSONArray("rule_sets");
  for(int index=0;rules!=null&&index<rules.length();index++){JSONObject rule=rules.optJSONObject(index);if(rule!=null&&rule.optBoolean("enabled"))activeRules.add(rule.optString("id"));}
  ArrayDeque<String> pending=new ArrayDeque<>();String fallback=scenario.optString("default_line_id");pending.add(fallback);
  JSONArray bindings=scenario.optJSONArray("bindings");
  for(int index=0;bindings!=null&&index<bindings.length();index++){JSONObject binding=bindings.optJSONObject(index);if(binding!=null&&activeRules.contains(binding.optString("rule_set_id")))pending.add(binding.optString("line_id"));}
  HashSet<String> reached=new HashSet<>();
  while(!pending.isEmpty()){
   String id=pending.removeFirst();JSONObject line=lines.get(id);
   if(line==null||!line.optBoolean("enabled")||!reached.add(id))continue;
   JSONArray members=line.optJSONArray("group_members");
   for(int index=0;members!=null&&index<members.length();index++)pending.add(members.optString(index));
  }
  JSONArray accounts=result.getJSONArray("accounts");
  if(reached.contains(fallback)&&enabledVpn(lines.get(fallback)))add(result,accounts,lines.get(fallback));
  for(JSONObject line:lines.values())if(reached.contains(line.optString("id"))&&enabledVpn(line)&&!line.optString("id").equals(fallback))add(result,accounts,line);
  return result;
 }
 private static void add(JSONObject result,JSONArray accounts,JSONObject line)throws JSONException{
  accounts.put(view(line));String id=line.optString("id");
  if(result.optString("preferred").isEmpty())result.put("preferred",id);
  if(result.optString("required").isEmpty()&&!complete(line))result.put("required",id);
 }

 /** Stores sign-in details on one existing VPN line. */
 static String update(String profile,String lineID,String server,String username,String password)throws Exception{
  String host=server.trim(),user=username.trim();
  if(host.isEmpty()||user.isEmpty()||password.isEmpty())throw new IOException("Incomplete VPN account");
  JSONObject root=new JSONObject(profile);JSONObject line=vpnLine(root,lineID);
  line.put("vpn_server",host).put("vpn_username",user).put("vpn_password",password);
  return root.toString();
 }

 /** Removes the saved user name and password of a VPN line. */
 static String forget(String profile,String lineID)throws Exception{
  JSONObject root=new JSONObject(profile);JSONObject line=vpnLine(root,lineID);
  if(line.optString("vpn_username").isEmpty()&&line.optString("vpn_password").isEmpty())throw new IOException("No saved account");
  line.remove("vpn_username");line.remove("vpn_password");
  return root.toString();
 }

 private static JSONObject vpnLine(JSONObject root,String lineID)throws IOException{
  JSONArray lines=root.optJSONArray("lines");JSONObject found=null;
  for(int index=0;lineID!=null&&!lineID.isEmpty()&&lines!=null&&index<lines.length();index++){
   JSONObject line=lines.optJSONObject(index);if(line==null||!lineID.equals(line.optString("id")))continue;
   if(found!=null||!"vpn".equals(line.optString("type")))throw new IOException("Invalid account");
   found=line;
  }
  if(found==null)throw new IOException("Invalid account");
  return found;
 }
}
