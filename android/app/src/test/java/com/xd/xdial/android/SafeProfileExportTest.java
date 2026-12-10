package com.xd.xdial.android;

import java.io.IOException;
import org.json.JSONArray;
import org.json.JSONObject;

public final class SafeProfileExportTest {
 public static void main(String[] args)throws Exception{
  JSONObject line=new JSONObject().put("id","direct").put("vpn_password","private");
  JSONObject runtime=new JSONObject().put("lines",new JSONArray().put(line));
  String control=SafeProfileExport.prepareProfile(runtime.toString()).toString();
  if(control.contains("private"))throw new AssertionError("credential survived preparation");
  JSONObject regions=new JSONObject();
  runtime.put("region_scenarios",regions);
  for(String region:new String[]{"CN","JP","*"}){
   regions.put(region,"office");
   if(!control.equals(SafeProfileExport.prepareProfile(runtime.toString()).toString()))
    throw new AssertionError("region mapping changed export: "+region);
  }
  runtime.getJSONArray("lines").getJSONObject(0).put("region_scenarios",regions);
  try{
   SafeProfileExport.prepareProfile(runtime.toString());
   throw new AssertionError("invalid nested field names accepted");
  }catch(IOException expected){}
 }
}
