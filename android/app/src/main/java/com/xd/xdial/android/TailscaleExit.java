package com.xd.xdial.android;

import java.io.IOException;
import java.net.InetAddress;
import org.json.JSONArray;
import org.json.JSONObject;

/** Saves a discovered Tailscale exit on an existing line, as iOS does in
 * AppState.updateTailscaleExitSelection. Only an online exit currently
 * advertised by the core's LocalAPI status is accepted; nothing else in the
 * profile changes. The library validates the result again when it is stored. */
final class TailscaleExit {
 private TailscaleExit(){}

 static String save(String profile,String lineID,String statusJSON,String nodeID)throws Exception{
  JSONObject status=new JSONObject(statusJSON);
  if(!"Running".equals(status.optString("backend_state")))throw new IOException("Tailscale is not signed in");
  String ip="";JSONArray nodes=status.optJSONArray("exit_nodes");
  for(int index=0;nodes!=null&&index<nodes.length();index++){
   JSONObject node=nodes.optJSONObject(index);
   if(node!=null&&nodeID!=null&&nodeID.equals(node.optString("id"))&&node.optBoolean("online")){ip=node.optString("ip");break;}
  }
  if(!literalAddress(ip))throw new IOException("Exit node unavailable");
  JSONObject root=new JSONObject(profile);JSONArray lines=root.optJSONArray("lines");
  for(int index=0;lines!=null&&index<lines.length();index++){
   JSONObject line=lines.optJSONObject(index);
   if(line!=null&&lineID.equals(line.optString("id"))&&"tailscale".equals(line.optString("type"))){
    line.put("tailscale_exit_node",ip);return root.toString();
   }
  }
  throw new IOException("Tailscale line unavailable");
 }

 /** A numeric, specified IPv4 or IPv6 address. Checked before parsing so no name is resolved. */
 static boolean literalAddress(String value){
  if(value==null||value.isEmpty()||!value.matches("[0-9A-Fa-f.:]+")||(!value.contains(":")&&!value.matches("(\\d{1,3}\\.){3}\\d{1,3}")))return false;
  try{InetAddress address=InetAddress.getByName(value);return !address.isAnyLocalAddress();}
  catch(Exception invalid){return false;}
 }
}
