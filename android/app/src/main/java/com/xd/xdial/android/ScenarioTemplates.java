package com.xd.xdial.android;

import java.util.ArrayDeque;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.function.Predicate;
import org.json.*;
import libbox.Libbox;

/** Scenario templates for the editor, matching the iOS/tvOS template choices.
 * The saved draft is validated again when the profile library stores it. */
final class ScenarioTemplates {
 enum Kind {
  OVERSEAS("海外","Overseas"), DOMESTIC("国内","Domestic"), DOMESTIC_SS("国内 + SS","Domestic + SS"), BLANK("空白场景","Blank Scenario");
  final String chinese,english;
  Kind(String chinese,String english){this.chinese=chinese;this.english=english;}
 }
 static final String DIRECT_TEST="xdial-connectivity-direct",OUTBOUND_TEST="xdial-connectivity-anyconnect";
 private final JSONObject profile;
 private final LinkedHashMap<String,JSONObject> lines=new LinkedHashMap<>();
 private String direct="",vpn="",proxy="";

 private final Predicate<String> tailscaleSignedIn;
 ScenarioTemplates(String draft,Predicate<String> tailscaleSignedIn)throws JSONException{this(draft,ScenarioTemplates::outboundUsable,tailscaleSignedIn);}

 /** Asks the core's existing connection planner whether this line can generate
  * an outbound, so protocol validation is not duplicated on Android. */
 static boolean outboundUsable(JSONObject line){
  try{
   JSONObject probe=new JSONObject().put("lines",new JSONArray().put(line))
    .put("scenarios",new JSONArray().put(new JSONObject().put("id","template-probe").put("default_line_id",line.optString("id"))))
    .put("active_scenario_id","template-probe");
   Libbox.generateConnectionPlan(probe.toString());return true;
  }catch(Exception unusable){return false;}
 }

 /** outboundUsable decides proxy lines (tests may substitute it). */
 ScenarioTemplates(String draft,Predicate<JSONObject> outboundUsable,Predicate<String> tailscaleSignedIn)throws JSONException{
  this.tailscaleSignedIn=tailscaleSignedIn;
  profile=new JSONObject(draft);JSONArray catalog=profile.optJSONArray("lines");
  for(int index=0;catalog!=null&&index<catalog.length();index++){
   JSONObject line=catalog.getJSONObject(index);lines.put(line.optString("id"),line);
  }
  for(JSONObject line:lines.values()){
   String id=line.optString("id");if(id.isEmpty()||!usable(line,outboundUsable))continue;
   switch(line.optString("type")){
    case "direct":if(direct.isEmpty()){direct=id;}break;
    case "vpn":if(vpn.isEmpty()){vpn=id;}break;
    default:if(proxy.isEmpty())proxy=id;
   }
  }
 }
 private boolean hasLeaf(JSONObject group){
  ArrayDeque<JSONObject> queue=new ArrayDeque<>();queue.add(group);HashSet<String> seen=new HashSet<>();
  while(!queue.isEmpty()){
   JSONObject item=queue.removeFirst();if(!seen.add(item.optString("id")))continue;
   String type=item.optString("type");if(!type.equals("selector")&&!type.equals("urltest"))return true;
   JSONArray members=item.optJSONArray("group_members");
   for(int index=0;members!=null&&index<members.length();index++){JSONObject child=lines.get(members.optString(index));if(child!=null)queue.add(child);}
  }
  return false;
 }
 private boolean usable(JSONObject line,Predicate<JSONObject> outboundUsable){
  if(!line.optBoolean("enabled")||line.optString("name").trim().isEmpty())return false;
  switch(line.optString("type")){
   case "direct":return true;
   case "vpn":return VpnAccounts.complete(line);
   case "tailscale":return tailscaleSignedIn.test(line.optString("id"));
   case "selector":case "urltest":return hasLeaf(line);
   default:return outboundUsable.test(line);
  }
 }
 boolean available(Kind kind){return !direct.isEmpty()&&(kind==Kind.BLANK||!vpn.isEmpty())&&(kind!=Kind.DOMESTIC_SS||!proxy.isEmpty());}

 private static JSONObject binding(String rule,String line)throws JSONException{return new JSONObject().put("rule_set_id",rule).put("line_id",line);}
 /** Adds a missing connectivity rule; an existing one is never rewritten, so
  * other scenarios that bind it keep their routing. */
 private static void ensureTest(JSONArray rules,String id,String name,String cidr)throws JSONException{
  for(int index=0;index<rules.length();index++)if(id.equals(rules.getJSONObject(index).optString("id")))return;
  rules.put(new JSONObject().put("id",id).put("name",name).put("enabled",true).put("type","manual").put("cidrs",new JSONArray().put(cidr)));
 }
 JSONObject create(Kind kind,String name)throws Exception{
  if(!available(kind))throw new IllegalStateException("Template unavailable");
  JSONObject next=new JSONObject(profile.toString());JSONArray rules=next.optJSONArray("rule_sets");
  if(rules==null){rules=new JSONArray();next.put("rule_sets",rules);}
  ensureTest(rules,DIRECT_TEST,"连接验收 · Direct","1.0.0.1/32");ensureTest(rules,OUTBOUND_TEST,"连接验收 · 非 Direct 出口","1.1.1.1/32");
  JSONObject create=new JSONObject().put("action","create").put("name",name).put("line_id",direct);
  next=new JSONObject(Libbox.editScenario(next.toString(),create.toString()));
  JSONArray scenes=next.getJSONArray("scenarios");scenes.getJSONObject(scenes.length()-1).put("bindings",bindings(kind,rules));return next;
 }
 JSONArray bindings(Kind kind,JSONArray rules)throws JSONException{
  JSONArray result=new JSONArray().put(binding(DIRECT_TEST,direct));if(kind==Kind.BLANK)return result;
  String remote="";JSONArray ordinary=new JSONArray();
  for(int index=0;index<rules.length();index++){
   JSONObject rule=rules.getJSONObject(index);String id=rule.optString("id");
   if(!rule.optBoolean("enabled")||id.equals(DIRECT_TEST)||id.equals(OUTBOUND_TEST))continue;
   if(rule.optString("type").equals("manual"))ordinary.put(binding(id,vpn));
   else if(remote.isEmpty()&&rule.optString("type").equals("url"))remote=id;
  }
  if(kind!=Kind.OVERSEAS&&!remote.isEmpty())ordinary.put(binding(remote,kind==Kind.DOMESTIC_SS?proxy:vpn));
  // The outbound acceptance rule follows the first ordinary exit that can carry it.
  for(int index=0;index<ordinary.length();index++){
   String target=ordinary.getJSONObject(index).getString("line_id");JSONObject line=lines.get(target);
   if(line!=null&&line.optString("type").equals("tailscale")&&line.optString("tailscale_exit_node").trim().isEmpty())continue;
   result.put(binding(OUTBOUND_TEST,target));break;
  }
  for(int index=0;index<ordinary.length();index++){result.put(ordinary.getJSONObject(index));}return result;
 }
}
