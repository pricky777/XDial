package com.xd.xdial.android;

import android.app.AlertDialog;
import android.app.Dialog;
import android.text.InputType;
import android.view.View;
import android.view.WindowManager;
import android.widget.*;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;
import org.json.JSONArray;
import org.json.JSONObject;

final class LineEditor {
 private static final String[] TYPES={"vpn","trojan","shadowsocks","vmess","anytls","tailscale"};
 private final LinesRulesActivity host;
 private final JSONObject draft,line;
 private final String expected;
 private final int index;
 private LinearLayout fields; private SettingsForm form; private Button save; private boolean dirty;
 private final Map<String,EditText> inputs=new LinkedHashMap<>();
 private final Map<String,Switch> options=new LinkedHashMap<>();
 private Switch enabled;
 static void open(LinesRulesActivity host,String id){
  if(TunnelService.active){notice(host,"请先断开连接。","Disconnect before editing.");return;}
  try{
   String expected=new ProfileStore(host).load();JSONObject draft=new JSONObject(expected);JSONArray lines=draft.getJSONArray("lines");
   if(id==null||id.isEmpty()){
    String[] types={"vpn","trojan","shadowsocks","vmess","tailscale"};PopupMenu menu=host.newAddMenu();
    for(int item=0;item<types.length;item++)menu.getMenu().add(0,item,item,typeName(types[item]));
    menu.getMenu().add(1,types.length,types.length,host.t("我的云主机…","My Server…")).setIcon(R.drawable.cloud_host);
    if(android.os.Build.VERSION.SDK_INT>=28)menu.getMenu().setGroupDividerEnabled(true);
    menu.setOnMenuItemClickListener(item->{try{
     if(TunnelService.active||TunnelService.settingUp){failed(host);return true;}
     if(item.getGroupId()==1){host.startActivity(new android.content.Intent(host,CloudHostActivity.class));return true;}
     String type=types[item.getItemId()];ProfileStore store=new ProfileStore(host);String before=store.load();JSONObject current=new JSONObject(before);JSONArray entries=current.getJSONArray("lines");
     JSONObject created=new JSONObject().put("id",UUID.randomUUID().toString()).put("type",type).put("name",typeName(type)).put("enabled",false);
     if(type.equals("trojan")||type.equals("vmess"))created.put(type+"_port",443);
     if(type.equals("shadowsocks"))created.put("ss_port",8388).put("ss_method","aes-256-gcm");
     if(type.equals("vmess"))created.put("vmess_alt_id",0);
     entries.put(created);store.saveIdleResource(before,current.toString());host.reload();open(host,created.getString("id"));
    }catch(Exception error){failed(host);}return true;});menu.show();return;
   }
   for(int pos=0;pos<lines.length();pos++){
    JSONObject line=lines.getJSONObject(pos);if(!id.equals(line.getString("id")))continue;
    if("direct".equals(id)||"direct".equals(line.getString("type"))){notice(host,"内置直连不可编辑。","The built-in direct line cannot be edited.");return;}
    new LineEditor(host,expected,draft,line,pos).show();return;
   }
   failed(host);
  }catch(Exception error){failed(host);}
 }
 private LineEditor(LinesRulesActivity host,String expected,JSONObject draft,JSONObject line,int index){
  this.expected=expected;this.host=host;this.draft=draft;this.line=line;this.index=index;
 }
 private static String typeName(String type){switch(type){case "vpn":return "AnyConnect";case "trojan":return "Trojan";case "ss":case "shadowsocks":return "Shadowsocks";case "anytls":return "AnyTLS";case "vmess":return "VMess";case "tailscale":return "Tailscale";default:return type;}}
 private int dp(int size){return Math.round(size*host.getResources().getDisplayMetrics().density);}
 private void changed(){dirty=true;save.setEnabled(true);save.setText(host.t("保存","Save"));}
 private static void notice(LinesRulesActivity host,String zh,String en){Toast.makeText(host,host.t(zh,en),Toast.LENGTH_LONG).show();}
 private static void failed(LinesRulesActivity host){notice(host,"未保存。请重新打开并检查配置与连接状态。","Nothing saved. Reopen the editor and check the configuration and connection state.");}
 private static boolean secret(String key){return key.endsWith("_password")||key.equals("vmess_uuid");}
 private void field(String key,String zh,String en){
  EditText value=new EditText(host);value.setSingleLine(true);
  value.setInputType(key.endsWith("_port")||key.equals("vmess_alt_id")?InputType.TYPE_CLASS_NUMBER:InputType.TYPE_CLASS_TEXT|(secret(key)?InputType.TYPE_TEXT_VARIATION_PASSWORD:InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS));
  value.setSaveEnabled(false);value.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);value.setId(View.generateViewId());value.setContentDescription(host.t(zh,en));value.setHint(host.t(zh,en));value.setBackgroundColor(0);value.setMinHeight(dp(46));value.setPadding(dp(16),0,dp(16),0);
  if(secret(key)){if(!line.optString(key).isEmpty())value.setHint(host.t("已保存；留空保留","Saved; leave blank to keep"));}else value.setText(line.optString(key));
  fields.addView(value);inputs.put(key,value);
  value.addTextChangedListener(new android.text.TextWatcher(){@Override public void beforeTextChanged(CharSequence text,int start,int count,int after){} @Override public void onTextChanged(CharSequence text,int start,int before,int count){changed();} @Override public void afterTextChanged(android.text.Editable text){}});
 }
 private void option(String key,String zh,String en){Switch box=form.toggle(fields,host.t(zh,en));box.setChecked(line.optBoolean(key));box.setOnCheckedChangeListener((button,on)->changed());options.put(key,box);}
 private void show(){
  boolean dark=(host.getResources().getConfiguration().uiMode&48)==32;
  Dialog dialog=new Dialog(host,dark?android.R.style.Theme_Material_NoActionBar:android.R.style.Theme_Material_Light_NoActionBar){@Override public void onBackPressed(){if(dirty){submit(this,false);}else dismiss();}};
  dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);dialog.getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE|WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_HIDDEN);
  LinearLayout root=new LinearLayout(host);root.setOrientation(1);root.setFitsSystemWindows(true);root.setBackgroundColor(dark?0xff192226:0xffe9edef);root.setFocusableInTouchMode(true);
  FrameLayout bar=new FrameLayout(host);root.addView(bar,-1,dp(52));TextView title=new TextView(host);title.setText(host.t("编辑线路","Edit Line"));title.setGravity(17);title.setTypeface(null,1);title.setTextSize(17);bar.addView(title,-1,-1);
  Button back=new Button(host,null,android.R.attr.borderlessButtonStyle);back.setText(host.t("‹ 线路与规则","‹ Lines & Rules"));back.setAllCaps(false);back.setTextColor(host.getColor(R.color.home_card_accent));bar.addView(back,new FrameLayout.LayoutParams(-2,-1,android.view.Gravity.START));back.setOnClickListener(v->dialog.onBackPressed());
  save=new Button(host,null,android.R.attr.borderlessButtonStyle);save.setAllCaps(false);save.setText(host.t("已保存","Saved"));save.setEnabled(false);bar.addView(save,new FrameLayout.LayoutParams(-2,-1,android.view.Gravity.END));save.setOnClickListener(v->submit(dialog,false));
  ScrollView scroll=new ScrollView(host);root.addView(scroll,-1,-1);LinearLayout content=new LinearLayout(host);content.setOrientation(1);content.setPadding(dp(16),0,dp(16),dp(24));scroll.addView(content);form=new SettingsForm(content,dark);
  fields=form.group(host.t("基本信息","Basics"));field("name","名称","Name");String type=line.optString("type"),prefix=type.equals("shadowsocks")?"ss":type;
  form.detail(fields,host.t("类型","Type"),typeName(type),R.drawable.settings_info,null);enabled=form.toggle(fields,host.t("启用","Enabled"));enabled.setChecked(line.optBoolean("enabled"));enabled.setOnCheckedChangeListener((button,on)->changed());fields=form.group(typeName(type));
  if(type.equals("tailscale")){field("tailscale_exit_node","出口节点（可选）","Exit node (optional)");option("tailscale_magic_dns","使用 MagicDNS","Use MagicDNS");
   form.action(fields,host.t("登录与出口节点","Sign-in and exit node"),()->{
    if(dirty){submit(dialog,false);if(dialog.isShowing())return;}else dialog.dismiss();
    host.tailscale(line.optString("id"),inputs.get("name").getText().toString());
   });
  }
  else if(type.equals("ss")||java.util.Arrays.asList(TYPES).contains(type)){
   field(prefix+"_server","服务器","Server");if(!type.equals("vpn"))field(prefix+"_port","端口","Port");
   if(type.equals("vpn")){field("vpn_username","用户名","Username");}if(prefix.equals("ss"))field("ss_method","加密方法","Cipher method");
   if(type.equals("vmess")){field("vmess_uuid","UUID","UUID");}else field(prefix+"_password","密码","Password");
   if(type.equals("trojan")||type.equals("anytls"))field(prefix+"_sni","SNI","SNI");
   if(type.equals("vmess"))field("vmess_alt_id","Alter ID","Alter ID");
   if(type.equals("vpn")||type.equals("trojan")||type.equals("anytls")){fields=form.group("");option("allow_insecure","允许不安全证书","Allow Insecure Certificates");form.foot(host.t("仅在服务器使用自签证书时开启。","Enable only if the server uses a self-signed certificate."));}
  }
  Button delete=form.action(form.group(""),host.t("删除线路","Delete Line"),()->new AlertDialog.Builder(host).setTitle(host.t("删除这条线路？","Delete this line?" )).setNegativeButton(android.R.string.cancel,null).setPositiveButton(host.t("删除","Delete"),(confirm,which)->submit(dialog,true)).show());delete.setTextColor(0xffcb3732);
  dialog.setContentView(root);dialog.show();
 }
 private JSONObject edited()throws Exception{
  JSONObject result=new JSONObject(line.toString()).put("enabled",enabled.isChecked());
  for(Map.Entry<String,Switch> entry:options.entrySet())result.put(entry.getKey(),entry.getValue().isChecked());
  for(Map.Entry<String,EditText> entry:inputs.entrySet()){
   String key=entry.getKey();EditText input=entry.getValue();String value=input.getText().toString();if(!secret(key))value=value.trim();
   if(secret(key)&&value.isEmpty()&&!line.optString(key).isEmpty())continue;
   if(value.isEmpty()){
    if((key.equals("name")||enabled.isChecked())&&!key.endsWith("_sni")&&!key.equals("vmess_alt_id")&&!key.equals("tailscale_exit_node")){input.setError(host.t("请填写此项","Required"));return null;}
    result.remove(key);continue;
   }
   if(key.equals("vmess_alt_id")){
    try{int number=Integer.parseInt(value);if(number<0||number>65535){throw new NumberFormatException();}result.put(key,number);}catch(NumberFormatException invalid){input.setError(host.t("请输入 0–65535","Enter 0 to 65535"));return null;}
   }else if(key.endsWith("_port")){
    int port;try{port=Integer.parseInt(value);}catch(NumberFormatException invalid){port=0;}
    if(port<1||port>65535){input.setError(host.t("端口须为 1–65535","Enter a port from 1 to 65535"));return null;}result.put(key,port);
   }else if(key.equals("vmess_uuid")&&!value.matches("(?i)[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")){input.setError(host.t("UUID 无效","Invalid UUID"));return null;}
   else result.put(key,value);
  }
  for(Map.Entry<String,EditText> entry:inputs.entrySet()){
   String key=entry.getKey();EditText input=entry.getValue();
   if(!secret(key)||input.length()!=0||line.optString(key).isEmpty())continue;
   if(!LineCredentialPolicy.canReuse(key,field->line.optString(field).equals(result.optString(field)),
       !line.optBoolean("allow_insecure")&&result.optBoolean("allow_insecure"))){
    input.setError(host.t("连接目标或安全设置已改变，请重新输入凭据。","The destination or security settings changed. Enter the credential again."));input.requestFocus();return null;
   }
  }
  return result;
 }
 private void submit(Dialog dialog,boolean delete){
  try{
   if(TunnelService.active){notice(host,"请先断开连接。","Disconnect before editing.");return;}
   ProfileStore store=new ProfileStore(host);
   if(index>=0&&(delete||line.optBoolean("enabled")&&!enabled.isChecked())&&referenced(draft,new JSONObject(store.librarySnapshot()),line.getString("id"))){notice(host,"线路仍被使用，请先解除引用。","Remove this line from scenarios, groups and downloads first.");return;}
   JSONObject candidate=new JSONObject(draft.toString());JSONArray lines=candidate.getJSONArray("lines");
   if(delete){lines.remove(index);}else{JSONObject change=edited();if(change==null){return;}if(index<0){lines.put(change);}else lines.put(index,change);}
   store.saveIdleResource(expected,candidate.toString());dialog.dismiss();host.reload();
  }catch(Exception error){failed(host);}
 }
 static boolean referenced(JSONObject draft,JSONObject library,String id)throws Exception{
  JSONArray scenes=draft.getJSONArray("scenarios");for(int pos=0;pos<scenes.length();pos++){
   JSONObject scene=scenes.getJSONObject(pos);if(id.equals(scene.optString("default_line_id")))return true;
   JSONArray bindings=scene.optJSONArray("bindings");for(int item=0;bindings!=null&&item<bindings.length();item++)if(id.equals(bindings.getJSONObject(item).optString("line_id")))return true;
  }
  JSONArray lines=draft.getJSONArray("lines");for(int pos=0;pos<lines.length();pos++){
   JSONObject line=lines.getJSONObject(pos);if(id.equals(line.optString("group_default")))return true;
   JSONArray members=line.optJSONArray("group_members");for(int item=0;members!=null&&item<members.length();item++)if(id.equals(members.getString(item)))return true;
  }
  JSONArray rules=draft.optJSONArray("rule_sets");for(int pos=0;rules!=null&&pos<rules.length();pos++)if(id.equals(rules.getJSONObject(pos).optString("fetch_line_id")))return true;
  JSONArray profiles=library.getJSONArray("profiles");for(int pos=0;pos<profiles.length();pos++){
   JSONObject source=profiles.getJSONObject(pos).optJSONObject("source");if(source!=null&&id.equals(source.optString("fetchLineID")))return true;
  }
  return false;
 }
}
