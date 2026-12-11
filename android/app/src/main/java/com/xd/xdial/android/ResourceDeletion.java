package com.xd.xdial.android;

import android.widget.Toast;
import java.util.HashSet;
import java.util.concurrent.Executor;
import java.util.concurrent.Executors;
import libbox.Libbox;
import org.json.*;

final class ResourceDeletion {
 private static final Executor IO=Executors.newSingleThreadExecutor();
 private static final String[] KEYS={"lines","rule_sets","scenarios"};
 private static final class Blocked extends Exception {
  final String english;
  Blocked(String chinese,String english){super(chinese);this.english=english;}
 }
 private static void idle()throws Blocked{
  if(TunnelService.active||TunnelService.settingUp)throw new Blocked("请先断开连接并结束账号设置。","Disconnect and finish account setup first.");
 }
 static void delete(LinesRulesActivity host,int section,String id){
  if(host.isFinishing()||host.isDestroyed()||section<0||section>=KEYS.length||id==null||id.isEmpty())return;
  IO.execute(()->remove(host,section,id));
 }
 private static void message(LinesRulesActivity host,String text){Toast.makeText(host,text,Toast.LENGTH_LONG).show();}
 private static void remove(LinesRulesActivity host,int section,String id){
  String outcome;
  try{idle();ProfileStore store=new ProfileStore(host);String snapshot=store.librarySnapshot(),original=store.load();
   JSONObject draft=new JSONObject(original),library=new JSONObject(snapshot);
   JSONArray entries=draft.getJSONArray(KEYS[section]);int index=unique(entries,id);JSONObject entry=entries.getJSONObject(index);
   switch(section){
    case 0:
     if(id.equals("direct")||entry.getString("type").equals("direct"))throw new Blocked("直连线路不可删除。","The direct line cannot be deleted.");
     checkLine(draft,library,id);break;
    case 1:
     if(builtInRule(id))throw new Blocked("内建连接验收规则不可删除。","Built-in connectivity rules cannot be deleted.");
     if(ruleInUse(draft,entry)){throw new Blocked("请先解除场景对该规则的引用。","Remove scenario references to this rule first.");}break;
    case 2:
     if(id.equals(draft.optString("active_scenario_id")))throw new Blocked("请先切换到其他场景。","Select another scenario first.");
     try{draft=new JSONObject(Libbox.editScenario(draft.toString(),new JSONObject().put("action","delete").put("id",id).toString()));}
     catch(Exception invalid){throw new Blocked("请保留至少一个场景，并先解除该场景的自动条件。","Keep at least one scenario and clear its automatic conditions before deleting.");}break;
    default:throw new JSONException("Unknown section");
   }
   if(section!=2)entries.remove(index);
   store.saveIdleResource(original,draft.toString());outcome=host.t("已删除。","Deleted.");
  }catch(Blocked reason){outcome=host.t(reason.getMessage(),reason.english);}catch(Exception failure){outcome=host.t("未删除。请刷新列表，确认配置未变更后重试。","Not deleted. Refresh and verify the configuration before retrying.");}
  String result=outcome;host.runOnUiThread(()->{if(!host.isDestroyed()&&!host.isFinishing()){host.reload();message(host,result);}});
 }
 private static int unique(JSONArray entries,String id)throws JSONException{
  int found=-1;for(int pos=0;pos<entries.length();pos++)if(id.equals(entries.getJSONObject(pos).getString("id"))){if(found>=0){throw new JSONException("Duplicate ID");}found=pos;}
  if(found<0){throw new JSONException("Missing ID");}return found;
 }
 static boolean builtInRule(String id){return "xdial-connectivity-direct".equals(id)||"xdial-connectivity-anyconnect".equals(id);}
 static boolean ruleInUse(JSONObject profile,JSONObject rule)throws JSONException{
  HashSet<String> ids=new HashSet<>();ruleIds(rule,ids);try{checkScenes(profile,ids);return false;}catch(Blocked used){return true;}
 }
 private static void ruleIds(JSONObject rule,HashSet<String> ids)throws JSONException{
  ids.add(rule.getString("id"));JSONArray children=rule.optJSONArray("conditions");for(int pos=0;children!=null&&pos<children.length();pos++)ruleIds(children.getJSONObject(pos),ids);
 }
 private static boolean intersects(JSONArray values,HashSet<String> ids)throws JSONException{
  for(int pos=0;values!=null&&pos<values.length();pos++){if(ids.contains(values.getString(pos)))return true;}return false;
 }
 private static void checkScenes(JSONObject draft,HashSet<String> rules)throws JSONException,Blocked{
  JSONArray scenes=draft.getJSONArray("scenarios");for(int pos=0;pos<scenes.length();pos++){
   JSONObject scene=scenes.getJSONObject(pos);boolean used=intersects(scene.optJSONArray("match_order"),rules);
   JSONArray bindings=scene.optJSONArray("bindings");for(int slot=0;!used&&bindings!=null&&slot<bindings.length();slot++){
    JSONObject binding=bindings.getJSONObject(slot);used=rules.contains(binding.optString("rule_set_id"))||intersects(binding.optJSONArray("condition_ids"),rules);
   }
   if(used)throw new Blocked("请先解除场景对该资源的引用。","Remove scenario references to this resource first.");
  }
 }
 static boolean fetchReference(JSONArray rules,String id)throws JSONException{
  for(int pos=0;rules!=null&&pos<rules.length();pos++){JSONObject rule=rules.getJSONObject(pos);if(id.equals(rule.optString("fetch_line_id"))||fetchReference(rule.optJSONArray("conditions"),id))return true;}return false;
 }
 private static void checkLine(JSONObject draft,JSONObject library,String id)throws Exception{
  if(LineEditor.referenced(draft,library,id)||fetchReference(draft.optJSONArray("rule_sets"),id))throw new Blocked("请先解除场景、线路组或下载任务对该线路的引用。","Remove this line from scenarios, groups, and downloads first.");
 }
}
