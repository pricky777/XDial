package com.xd.xdial.android;

import android.app.*;
import android.os.Bundle;
import android.view.*;
import android.widget.*;
import libbox.Libbox;
import org.json.*;

/** Native draft editor. Go owns edits and validation; Android owns presentation,
 * cancellation and the encrypted library CAS. Drafts never enter saved bundles. */
public final class ScenariosActivity extends LocalizedActivity {
 private String original="",draft="",editing="";
 private LinearLayout content,group;private SettingsForm form;private View pickerAnchor;
 private TextView status;
 private String local(String chinese,String english){return AppLanguage.english(this)?english:chinese;}
 private static final class Draft {final String original,text,id;Draft(String a,String b,String c){original=a;text=b;id=c;}}
 @Override public void onCreate(Bundle state){
  super.onCreate(state);if(android.os.Build.VERSION.SDK_INT>=33)getOnBackInvokedDispatcher().registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT,this::leave);getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
  ScrollView scroll=new ScrollView(this);LinearLayout page=new LinearLayout(this);page.setOrientation(1);page.setPadding(dp(16),dp(8),dp(16),dp(24));boolean dark=(getResources().getConfiguration().uiMode&48)==32;scroll.setBackgroundColor(dark?0xff192226:0xffe9edef);scroll.addView(page);
  scroll.setOnApplyWindowInsetsListener((v,insets)->{if(android.os.Build.VERSION.SDK_INT>=30){android.graphics.Insets b=insets.getInsets(WindowInsets.Type.systemBars());v.setPadding(b.left,b.top,b.right,b.bottom);}else v.setPadding(insets.getSystemWindowInsetLeft(),insets.getSystemWindowInsetTop(),insets.getSystemWindowInsetRight(),insets.getSystemWindowInsetBottom());return insets;});
  new SettingsForm(page,dark).navigation(local("编辑场景","Edit Scenario"),local("线路与规则","Lines & Rules"),this::leave);
  status=new TextView(this);page.addView(status);content=new LinearLayout(this);content.setOrientation(1);page.addView(content);setContentView(scroll);form=new SettingsForm(content,dark);
  try{Draft retained=(Draft)getLastNonConfigurationInstance();if(retained!=null){original=retained.original;draft=retained.text;editing=retained.id;}else{original=new ProfileStore(this).load();draft=original;editing=getIntent().getStringExtra("scene");if(editing==null)editing="";}render();if(state==null&&getIntent().getBooleanExtra("create",false))chooseTemplate();}
  catch(Exception error){status.setText(local("无法读取配置库，请先导入配置后重试。","Couldn’t read the profile library. Import a profile and try again."));}
 }
 @Override public Object onRetainNonConfigurationInstance(){return new Draft(original,draft,editing);}
 @Override public void onBackPressed(){leave();}
 private int dp(int n){return Math.round(n*getResources().getDisplayMetrics().density);}
 private void button(LinearLayout parent,String text,Runnable action){if(parent==content&&group!=null){form.action(group,text,action);return;}Button b=new Button(this);b.setAllCaps(false);b.setText(text);b.setOnClickListener(v->action.run());parent.addView(b);}
 private void picker(String title,String value,Runnable open){LinearLayout row=new LinearLayout(this);row.setGravity(Gravity.CENTER_VERTICAL);row.setPadding(dp(16),dp(8),dp(14),dp(8));row.setMinimumHeight(dp(48));group.addView(row);TextView name=new TextView(this);name.setText(title);name.setTextSize(16);name.setTextColor(getColor(R.color.home_card_ink));row.addView(name,new LinearLayout.LayoutParams(0,-2,1));TextView selected=new TextView(this);selected.setText(open==null?value:value+"  ⌄");selected.setGravity(Gravity.END);selected.setMaxWidth(dp(155));selected.setTextSize(16);selected.setTextColor(getColor(R.color.home_card_accent));row.addView(selected);row.setEnabled(open!=null);if(open==null){row.setAlpha(.55f);}else{row.setFocusable(true);row.setOnClickListener(view->{pickerAnchor=view;open.run();});}}
 private void note(String text){TextView v=new TextView(this);v.setText(text);v.setPadding(0,dp(8),0,dp(8));content.addView(v);}
 private boolean editable(){if(TunnelService.active||TunnelService.settingUp){status.setText(local("连接期间只可查看；请先断开再编辑和保存。","Scenarios are read-only while connected. Disconnect to edit and save."));return false;}return true;}
 private void leave(){if(!draft.equals(original)){new AlertDialog.Builder(this).setTitle(local("放弃未保存的场景修改？","Discard unsaved scenario changes?")).setNegativeButton(local("继续编辑","Keep editing"),null).setPositiveButton(local("放弃","Discard"),(d,w)->finish()).show();}else finish();}
 private JSONObject command(String action)throws Exception{return new JSONObject().put("action",action).put("id",editing);}
 private void apply(JSONObject command){
  if(!editable())return;
  try{draft=Libbox.editScenario(draft,command.toString());if(command.optString("action").equals("delete")){editing="";}render();}
  catch(Exception error){status.setText(local("无法修改：请检查名称、可用出口和规则引用。删除前请切换到其它场景，并清除它的自动条件；调整顺序前请改用列表顺序。草稿保留。","Check the name, available exits, and rule references. Before deleting a scenario, select another one and clear the automatic conditions on the scenario you want to delete. To reorder rules, switch to list order first. Your draft is unchanged."));}
 }
 private interface Value {void accept(String value)throws Exception;}
 private EditText field(String hint,String value){EditText e=new EditText(this);e.setHint(hint);e.setText(value);e.setSaveEnabled(false);e.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);e.setInputType(android.text.InputType.TYPE_CLASS_TEXT|android.text.InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);return e;}
 private void textDialog(String title,String initial,Value done){
  if(!editable()){return;}EditText name=field(local("场景名称","Scenario name"),initial);name.setSingleLine(true);
  AlertDialog dialog=new AlertDialog.Builder(this).setTitle(title).setView(name).setNegativeButton(local("取消","Cancel"),null).setPositiveButton(local("确定","OK"),null).create();
  dialog.setOnShowListener(d->{dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v->{try{done.accept(name.getText().toString());dialog.dismiss();}catch(Exception e){name.setError(local("无法读取选择，请重新打开编辑器","Couldn’t read the selection. Reopen the editor."));}});});dialog.show();
 }
 private void chooseTemplate(){
  if(!editable())return;
  try{
   ScenarioTemplates templates=new ScenarioTemplates(draft,id->TailscaleSignIn.signedIn(this,id));ScenarioTemplates.Kind[] kinds=ScenarioTemplates.Kind.values();
   String[] titles=new String[kinds.length];for(int index=0;index<kinds.length;index++)titles[index]=local(kinds[index].chinese,kinds[index].english);
   ArrayAdapter<String> choices=new ArrayAdapter<String>(this,android.R.layout.simple_list_item_1,titles){
    @Override public boolean areAllItemsEnabled(){return false;}
    @Override public boolean isEnabled(int position){return templates.available(kinds[position]);}
    @Override public View getView(int position,View recycled,ViewGroup parent){View row=super.getView(position,recycled,parent);row.setEnabled(isEnabled(position));row.setAlpha(isEnabled(position)?1f:.45f);return row;}
   };
   new AlertDialog.Builder(this).setTitle(local("新建场景","New scenario")).setAdapter(choices,(dialog,index)->{
    if(!editable()||!templates.available(kinds[index]))return;
    try{JSONObject next=templates.create(kinds[index],titles[index]);JSONArray scenes=next.getJSONArray("scenarios");editing=scenes.getJSONObject(scenes.length()-1).getString("id");draft=next.toString();render();}
    catch(Exception failure){status.setText(local("未能创建场景，请检查配置中的线路和规则。","Could not create the scenario. Check the profile’s lines and rules."));}
   }).setNegativeButton(local("取消","Cancel"),null).show();
  }catch(JSONException invalid){status.setText(local("无法读取场景模板。","Could not read scenario templates."));}
 }
 static void addScenario(LinesRulesActivity host){
  if(TunnelService.active||TunnelService.settingUp)return;
  try{
   String expected=new ProfileStore(host).load();
   ScenarioTemplates templates=new ScenarioTemplates(expected,id->TailscaleSignIn.signedIn(host,id));
   PopupMenu menu=host.newAddMenu();
   for(ScenarioTemplates.Kind kind:ScenarioTemplates.Kind.values()){
    String title=host.t(kind.chinese,kind.english);
    menu.getMenu().add(title).setEnabled(templates.available(kind)).setOnMenuItemClickListener(item->{
     persistTemplate(host,expected,templates,kind,title);return true;
    });
   }
   menu.show();
  }catch(Exception failure){Toast.makeText(host,host.t("无法读取场景模板。","Could not read scenario templates."),Toast.LENGTH_LONG).show();host.reload();}
 }
 private static void persistTemplate(LinesRulesActivity host,String expected,ScenarioTemplates templates,ScenarioTemplates.Kind kind,String title){
  try{
   String draft=templates.create(kind,title).toString();
   MobileSelection.saveScenarioDraft(host,expected,draft);
  }catch(Exception failure){
   String message=host.t("未创建场景。请确认已断开连接，并从刷新后的列表重试。","Scenario not created. Disconnect and try again from the refreshed list.");
   Toast.makeText(host,message,Toast.LENGTH_LONG).show();
  }
  host.reload();
 }
 private void chooseExit(JSONObject view,String current,String first,Value done){
  try{PopupMenu menu=new PopupMenu(this,pickerAnchor==null?content:pickerAnchor,Gravity.END);if(android.os.Build.VERSION.SDK_INT>=29){menu.setForceShowIcon(true);}java.util.ArrayList<String> ids=new java.util.ArrayList<>();if(first!=null){ids.add("");menu.getMenu().add(1,1,1,first);}JSONObject profile=new JSONObject(draft);JSONArray lines=view.getJSONArray("lines");
   for(int pos=0;pos<lines.length();pos++){JSONObject item=lines.getJSONObject(pos);if(!item.optBoolean("enabled")){continue;}String id=item.getString("id");JSONObject line=HomeCard.byId(profile.optJSONArray("lines"),id);String type=line.optString("type");if(type.equals("vpn")&&(line.optString("vpn_server").trim().isEmpty()||line.optString("vpn_username").trim().isEmpty()||line.optString("vpn_password").isEmpty())){continue;}if(type.equals("tailscale")&&(!TailscaleSignIn.signedIn(this,id)||!local("跟随默认","Follow default").equals(first)&&line.optString("tailscale_exit_node").trim().isEmpty())){continue;}ids.add(id);menu.getMenu().add(1,ids.size(),ids.size(),exitLabel(item)).setIcon(type.equals("vpn")?R.drawable.home_office:id.equals("direct")||type.equals("direct")?R.drawable.exit_direct:R.drawable.settings_globe);}
   if(current!=null&&!ids.contains(current)){ids.add(current);menu.getMenu().add(1,ids.size(),ids.size(),local("当前出口不可用","Current route unavailable")).setEnabled(false);}menu.getMenu().setGroupCheckable(1,current!=null,true);if(current!=null){menu.getMenu().findItem(ids.indexOf(current)+1).setChecked(true);}menu.setOnMenuItemClickListener(item->{String target=ids.get(item.getItemId()-1);if(!target.equals(current)){try{done.accept(target);}catch(Exception failure){status.setText(local("未能修改出口","Could not change exit"));}}return true;});menu.show();
  }catch(Exception failure){status.setText(local("无法读取出口","Could not read exits"));}
 }
 private String exitLabel(JSONObject item)throws Exception{
  String id=item.optString("id");return item.optString("name",id);
 }
 private String label(JSONObject item){String name=item.optString("name");String value=name.isEmpty()?item.optString("id"):name;return value;}
 private String label(JSONArray items,String id){for(int i=0;i<items.length();i++){JSONObject item=items.optJSONObject(i);if(item!=null&&id.equals(item.optString("id")))return label(item)+(item.optBoolean("enabled",true)?"":local("（已停用）"," (disabled)"));}return local("出口或规则不可用","Exit or rule unavailable");}
 private void render()throws Exception{
  content.removeAllViews();group=null;JSONObject view=new JSONObject(Libbox.scenarioEditor(draft,editing));
  status.setText(TunnelService.active?local("连接期间只可查看。","Read-only while connected."):draft.equals(original)?local("修改只影响场景，不改变来源线路和规则。","Changes affect only this scenario, not its source lines or rules."):local("草稿尚未保存；当前连接场景保持不变。","Your draft hasn’t been saved. The selected scenario is unchanged."));
  if(!draft.equals(original))button(content,local("保存修改","Save changes"),()->{if(!editable()||draft.equals(original)){return;}try{MobileSelection.saveScenarioDraft(this,original,draft);original=new ProfileStore(this).load();draft=original;render();status.setText(local("场景已保存，当前选择保持不变。","Scenario saved. Your selection is unchanged."));}catch(Exception error){status.setText(local("保存失败或配置已变化。草稿保留，请返回后重新打开；原配置不会被覆盖。","Couldn’t save, or the profile has changed. Your draft is still here. Go back and reopen the editor; the original profile will not be overwritten."));}});
  if(editing.isEmpty())button(content,local("新建场景","New scenario"),this::chooseTemplate);
  JSONArray scenes=view.getJSONArray("scenarios"),lines=view.getJSONArray("lines"),rules=view.getJSONArray("rules");
  if(editing.isEmpty())for(int i=0;i<scenes.length();i++){JSONObject item=scenes.getJSONObject(i);String id=item.getString("id");button(content,label(item)+(id.equals(view.getString("selected"))?local(" · 当前选择"," · Selected"):"")+(id.equals(editing)?local(" · 正在编辑"," · Editing"):""),()->{editing=id;try{render();}catch(Exception e){status.setText(local("无法读取场景，请重新打开。","Couldn’t read the scenario. Reopen the editor."));}});}
  JSONObject scene=view.optJSONObject("scenario");if(scene==null)return;
  group=form.group(local("基本信息","Basics"));
  button(content,scene.optString("name"),()->textDialog(local("场景名称","Scenario name"),scene.optString("name"),name->apply(command("rename").put("name",name))));
  picker(local("默认出口","Default exit"),scene.optString("line_id").isEmpty()?local("未设置","Not set"):label(lines,scene.getString("line_id")),()->{if(editable())chooseExit(view,scene.optString("line_id"),null,line->apply(command("default").put("line_id",line)));});
  group=form.group(local("自动选择","Automatic Selection"));JSONArray names=new JSONObject(Libbox.scenarioConditions(draft,editing)).getJSONArray("ssids");button(content,names.length()>0?join(names,", "):local("Wi-Fi 名称","Wi-Fi names"),this::conditions);form.foot(local("连上这些 Wi-Fi 时自动用这个场景。大小写要和 Wi-Fi 名称一致。","Use this scenario on these Wi-Fi networks. Names are case-sensitive."));group=form.group(local("分流绑定","Routing Bindings"));
  JSONArray bindings=scene.getJSONArray("bindings");java.util.HashMap<String,JSONObject> byRule=new java.util.HashMap<>();for(int pos=0;pos<bindings.length();pos++){JSONObject binding=bindings.getJSONObject(pos);byRule.put(binding.getString("rule_id"),binding);}
  for(int pos=0;pos<rules.length();pos++){JSONObject rule=rules.getJSONObject(pos);String id=rule.getString("id");JSONObject binding=byRule.get(id);String target=binding==null?"":binding.optString("line_id");boolean locked=id.equals("xdial-connectivity-direct")||id.equals("xdial-connectivity-anyconnect");String value=target.isEmpty()?local("跟随默认","Follow default"):label(lines,target);if(locked&&target.isEmpty()){value=id.endsWith("-direct")?local("直连","Direct"):local("不适用（单出口）","Not applicable (single route)");}picker(label(rule)+(rule.optBoolean("enabled")?"":local("（停用）"," (Off)")),value,locked?null:()->{if(editable())chooseBinding(view,id,binding);});}
  button(content,local("删除此场景","Delete this scenario"),()->confirm(local("删除此场景？","Delete this scenario?"),local("只删除场景，不删除来源线路和规则。当前选择或仍有自动条件的场景不能删除。","Only the scenario will be deleted. Its source lines and rules will stay. You can’t delete the selected scenario or one with automatic conditions."),()->{try{apply(command("delete"));}catch(Exception ignored){}}));
 }
 private void confirm(String title,String message,Runnable action){if(!editable()){return;}new AlertDialog.Builder(this).setTitle(title).setMessage(message).setNegativeButton(local("取消","Cancel"),null).setPositiveButton(local("确定","OK"),(d,w)->action.run()).show();}
 private void chooseBinding(JSONObject view,String id,JSONObject binding){
  chooseExit(view,binding==null?"":binding.optString("line_id"),local("跟随默认","Follow default"),target->{JSONObject edit=command(target.isEmpty()?"unbind":"bind").put("rule_id",id);if(!target.isEmpty()){edit.put("line_id",target);}apply(edit);});
 }
 private void conditions(){
  if(!editable())return;
  try{JSONObject current=new JSONObject(Libbox.scenarioConditions(draft,editing));LinearLayout fields=new LinearLayout(this);fields.setOrientation(1);fields.setPadding(dp(24),0,dp(24),0);
   EditText ssids=field(local("Wi-Fi 名称，每行一个","Wi-Fi names, one per line"),join(current.getJSONArray("ssids"),"\n"));ssids.setInputType(ssids.getInputType()|android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE);fields.addView(ssids);
   EditText countries=field(local("地区代码，以逗号分隔；* 表示其它地区","Region codes, separated by commas; * means all other regions"),join(current.getJSONArray("countries"),", "));fields.addView(countries);
   AlertDialog dialog=new AlertDialog.Builder(this).setTitle(local("自动场景条件","Automatic scenario conditions")).setView(fields).setNegativeButton(local("取消","Cancel"),null).setPositiveButton(local("应用到草稿","Apply to draft"),null).create();
   dialog.setOnShowListener(d->{dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v->{if(!editable()){return;}try{draft=Libbox.updateScenarioConditions(draft,editing,ssids.getText().toString(),countries.getText().toString());render();dialog.dismiss();}catch(Exception error){countries.setError(local("请检查格式及与其它场景的条件冲突","Check the format and look for conflicting conditions in other scenarios."));}});});dialog.show();
  }catch(Exception error){status.setText(local("无法读取自动条件。","Couldn’t read the automatic conditions."));}
 }
 private String join(JSONArray values,String separator)throws Exception{StringBuilder b=new StringBuilder();for(int i=0;i<values.length();i++){if(i>0)b.append(separator);b.append(values.getString(i));}return b.toString();}
}
