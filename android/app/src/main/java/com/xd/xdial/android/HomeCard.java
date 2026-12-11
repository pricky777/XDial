package com.xd.xdial.android;

import android.content.Context;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.widget.*;
import org.json.*;
import java.util.*;

final class HomeCard {
 static JSONObject byId(JSONArray items,String id){if(items!=null){for(int index=0;index<items.length();index++){JSONObject item=items.optJSONObject(index);if(item!=null&&id.equals(item.optString("id"))){return item;}}}return new JSONObject();}
 private static final class Target {
  final String key,name;
  final boolean direct;
  final List<String> rules=new ArrayList<>();
  Target(String key,String name,boolean direct){this.key=key;this.name=name;this.direct=direct;}
 }
 private static Target target(JSONObject route,String prefix,JSONObject profile){
  String id=route.optString(prefix+"line_id");
  JSONObject line=byId(profile.optJSONArray("lines"),id);
  if(id.isEmpty()||!line.has("id"))return null;
  String name=line.optString("name").trim();
  return new Target("line:"+id,name.isEmpty()?id:name,"direct".equals(line.optString("type")));
 }
 private static boolean connectivityTest(JSONObject binding){
  String id=binding.optString("rule_set_id");
  return "xdial-connectivity-direct".equals(id)||"xdial-connectivity-anyconnect".equals(id);
 }
 static String summary(Context ctx,JSONObject scene,JSONObject profile){
  Target fallback=target(scene,"default_",profile);
  Map<String,Target> groups=new LinkedHashMap<>();
  JSONArray bindings=scene.optJSONArray("bindings"),rules=profile.optJSONArray("rule_sets");
  if(bindings!=null)for(int index=0;index<bindings.length();index++){
   JSONObject binding=bindings.optJSONObject(index);
   if(binding==null||connectivityTest(binding))continue;
   JSONObject rule=byId(rules,binding.optString("rule_set_id"));
   String name=rule.optString("name").trim();
   if(name.isEmpty()||!rule.optBoolean("enabled",true))continue;
   Target bound=target(binding,"",profile);
   if(bound==null||(fallback!=null&&fallback.key.equals(bound.key)))continue;
   groups.computeIfAbsent(bound.key,key->bound).rules.add(name);
  }
  if(groups.isEmpty()){
   if(fallback==null)return ctx.getString(R.string.hh_no_exit);
   return fallback.direct?ctx.getString(R.string.hh_all_direct):ctx.getString(R.string.hh_all_via,fallback.name);
  }
  List<String> parts=new ArrayList<>();
  boolean chinese="zh".equals(ctx.getResources().getConfiguration().getLocales().get(0).getLanguage());
  for(Target group:groups.values()){
   int count=group.rules.size();
   String list=String.join(ctx.getString(R.string.hh_list_sep),group.rules.subList(0,Math.min(3,count)));
   if(count>3)list=ctx.getString(R.string.hh_count,list,chinese?count:count-3);
   char ending=list.charAt(list.length()-1);
   if(chinese&&ending<128&&ending!=' ')list+=" ";
   parts.add(group.direct?ctx.getString(R.string.hh_direct,list):ctx.getString(R.string.hh_via,list,group.name));
  }
  if(fallback!=null)parts.add(fallback.direct?ctx.getString(R.string.hh_other_direct):ctx.getString(R.string.hh_other_via,fallback.name));
  return String.join(ctx.getString(R.string.hh_clause_sep),parts);
 }
 static String icon(String key){return "hongkong".equals(key)?"harbor":key;}
 static String icon(JSONObject scene,JSONObject profile){
  String key=icon(scene.optString("icon"));
  switch(key){case "office":case "regional":case "travel":case "harbor":case "home":return key;}
  Target fallback=target(scene,"default_",profile);
  if(fallback!=null&&!fallback.direct)return "regional";
  JSONArray bindings=scene.optJSONArray("bindings");
  if(bindings!=null)for(int index=0;index<bindings.length();index++){
   JSONObject binding=bindings.optJSONObject(index);
   if(binding==null||connectivityTest(binding))continue;
   Target bound=target(binding,"",profile);
   if(bound!=null&&!bound.direct)return "office";
  }
  return "wifi";
 }
 private static int scenarioDrawable(String key){
  switch(key==null?"":key){
   case "office":return R.drawable.home_office;
   case "regional":return R.drawable.home_regional;
   case "travel":return R.drawable.home_travel;
   case "harbor":return R.drawable.home_harbor;
   case "home":return R.drawable.home_house;
   default:return R.drawable.home_wifi;
  }
 }
 private static ImageView image(Context ctx,int resource,int tint){
  ImageView view=new ImageView(ctx);view.setImageResource(resource);view.setColorFilter(tint);view.setScaleType(ImageView.ScaleType.CENTER);view.setImportantForAccessibility(android.view.View.IMPORTANT_FOR_ACCESSIBILITY_NO);return view;
 }
 static int dp(Context ctx,int value){return Math.round(ctx.getResources().getDisplayMetrics().density*value);}
 static GradientDrawable shape(int color,int radius){GradientDrawable bg=new GradientDrawable();bg.setColor(color);bg.setCornerRadius(radius);return bg;}
 static void add(LinearLayout parent,String symbol,String title,String subtitle,boolean selected,boolean account,Runnable action){
  add(parent,symbol,title,subtitle,selected,account,false,action);
 }
 static void settingsAccount(LinearLayout parent,String title,String subtitle,Runnable action){
  add(parent,"",title,subtitle,false,true,true,action);
 }
 private static void add(LinearLayout parent,String symbol,String title,String subtitle,boolean selected,boolean account,boolean grouped,Runnable action){
  Context ctx=parent.getContext();int accent=ctx.getColor(R.color.home_card_accent),surface=ctx.getColor(R.color.home_card_surface);
  LinearLayout row=new LinearLayout(ctx);row.setGravity(Gravity.CENTER_VERTICAL);int inset=dp(ctx,16);row.setPadding(inset,inset,inset,inset);
  GradientDrawable bg=shape(surface,dp(ctx,22));if(selected)bg.setStroke(Math.round(dp(ctx,3)/2f),accent);
  row.setBackground(new android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf((accent&0xffffff)|0x1f000000),grouped?null:bg,grouped?shape(0xffffffff,0):null));if(!grouped)row.setElevation(dp(ctx,1));
  if(grouped)row.setPadding(inset,dp(ctx,10),inset,dp(ctx,10));
  LinearLayout.LayoutParams params=new LinearLayout.LayoutParams(-1,-2);if(!grouped){params.topMargin=dp(ctx,10);}parent.addView(row,params);
  int resource=account?(ctx.getString(R.string.hh_signed_out).equals(subtitle)?R.drawable.home_account_add:R.drawable.home_account):scenarioDrawable(symbol);
  ImageView badge=image(ctx,grouped?R.drawable.home_account:resource,selected?surface:accent);if(!account){badge.setBackground(shape(selected?accent:(accent&0xffffff)|0x1f000000,dp(ctx,13)));}int badgeSize=dp(ctx,grouped?30:44);row.addView(badge,badgeSize,badgeSize);
  LinearLayout copy=new LinearLayout(ctx);copy.setOrientation(LinearLayout.VERTICAL);copy.setImportantForAccessibility(android.view.View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);copy.setPaddingRelative(dp(ctx,14),0,dp(ctx,8),0);row.addView(copy,new LinearLayout.LayoutParams(0,-2,1));
  TextView name=new TextView(ctx);name.setIncludeFontPadding(false);name.setTextSize(17);name.setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));name.setTextColor(ctx.getColor(R.color.home_card_ink));name.setText(title);copy.addView(name);
  TextView detail=new TextView(ctx);detail.setIncludeFontPadding(false);detail.setTextSize(15);detail.setTextColor(ctx.getColor(R.color.home_card_secondary));detail.setText(subtitle);
  if(account){detail.setMaxLines(1);detail.setEllipsize(android.text.TextUtils.TruncateAt.END);}
  LinearLayout.LayoutParams detailParams=new LinearLayout.LayoutParams(-1,-2);detailParams.topMargin=dp(ctx,3);copy.addView(detail,detailParams);
  int markTint=selected?accent:ctx.getColor(account?R.color.home_card_tertiary:R.color.home_card_hairline);
  ImageView mark=image(ctx,account?R.drawable.home_chevron:selected?R.drawable.home_checked:R.drawable.home_circle,markTint);int markSize=dp(ctx,account?14:22);row.addView(mark,markSize,markSize);
  row.setFocusable(true);row.setSelected(selected);row.setContentDescription(ctx.getString(R.string.hh_card,title,subtitle));if(account||!selected)row.setOnClickListener(view->action.run());
 }
}
