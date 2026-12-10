package com.xd.xdial.android;

import android.content.Context;
import android.os.SystemClock;
import libbox.Libbox;
import libbox.ScenarioController;
import org.json.JSONObject;

/** Process-scoped host adapter. Business decisions belong to the Go controller;
 * storage and the actual tunnel transaction remain Android responsibilities. */
final class MobileSelection {
 private static MobileSelection instance;
 private final Context context;
 private final ScenarioController controller;
 private final String fullProfile,scenariosJSON,regionsJSON;
 private long modeRevision;
 private boolean wifiRules;
 boolean hasWifiRules(){return wifiRules;}
 private MobileSelection(Context context) throws Exception {
  this.context=context.getApplicationContext();
  fullProfile=new ProfileStore(context).load();
  String profile=fullProfile;
  org.json.JSONArray scenarios=new JSONObject(profile).getJSONArray("scenarios");
  for(int index=0;index<scenarios.length();index++){
   org.json.JSONArray names=scenarios.getJSONObject(index).optJSONArray("match_ssids");
   for(int pos=0;names!=null&&pos<names.length();pos++)if(!names.optString(pos).trim().isEmpty())wifiRules=true;
  }
  JSONObject regions=new JSONObject(profile).optJSONObject("region_scenarios");
  scenariosJSON=scenarios.toString();regionsJSON=regions==null?"{}":regions.toString();
  controller=Libbox.newScenarioController(profile,regionsJSON,
    new JSONObject(profile).optBoolean("mobile_automatic",context.getSharedPreferences("selection",0).getBoolean("automatic",true)));
 }
 static synchronized MobileSelection get(Context context) throws Exception {
  if(instance==null) instance=new MobileSelection(context); return instance;
 }
 static synchronized void invalidate() {instance=null;}
 // Admission takes ProfileStore.class; keep controller replacement serialized
 // with get(), so a newly admitted connection cannot borrow the old editor view.
 static synchronized void saveScenarioDraft(Context context,String expected,String draft)throws Exception{new ProfileStore(context).saveScenarioDraft(expected,draft);instance=null;}
 static synchronized void saveIdleScenario(Context context,String draft)throws Exception {
  new ProfileStore(context).saveIdleScenario(draft);instance=null;
 }
 synchronized JSONObject snapshot() throws Exception {return new JSONObject(controller.snapshot());}
 synchronized void connected(boolean value) throws Exception {controller.setConnected(value);}
 synchronized void automatic(boolean enabled) throws Exception {
  boolean previous=snapshot().getBoolean("automatic");
  JSONObject pending=snapshot().optJSONObject("pending");
  if(!enabled&&pending!=null&&pending.optBoolean("automatic"))controller.abort(pending.getLong("token"));
  controller.setAutomatic(enabled);modeRevision++;
  try {
   JSONObject saved=new JSONObject(new ProfileStore(context).load());saved.put("mobile_automatic",enabled);
   new ProfileStore(context).saveSelection(saved.toString());
  } catch(Exception failure) {controller.setAutomatic(previous);throw failure;}
 }
 synchronized void select(String id) throws Exception {
  // The service owns connected proposals and their dataplane commit.
  if(TunnelService.active) throw new IllegalStateException("connected");
  JSONObject result=new JSONObject(controller.selectScenario(id));
  if(result.optJSONObject("pending")==null)automatic(result.getBoolean("automatic"));
  else persistProposal(result);
 }
 synchronized long proposeConnected(String id) throws Exception {
  JSONObject result=new JSONObject(controller.selectScenario(id));
  JSONObject pending=result.optJSONObject("pending");
  if(pending==null){automatic(result.getBoolean("automatic"));return 0;}
  // Manual intent disables auto even when candidate preparation later fails.
  try {
   JSONObject old=new JSONObject(new ProfileStore(context).load());
   old.put("mobile_automatic",result.getBoolean("automatic"));
   new ProfileStore(context).saveSelection(old.toString());
  } catch(Exception failure){controller.abort(pending.getLong("token"));throw failure;}
  return pending.getLong("token");
 }
 synchronized String candidate(long token) throws Exception {return storageCandidate(token);}
 private String storageCandidate(long token) throws Exception {
  JSONObject proposal=new JSONObject(controller.profileForProposal(token));String id=proposal.getString("active_scenario_id");
  return new JSONObject(fullProfile).put("active_scenario_id",id).put("mobile_automatic",snapshot().getBoolean("automatic")).toString();
 }
 synchronized void commitConnected(long token,libbox.Libbox_ runtime) throws Exception {
  ProfileStore store=new ProfileStore(context);String before=store.load();
  String target=storageCandidate(token); // Verify the still-current proposal before storage.
  store.saveSelection(target); // Atomic encrypted write must succeed before adoption.
  try {runtime.commitPreparedSwitch();}
  catch(Exception failure){
   try{store.saveSelection(before);}catch(Exception rollback){throw new SelectionRollbackException(rollback);}
   throw failure;
  }
  controller.commit(token,SystemClock.elapsedRealtime());
 }
 synchronized void commitReconnect(long token) throws Exception {
  new ProfileStore(context).saveSelection(storageCandidate(token));controller.commit(token,SystemClock.elapsedRealtime());
 }
 synchronized void abortConnected(long token) throws Exception {controller.abort(token);}
 static final class SelectionRollbackException extends Exception {
  SelectionRollbackException(Exception cause){super(cause);}
 }
 synchronized long modeRevision(){return modeRevision;}
 /** The observed Wi-Fi name; "" when unknown. Wi-Fi and country priority are
  * decided by the Go controller. */
 synchronized String surveyKey(String ssid){return ssid==null?"":ssid.trim();}
 synchronized long proposeSurvey(long ticket,String key,String country)throws Exception {
  JSONObject result=new JSONObject(controller.completeSurvey(ticket,key,country,SystemClock.elapsedRealtime()));
  JSONObject pending=result.optJSONObject("pending");return pending==null||!pending.optBoolean("automatic")?0:pending.getLong("token");
 }
 /** Why automatic mode keeps the selected scenario: "wifi", "region:XX" or
  * "unknown"; "" when automatic is off. Uses the core's stateless picker. */
 synchronized String observation(String key,String country){
  try{
   JSONObject state=snapshot();if(!state.getBoolean("automatic"))return "";
   JSONObject pick=new JSONObject("{\"pick\":"+Libbox.pickScenario(scenariosJSON,regionsJSON,key,country)+"}").optJSONObject("pick");
   if(pick==null||!pick.optString("scenario_id").equals(state.optString("selected")))return "unknown";
   return "country".equals(pick.optString("reason"))?"region:"+country.toUpperCase(java.util.Locale.ROOT):pick.optString("reason");
  }catch(Exception unavailable){return "unknown";}
 }
 synchronized long beginSurvey() {return controller.beginSurvey();}
 synchronized boolean needsCountry(String key) {return controller.needsCountrySurvey(key);}
 synchronized void observeBeforeConnect(long ticket,String key,String country) throws Exception {
  persistProposal(new JSONObject(controller.completeSurvey(ticket,key,country,SystemClock.elapsedRealtime())));
 }
 private void persistProposal(JSONObject result) throws Exception {
  JSONObject pending=result.optJSONObject("pending");if(pending==null)return;
  long token=pending.getLong("token");
  try {
   new ProfileStore(context).saveSelection(storageCandidate(token));
   controller.commit(token,SystemClock.elapsedRealtime());

  } catch(Exception e) {controller.abort(token);throw e;}
 }
}
