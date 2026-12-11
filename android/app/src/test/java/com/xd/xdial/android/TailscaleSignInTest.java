package com.xd.xdial.android;

import org.json.JSONArray;
import org.json.JSONObject;

public final class TailscaleSignInTest {
 private static void check(boolean condition,String event){if(!condition)throw new AssertionError(event);}
 public static void main(String[] args)throws Exception{
  check(TailscaleSignIn.running("{\"backend_state\":\"Running\"}"),"running status");
  for(String other:new String[]{null,"","{}","{\"backend_state\":\"NeedsLogin\"}","{\"backend_state\":\"Starting\"}","not json"})
   check(!TailscaleSignIn.running(other),"not signed in: "+other);

  // A signed-in Tailscale line is a usable proxy for templates even though
  // the stored profile never carries tailscale_authenticated.
  JSONArray lines=new JSONArray()
   .put(new JSONObject().put("id","direct").put("name","Direct").put("type","direct").put("enabled",true))
   .put(new JSONObject().put("id","office").put("name","Office").put("type","vpn").put("enabled",true)
    .put("vpn_server","vpn.example").put("vpn_username","user").put("vpn_password","secret"))
   .put(new JSONObject().put("id","mesh").put("name","Mesh").put("type","tailscale").put("enabled",true));
  String draft=new JSONObject().put("lines",lines).put("rule_sets",new JSONArray()).put("scenarios",new JSONArray()).toString();
  check(new ScenarioTemplates(draft,line->false,"mesh"::equals).available(ScenarioTemplates.Kind.DOMESTIC_SS),"signed-in Tailscale line offered");
  check(!new ScenarioTemplates(draft,line->false,id->false).available(ScenarioTemplates.Kind.DOMESTIC_SS),"signed-out Tailscale line withheld");
 }
}
