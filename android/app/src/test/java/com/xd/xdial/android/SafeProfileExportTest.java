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
  // Names the app writes itself (scenario templates, cloud host lines) export.
  for(String name:new String[]{"连接验收 · Direct","连接验收 · 非 Direct 出口","云主机 · 203.0.113.5","My Server · vps.example.com","办公室（上海）"})
   SafeProfileExport.checkText(new JSONObject().put("name",name),false);
  // Address- or credential-shaped text stays out of the export.
  for(String text:new String[]{"https://example.com","user@example.com","user:secret","10.0.0.0/8"}){
   try{
    SafeProfileExport.checkText(new JSONObject().put("name",text),false);
    throw new AssertionError("accepted: "+text);
   }catch(IOException expected){}
  }
  SafeProfileExport.checkText(new JSONObject().put("cidrs",new JSONArray().put("10.0.0.0/8")),false);
  // Only empty URL fields may be exported.
  SafeProfileExport.checkText(new JSONObject().put("url","").put("group_url",""),false);
  for(Object url:new Object[]{"remote",0}){
   try{
    SafeProfileExport.checkText(new JSONObject().put("url",url),false);
    throw new AssertionError("url accepted: "+url);
   }catch(IOException expected){}
  }
 }
}
