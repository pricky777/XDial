package com.xd.xdial.android;

import android.app.AlertDialog;
import android.text.InputType;
import android.view.View;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.widget.*;
import java.net.InetAddress;
import java.net.IDN;
import java.net.URI;
import java.util.UUID;
import org.json.*;

final class RuleEditor {
 private static final java.util.concurrent.Executor IO=java.util.concurrent.Executors.newSingleThreadExecutor();
 private static final String[] FORMATS={"auto","srs","json","text"};
 private final LinesRulesActivity host;
 private final JSONObject draft,original;
 private final String expected;
 private final String id;
 private final int index;
 private EditText name,domains,cidrs,url;
 private Switch enabled;
 private Spinner format;
 private android.app.Dialog editor;
 private boolean saving;

 static void open(LinesRulesActivity host,String id){
  if(id!=null){load(host,id,null);return;}
  String[] labels={host.t("URL 规则","URL rule"),host.t("手工规则","Manual rule")};
  PopupMenu menu=host.newAddMenu();
  for(int choice=0;choice<labels.length;choice++)menu.getMenu().add(0,choice,choice,labels[choice]);
  menu.setOnMenuItemClickListener(item->{load(host,null,item.getItemId()==0?"url":"manual");return true;});menu.show();
 }
 private static void load(LinesRulesActivity host,String id,String type){
  IO.execute(()->{
   try{RuleEditor session=new RuleEditor(host,id);if(type!=null){
    JSONObject rule=new JSONObject().put("id",session.id).put("type",type).put("enabled",true);
    if(type.equals("url"))rule.put("name",host.t("新 URL 规则","New URL Rule")).put("url","").put("format","auto");
    else rule.put("name",host.t("新手工规则","New Manual Rule")).put("domains",new JSONArray()).put("cidrs",new JSONArray());
    session.save(false,rule);return;
   }host.runOnUiThread(()->{
    if(alive(host))session.show();
   });}catch(Exception failure){host.runOnUiThread(()->{if(alive(host))notice(host,host.t("无法打开规则，请刷新后重试。","Could not open rule. Refresh and try again."));});}
  });
 }
 private static boolean alive(LinesRulesActivity host){return !host.isFinishing()&&!host.isDestroyed();}
 private RuleEditor(LinesRulesActivity host,String requested)throws Exception{
  this.host=host;
  expected=new ProfileStore(host).load();draft=new JSONObject(expected);
  JSONArray rules=draft.optJSONArray("rule_sets");
  id=requested==null?"rule-"+UUID.randomUUID():requested;
  int found=-1;
  for(int pos=0;rules!=null&&pos<rules.length();pos++)if(id.equals(rules.getJSONObject(pos).getString("id"))){
   if(found>=0||requested==null)throw new JSONException("Duplicate rule");
   found=pos;
  }
  if(requested!=null&&found<0)throw new JSONException("Missing rule");
  index=found;original=index<0?new JSONObject():rules.getJSONObject(index);
 }
 private static void secureShow(AlertDialog dialog){
  dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);dialog.show();
 }
 private static void notice(LinesRulesActivity host,String message){
  secureShow(new AlertDialog.Builder(host).setMessage(message).setPositiveButton(android.R.string.ok,null).create());
 }
 private void show(){
  if(id.equals("xdial-connectivity-direct")||id.equals("xdial-connectivity-anyconnect")){
   notice(host,host.t("内建连接验收规则不可修改。","Built-in connectivity rules are read-only."));return;
  }
  String type=original.optString("type");
  if(!type.equals("manual")&&!type.equals("url")){notice(host,host.t("此类型的规则只读。","This rule type is read-only."));return;}
  form(type.equals("manual"));
 }
 private int dp(int size){return Math.round(size*host.getResources().getDisplayMetrics().density);}
 private EditText field(LinearLayout group,String label,String value,int height){
  EditText input=new EditText(host);input.setHint(label);input.setContentDescription(label);
  input.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);input.setSaveEnabled(false);
  input.setSingleLine(height==48);input.setMinHeight(dp(height));input.setText(value);input.setBackgroundColor(0);
  input.setPaddingRelative(dp(16),dp(8),dp(16),dp(8));if(height>48){input.setTypeface(android.graphics.Typeface.MONOSPACE);input.setGravity(android.view.Gravity.TOP);}
  group.addView(input);return input;
 }
 private String lines(String key){
  JSONArray values=original.optJSONArray(key);StringBuilder result=new StringBuilder();
  for(int pos=0;values!=null&&pos<values.length();pos++){if(pos>0){result.append('\n');}result.append(values.optString(pos));}return result.toString();
 }
 private void form(boolean manual){
  int selected=formatIndex(original.optString("format"));
  if(!manual&&selected<0){notice(host,host.t("不支持此规则格式，仅可查看。","Unsupported rule format; editing is unavailable."));return;}
  editor=new android.app.Dialog(host){@Override public void onBackPressed(){leave();}};
  editor.requestWindowFeature(android.view.Window.FEATURE_NO_TITLE);editor.setCanceledOnTouchOutside(false);
  LinearLayout page=new LinearLayout(host);page.setOrientation(LinearLayout.VERTICAL);page.setFocusableInTouchMode(true);
  boolean dark=(host.getResources().getConfiguration().uiMode&android.content.res.Configuration.UI_MODE_NIGHT_MASK)==android.content.res.Configuration.UI_MODE_NIGHT_YES;
  page.setBackgroundColor(dark?0xff1c2629:0xffe9edef);page.setPadding(dp(16),0,dp(16),0);
  new SettingsForm(page,dark).navigation(host.t("编辑规则","Edit Rule"),host.t("规则","Rules"),this::leave);
  ScrollView scroll=new ScrollView(host);page.addView(scroll);LinearLayout body=new LinearLayout(host);body.setOrientation(LinearLayout.VERTICAL);scroll.addView(body);
  SettingsForm form=new SettingsForm(body,dark);LinearLayout basics=form.group(host.t("基本信息","Basics"));
  name=field(basics,host.t("名称","Name"),original.optString("name"),48);
  form.status(basics,host.t("类型","Type")).setText(manual?host.t("手工","Manual"):"URL");
  enabled=form.toggle(basics,host.t("启用","Enabled"));enabled.setChecked(original.optBoolean("enabled"));
  if(manual){String domainLabel=host.t("域名（每行一个）","Domains (one per line)"),cidrLabel=host.t("IP CIDR（每行一个）","IP CIDRs (one per line)");
   domains=field(form.group(domainLabel),domainLabel,lines("domains"),120);cidrs=field(form.group(cidrLabel),cidrLabel,lines("cidrs"),100);
  }else{
   LinearLayout remote=form.group(host.t("远程规则","Remote Rule"));url=field(remote,"URL","",48);
   url.setInputType(InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_PASSWORD|InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
   url.setImeOptions(url.getImeOptions()|EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING);
   if(!original.optString("url").isEmpty())url.setHint(host.t("留空保留已存地址","Leave blank to keep the saved URL"));
   LinearLayout row=new LinearLayout(host);row.setGravity(android.view.Gravity.CENTER_VERTICAL);remote.addView(row);TextView label=new TextView(host);label.setText(host.t("格式","Format"));label.setPaddingRelative(dp(16),0,0,0);row.addView(label,new LinearLayout.LayoutParams(0,-2,1));
   format=new Spinner(host);format.setId(View.generateViewId());label.setLabelFor(format.getId());row.addView(format);format.setMinimumHeight(dp(48));
   format.setAdapter(new ArrayAdapter<>(host,android.R.layout.simple_spinner_dropdown_item,new String[]{host.t("自动","Auto"),"sing-box .srs","sing-box .json",host.t("纯文本列表","Plain text list")}));format.setSelection(selected);
  }
  form.action(form.group(""),host.t("删除规则","Delete Rule"),()->secureShow(new AlertDialog.Builder(host)
   .setMessage(host.t("删除此规则？","Delete this rule?")).setNegativeButton(android.R.string.cancel,null)
   .setPositiveButton(host.t("删除","Delete"),(dialog,which)->commit(true)).create())).setTextColor(host.getColor(android.R.color.holo_red_dark));
  editor.setContentView(page);editor.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
  editor.getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE|WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_HIDDEN);
  editor.show();editor.getWindow().setLayout(-1,-1);
 }
 private void leave(){
  if(saving)return;
  boolean changed=!name.getText().toString().equals(original.optString("name"))||enabled.isChecked()!=original.optBoolean("enabled");
  changed|=domains==null?url.length()>0||format.getSelectedItemPosition()!=formatIndex(original.optString("format")):
   !domains.getText().toString().equals(lines("domains"))||!cidrs.getText().toString().equals(lines("cidrs"));
  if(changed){commit(false);}else editor.dismiss();
 }
 private static int formatIndex(String value){
  String normalized=value.toLowerCase(java.util.Locale.ROOT);
  if(normalized.isEmpty())return 0;
  if(normalized.equals("binary"))normalized="srs";
  if(normalized.equals("source"))normalized="json";
  return java.util.Arrays.asList(FORMATS).indexOf(normalized);
 }
 private static boolean validUrl(String value){
  try{URI parsed=new URI(value);int port=parsed.getPort();
   return ("https".equalsIgnoreCase(parsed.getScheme())||"http".equalsIgnoreCase(parsed.getScheme()))&&parsed.getHost()!=null&&
    parsed.getRawUserInfo()==null&&parsed.getRawFragment()==null&&!parsed.getRawAuthority().endsWith(":")&&port!=0&&port<=65535;
  }catch(java.net.URISyntaxException invalid){return false;}
 }
 private static boolean contains(JSONArray values,String id){
  for(int pos=0;values!=null&&pos<values.length();pos++){if(id.equals(values.optString(pos)))return true;}return false;
 }
 private boolean referenced()throws JSONException{
  JSONArray scenes=draft.optJSONArray("scenarios");
  for(int pos=0;scenes!=null&&pos<scenes.length();pos++){
   JSONObject scene=scenes.getJSONObject(pos);if(contains(scene.optJSONArray("match_order"),id))return true;
   JSONArray bindings=scene.optJSONArray("bindings");for(int slot=0;bindings!=null&&slot<bindings.length();slot++){
    JSONObject binding=bindings.getJSONObject(slot);if(id.equals(binding.optString("rule_set_id"))||contains(binding.optJSONArray("condition_ids"),id))return true;
   }
  }return false;
 }
 private static boolean validDomain(String value){
  try{String suffix=value.startsWith(".")?value.substring(1):value;
   String ascii=IDN.toASCII(suffix,IDN.USE_STD3_ASCII_RULES);return !ascii.isEmpty()&&ascii.length()<=253&&!ascii.startsWith(".")&&!ascii.endsWith(".");
  }catch(IllegalArgumentException invalid){return false;}
 }
 private static boolean validCidr(String value){
  String[] parts=value.split("/",-1);if(parts.length!=2||!parts[1].matches("[0-9]{1,3}"))return false;
  String address=parts[0];int bits=Integer.parseInt(parts[1]);
  if(address.contains(":")){
   if(bits>128||!address.matches("[A-Fa-f0-9:.]+"))return false;
   try{InetAddress.getByName(address);return true;}catch(Exception invalid){return false;}
  }
  String[] octets=address.split("\\.",-1);if(bits>32||octets.length!=4)return false;
  for(String octet:octets){if(!octet.matches("0|[1-9][0-9]{0,2}")||Integer.parseInt(octet)>255)return false;}return true;
 }
 private JSONArray values(EditText field,boolean domain){
  JSONArray result=new JSONArray();for(String raw:field.getText().toString().split("\n")){
   String value=raw.trim();if(value.isEmpty())continue;
   if(!(domain?validDomain(value):validCidr(value))){field.setError(domain?host.t("域名无效","Invalid domain"):host.t("CIDR 无效","Invalid CIDR"));field.requestFocus();return null;}
   result.put(value);
  }return result;
 }
 private void commit(boolean delete){
  if(saving)return;
  try{
   if(index>=0&&(delete||(original.optBoolean("enabled")&&!enabled.isChecked()))&&referenced()){
    notice(host,host.t("请先解除场景对该规则的引用。","Remove scenario references to this rule first."));return;
   }
   JSONObject rule=new JSONObject();
   if(!delete){
    String title=name.getText().toString().trim();if(title.isEmpty()){name.setError(host.t("请输入名称","Enter a name"));name.requestFocus();return;}
    rule.put("id",id).put("name",title).put("enabled",enabled.isChecked());
    if(domains!=null){
     JSONArray domainList=values(domains,true);if(domainList==null){return;}JSONArray ranges=values(cidrs,false);if(ranges==null)return;
     rule.put("type","manual").put("domains",domainList).put("cidrs",ranges);
    }else{
     String remote=url.getText().toString().trim();if(remote.isEmpty())remote=original.optString("url");
     if(!remote.isEmpty()&&!validUrl(remote)){
      url.setError(host.t("请输入有效的 HTTP(S) 地址","Enter a valid HTTP(S) URL"));url.requestFocus();return;}
     rule.put("type","url").put("url",remote);
     if(index<0||format.getSelectedItemPosition()!=formatIndex(original.optString("format")))rule.put("format",FORMATS[format.getSelectedItemPosition()]);
    }
   }
   saving=true;editor.getWindow().addFlags(WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE);IO.execute(()->save(delete,rule));
  }catch(Exception failure){notice(host,host.t("未保存。请断开连接并重新打开规则后重试。","Not saved. Disconnect and reopen the rule before retrying."));return;}
 }
 private void save(boolean delete,JSONObject changes){
  try{
   JSONObject next=new JSONObject(draft.toString());JSONArray rules=next.optJSONArray("rule_sets");
   if(rules==null){rules=new JSONArray();next.put("rule_sets",rules);}
   if(delete){rules.remove(index);}else if(index<0){rules.put(changes);}else{
    JSONObject rule=rules.getJSONObject(index);
    for(java.util.Iterator<String> keys=changes.keys();keys.hasNext();){String key=keys.next();rule.put(key,changes.get(key));}
   }
   new ProfileStore(host).saveIdleResource(expected,next.toString());
  }catch(Exception failure){host.runOnUiThread(()->{if(!alive(host)){return;}saving=false;if(editor!=null){editor.getWindow().clearFlags(WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE);}notice(host,host.t("未保存。请断开连接并重新打开规则后重试。","Not saved. Disconnect and reopen the rule before retrying."));});return;}
  host.runOnUiThread(()->{if(alive(host)){if(editor!=null){editor.dismiss();}host.reload();}});
 }
}
