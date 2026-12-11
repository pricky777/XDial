package com.xd.xdial.android;

import android.app.*;
import android.content.Intent;
import android.os.Bundle;
import android.view.*;
import android.widget.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.*;
import org.json.*;
import libbox.Libbox;

/** Native document selection and encrypted persistence; all library ownership,
 * import validation and stale-preview checks are shared Go operations. */
public final class ProfileSourcesActivity extends LocalizedActivity {
 private static final int PICK_PROFILE=42, APPROVE_DOWNLOAD=43, MAX_BYTES=2*1024*1024;
 private final ExecutorService files=Executors.newSingleThreadExecutor();
 private LinearLayout rows;
 private LinearLayout actions;
 private Button cancelDownload;
 private boolean downloading;
 private TextView status;
 private String local(String chinese,String english){return AppLanguage.english(this)?english:chinese;}
 private boolean busy;
 private static final int SAVE_PROFILE=44;
 private byte[] pendingExport;
 private OnlineProfileImport onlineRequest;
 private int onlineGeneration;
 private String pendingID="",pendingName="",preview="";

 @Override public void onCreate(Bundle saved){
  super.onCreate(saved);getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
  if(saved!=null){pendingID=saved.getString("source","");pendingName=saved.getString("name","");}
  ScrollView scroll=new ScrollView(this);LinearLayout layout=new LinearLayout(this);layout.setOrientation(1);layout.setPadding(dp(24),dp(16),dp(24),dp(24));scroll.addView(layout);
  scroll.setOnApplyWindowInsetsListener((view,insets)->{
   if(android.os.Build.VERSION.SDK_INT>=30){android.graphics.Insets bars=insets.getInsets(WindowInsets.Type.systemBars());view.setPadding(bars.left,bars.top,bars.right,bars.bottom);}
   else view.setPadding(insets.getSystemWindowInsetLeft(),insets.getSystemWindowInsetTop(),insets.getSystemWindowInsetRight(),insets.getSystemWindowInsetBottom());return insets;
  });
  ProfileSourcesViews.action(layout,false,local("返回","Back"),()->finish());
  ProfileSourcesViews.label(layout,local("配置来源","Profile Sources"),24,true);
  ProfileSourcesViews.label(layout,local("来源提供线路和规则。更新来源会保留你的场景和出口选择。","Sources supply lines and rules. Updating a source keeps your scenarios and exit selections."),16,false);
  actions=new LinearLayout(this);actions.setOrientation(LinearLayout.VERTICAL);layout.addView(actions);
  ProfileSourcesViews.action(actions,true,local("从文件或文本添加","Add from file or text"),()->edit("",""));
  ProfileSourcesViews.label(actions,local("离线导入 XDial 或 sing-box JSON，最多 2 MB。","Import XDial or sing-box JSON offline, up to 2 MB."),14,false);
  ProfileSourcesViews.action(actions,false,local("从链接添加来源","Add source from link"),this::onlineDialog);
  ProfileSourcesViews.label(actions,local("使用你选择的线路下载，不接管应用流量，也不下载配置中列出的规则。","Downloads use the line you choose. They don’t route app traffic or fetch rules listed in the profile."),14,false);
  ProfileSourcesViews.action(actions,false,local("导出配置（不含凭据）","Export profile without credentials"),this::prepareExport);
  cancelDownload=ProfileSourcesViews.action(layout,false,local("取消下载","Cancel download"),()->{downloading=false;syncActions();onlineGeneration++;if(onlineRequest!=null)onlineRequest.cancel(this);});
  ProfileSourcesViews.label(layout,local("已保存的来源","Saved sources"),18,true);
  status=new TextView(this);status.setPadding(0,dp(16),0,dp(16));status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);layout.addView(status);
  rows=new LinearLayout(this);rows.setOrientation(1);layout.addView(rows);setContentView(scroll);
  if(saved==null){String transfer=getIntent().getStringExtra("transfer");if("export".equals(transfer)){prepareExport();}else if("import".equals(transfer)&&canEdit()){pendingName=local("导入的配置","Imported configuration");try{startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"),PICK_PROFILE);}catch(android.content.ActivityNotFoundException unavailable){edit("","");}}}
 }
 private int dp(int n){return Math.round(n*getResources().getDisplayMetrics().density);}
 private void button(LinearLayout parent,String text,Runnable action){ProfileSourcesViews.action(parent,false,text,action).setEnabled(!busy&&!TunnelService.active);}
 private void syncActions(){
  boolean enabled=!busy&&!TunnelService.active;
  ProfileSourcesViews.enableButtons(actions,enabled);ProfileSourcesViews.enableButtons(rows,enabled);
  cancelDownload.setVisibility(downloading?View.VISIBLE:View.GONE);
 }
 private void setBusy(boolean value){busy=value;syncActions();}
 @Override protected void onResume(){super.onResume();if(!busy)reload("");}
 @Override protected void onSaveInstanceState(Bundle out){super.onSaveInstanceState(out);out.putString("source",pendingID);out.putString("name",pendingName);}
 @Override protected void onDestroy(){onlineGeneration++;if(onlineRequest!=null){onlineRequest.detach();onlineRequest.cancel(this);onlineRequest=null;}preview="";files.shutdownNow();super.onDestroy();}
 private boolean canEdit(){
  if(busy||TunnelService.active){Toast.makeText(this,TunnelService.active?local("请先断开连接再修改配置来源","Disconnect before changing profile sources."):local("正在处理，请稍候","Please wait for the current operation to finish."),Toast.LENGTH_SHORT).show();return false;}return true;
 }
 private void reload(String message){
  downloading=false;setBusy(true);status.setText(local("正在读取配置来源…","Reading profile sources…"));rows.removeAllViews();
  files.execute(()->{
   try{JSONObject summary=new JSONObject(new ProfileStore(this).summary());runOnUiThread(()->render(summary,message));}
   catch(Exception e){runOnUiThread(()->{if(isDestroyed()){return;}setBusy(false);status.setText(local("无法解密或读取配置库。原文件保留，请检查本机存储后重试。","Couldn’t decrypt or read the profile library. The original file is unchanged. Check local storage and try again."));});}
  });
 }
 private void render(JSONObject summary,String message){
  if(isDestroyed()){return;}setBusy(false);rows.removeAllViews();
  status.setText(!message.isEmpty()?message:TunnelService.active?local("连接期间仅可查看来源。","Sources are read-only while connected."):local("已保存 ","Saved global scenarios: ")+summary.optInt("scenarios")+local(" 个全局场景。选择编辑来源不会切换场景。",". Choosing a source to edit won’t switch scenarios."));
  JSONArray sources=summary.optJSONArray("sources");if(sources==null)return;
  for(int i=0;i<sources.length();i++){
   JSONObject source=sources.optJSONObject(i);if(source==null)continue;
   String id=source.optString("id"),name=source.optString("name");
   button(rows,name+(id.equals(summary.optString("editing_id"))?local(" · 当前编辑"," · Editing"):"")+"\n"+source.optInt("lines")+local(" 条线路 · "," lines · ")+source.optInt("rules")+local(" 份规则"," rules"),()->choose(id,name,source.optBoolean("remote")));
  }
 }
 private void choose(String id,String name,boolean remote){
  if(!canEdit())return;
  new AlertDialog.Builder(this).setTitle(name).setItems(new String[]{local("设为编辑来源","Edit this source"),remote?local("从原链接更新","Update from original link"):local("从新文件更新","Update from new file"),local("移除来源","Remove source")},(d,index)->{
   if(index==0)mutate(()->new ProfileStore(this).selectSource(id),local("编辑来源已更改，当前场景保持不变。","Editing source changed. The selected scenario is unchanged."),local("无法切换编辑来源，请重试。","Couldn’t switch editing sources. Try again."));
   else if(index==1){if(remote){refreshOnline(id,name);}else edit(id,name);}else new AlertDialog.Builder(this).setTitle(local("移除配置来源？","Remove profile source?")).setMessage(local("全局场景保持不变。若场景或线路组仍引用此来源的资源，将保留来源；至少保留一份来源。","Global scenarios won’t change. Sources still used by a scenario or line group can’t be removed. At least one source must remain."))
    .setNegativeButton(local("取消","Cancel"),null).setPositiveButton(local("移除","Remove"),(dialog,which)->{if(canEdit())mutate(()->new ProfileStore(this).removeSource(id),local("来源已移除，场景保持不变。","Source removed. Scenarios are unchanged."),local("无法移除：仍有引用或已是最后一份来源。原配置保留。","Can’t remove this source: it’s still in use or it’s the last source. The original profile is unchanged."));}).show();
  }).setNegativeButton(local("取消","Cancel"),null).show();
 }
 private EditText input(String hint){
  EditText field=new EditText(this);field.setHint(hint);field.setSaveEnabled(false);field.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);
  field.setInputType(android.text.InputType.TYPE_CLASS_TEXT|android.text.InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);return field;
 }
 private void edit(String id,String existingName){
  if(!canEdit())return;
  LinearLayout fields=new LinearLayout(this);fields.setOrientation(1);fields.setPadding(dp(24),0,dp(24),0);
  EditText name=input(local("来源名称","Source name"));name.setSingleLine(true);name.setText(existingName);name.setEnabled(id.isEmpty());fields.addView(name);
  EditText content=input(local("粘贴 JSON，或选择文件","Paste JSON or choose a file"));content.setInputType(content.getInputType()|android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE);content.setMinLines(4);content.setMaxLines(8);content.setGravity(Gravity.TOP);fields.addView(content);
  AlertDialog dialog=new AlertDialog.Builder(this).setTitle(id.isEmpty()?local("添加来源","Add source"):local("更新来源","Update source")).setView(fields).setNegativeButton(local("取消","Cancel"),null).setNeutralButton(local("选择文件","Choose file"),null).setPositiveButton(local("预览","Preview"),null).create();
  dialog.setOnShowListener(d->{dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
   dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setOnClickListener(v->{
    if(!canEdit()||!hasName(name)){return;}pendingID=id;pendingName=id.isEmpty()?name.getText().toString().trim():existingName;content.setText("");dialog.dismiss();
    Intent pick=new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
    try{startActivityForResult(pick,PICK_PROFILE);}catch(Exception e){pendingID="";pendingName="";status.setText(local("系统文件选择器不可用，请稍后重试或粘贴内容。","The file picker is unavailable. Try again later or paste the content."));}
   });
   dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v->{
    if(!canEdit()||!hasName(name)){return;}String text=content.getText().toString(),label=id.isEmpty()?name.getText().toString().trim():existingName;content.setText("");dialog.dismiss();prepare(()->text,label,id);
   });
  });dialog.setOnDismissListener(d->content.setText(""));dialog.show();
 }
 private boolean hasName(EditText name){if(name.getText().toString().trim().isEmpty()){name.setError(local("请填写来源名称","Enter a source name."));return false;}return true;}
 @Override protected void onActivityResult(int request,int result,Intent data){
  super.onActivityResult(request,result,data);
  if(request==SAVE_PROFILE){finishExport(result,data);return;}
  if(request==APPROVE_DOWNLOAD){if(onlineRequest!=null){if(result==RESULT_OK)onlineRequest.start(this);else onlineRequest.cancel(this);}return;}
  if(request!=PICK_PROFILE)return;
  final String id=pendingID,name=pendingName;pendingID="";pendingName="";
  if(result!=RESULT_OK||data==null||data.getData()==null||name.isEmpty())return;
  if(!canEdit())return;final android.net.Uri uri=data.getData();
  prepare(()->{
   try(InputStream stream=getContentResolver().openInputStream(uri);ByteArrayOutputStream output=new ByteArrayOutputStream()){
    if(stream==null)throw new IOException("Missing document");byte[] buffer=new byte[8192];int size;
    while((size=stream.read(buffer))!=-1){if(Thread.currentThread().isInterrupted()||output.size()+size>MAX_BYTES)throw new IOException("Document exceeds limit");output.write(buffer,0,size);}return output.toString(StandardCharsets.UTF_8.name());
   }
  },name,id);
 }

 private void prepareExport(){
  if(!canEdit()){return;}setBusy(true);status.setText(local("正在检查配置是否可安全导出…","Checking whether the profile can be exported safely…"));
  files.execute(()->{
   try{
    byte[] document=SafeProfileExport.encode(new ProfileStore(this).load(),MAX_BYTES);
    runOnUiThread(()->{
     if(isFinishing()||isDestroyed())return;
     pendingExport=document;
     Intent pick=new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("application/json")
      .putExtra(Intent.EXTRA_LOCAL_ONLY,true).putExtra(Intent.EXTRA_TITLE,"xdial-configuration.json");
     try{startActivityForResult(pick,SAVE_PROFILE);}catch(Exception e){pendingExport=null;reload(local("系统文件选择器不可用，未导出配置。","The file picker is unavailable. No profile was exported."));}
    });
   }catch(Exception e){runOnUiThread(()->{if(!isDestroyed())reload(local("未导出：配置含无法安全导出的字段、格式不受支持或超过 2 MB。","Not exported. The profile contains fields that can’t be exported safely, uses an unsupported format, or exceeds 2 MB."));});}
  });
 }
 private void finishExport(int result,Intent data){
  byte[] document=pendingExport;pendingExport=null;
  if(result!=RESULT_OK){reload(local("已取消导出。","Export canceled."));return;}
  android.net.Uri uri=data==null?null:data.getData();
  if(document==null||uri==null||!"content".equals(uri.getScheme())){reload(local("未写入配置，请重新导出。","No profile was written. Export again."));return;}
  setBusy(true);status.setText(local("正在写入配置文件…","Writing profile file…"));
  files.execute(()->{
   try(OutputStream output=getContentResolver().openOutputStream(uri,"wt")){
    if(output==null){throw new IOException();}output.write(document);
   }catch(Exception e){runOnUiThread(()->{if(!isDestroyed())reload(local("导出写入失败，请删除可能不完整的目标文件并重试。","Export failed. Delete the potentially incomplete file and try again."));});return;}
   runOnUiThread(()->{if(!isDestroyed())reload(local("配置已导出，不含凭据；导入后需重新填写。","Profile exported without credentials. Enter them again after importing."));});
  });
 }
 private void onlineDialog(){
  if(!canEdit())return;
  LinearLayout fields=new LinearLayout(this);fields.setOrientation(1);fields.setPadding(dp(24),0,dp(24),0);
  EditText name=input(local("来源名称","Source name")),url=input(local("HTTPS 配置链接","HTTPS profile link"));name.setSingleLine(true);url.setSingleLine(true);fields.addView(name);fields.addView(url);
  AlertDialog dialog=new AlertDialog.Builder(this).setTitle(local("从链接添加来源","Add source from link")).setView(fields).setNegativeButton(local("取消","Cancel"),null).setPositiveButton(local("选择获取线路","Choose download line"),null).create();
  dialog.setOnShowListener(d->{dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v->{
   if(!hasName(name)||!canEdit())return;
   try{
    String address=url.getText().toString().trim(),label=name.getText().toString().trim();Libbox.validateProfileSourceURL(address);
    JSONArray lines=new JSONObject(Libbox.scenarioEditor(new ProfileStore(this).load(),"")).getJSONArray("lines");
    java.util.ArrayList<String> names=new java.util.ArrayList<>(),ids=new java.util.ArrayList<>();
    for(int i=0;i<lines.length();i++){JSONObject line=lines.getJSONObject(i);if(line.optBoolean("enabled")){ids.add(line.getString("id"));names.add(line.optString("name",line.getString("id")));}}
    dialog.dismiss();new AlertDialog.Builder(this).setTitle(local("下载使用的线路","Line for this download")).setItems(names.toArray(new String[0]),(p,w)->startOnline(address,ids.get(w),label,"")).setNegativeButton(local("取消","Cancel"),null).show();
   }catch(Exception e){url.setError(local("请填写有效的公开 HTTPS 配置链接，不能包含用户名、密码或片段。","Enter a valid public HTTPS profile link without a username, password, or fragment."));}
  });});dialog.show();
 }
 private void refreshOnline(String id,String name){
  try{JSONObject source=new JSONObject(new ProfileStore(this).remoteSource(id));startOnline(source.getString("url"),source.getString("fetchLineID"),name,id);}
  catch(Exception e){status.setText(local("来源信息不可用，原配置保留。请重新添加来源。","Source information is unavailable. The original profile is unchanged. Add the source again."));}
 }
 private void startOnline(String url,String line,String name,String id){
  if(!canEdit()){return;}downloading=true;setBusy(true);status.setText(local("正在准备下载；尚未修改配置…","Preparing download. No changes have been made…"));final int generation=++onlineGeneration;
  files.execute(()->{
   try{String library=new ProfileStore(this).librarySnapshot();runOnUiThread(()->{
    if(isDestroyed()||generation!=onlineGeneration){if(!isDestroyed()){reload(local("已取消下载。","Download canceled."));}return;}
    try{
     onlineRequest=OnlineProfileImport.begin(library,url,line,name,id,result->{
      if(isDestroyed())return;boolean cancelled=onlineRequest!=null&&onlineRequest.cancelled;onlineRequest=null;
      if(result.isEmpty()){reload(cancelled?local("已取消下载，原配置保留。","Download canceled. The original profile is unchanged."):local("下载或校验未完成：请检查网络、链接、获取线路及 JSON 格式。原配置保留。","Download or validation failed. Check the network, link, download line, and JSON format. The original profile is unchanged."));}else showPreview(result);
     });
     Intent consent=android.net.VpnService.prepare(this);
     if(consent!=null){status.setText(local("需要系统授权，才能让配置下载绕开自身 VPN；本次不会接管流量。","System permission is needed so the profile download can bypass XDial’s own VPN. This download won’t route app traffic."));startActivityForResult(consent,APPROVE_DOWNLOAD);}
     else onlineRequest.start(this);
    }catch(Exception e){if(onlineRequest!=null){onlineRequest.cancel(this);onlineRequest=null;}else reload(local("下载服务未能启动，原配置保留。请重试。","The download service couldn’t start. The original profile is unchanged. Try again."));}
   });}catch(Exception e){runOnUiThread(()->{if(!isDestroyed())reload(local("无法读取下载所需配置，原配置保留。","Couldn’t read the profile needed for the download. The original profile is unchanged."));});}
  });
 }
 private interface Content{String read()throws Exception;}
 private void prepare(Content content,String name,String id){
  preparePreview(()->new ProfileStore(this).preview(content.read(),name,id));
 }
 private void preparePreview(Content prepare){
  setBusy(true);status.setText(local("正在校验配置并生成预览…","Validating the profile and preparing a preview…"));rows.removeAllViews();
  files.execute(()->{
   try{
    if(TunnelService.active){throw new IOException("Session started");}String result=prepare.read();
    runOnUiThread(()->showPreview(result));
   }catch(Exception e){runOnUiThread(()->{if(!isDestroyed())reload(local("无法导入：请检查 JSON 格式、2 MB 大小限制、资源引用和 SSID 是否冲突。更新来源不能移除正在使用的线路或规则。原配置保留。","Import failed. Check the JSON format, the 2 MB size limit, resource references, and conflicting Wi-Fi names. A source update can’t remove lines or rules that are in use. The original profile is unchanged."));});}
  });
 }
 private void showPreview(String result){
  if(isDestroyed()){return;}downloading=false;setBusy(false);
  try{
   JSONObject value=new JSONObject(result);preview=result;
   String message=value.optInt("lines")+local(" 条线路 · "," lines · ")+value.optInt("rules")+local(" 份规则\n"," rules\n")+(value.optBoolean("updating")?local("更新来源资源，保留所有全局场景。","Update source resources and keep all global scenarios."):local("添加 ","Scenario templates to add: ")+value.optInt("scenarios")+local(" 个场景模板，当前场景保持不变。",". The selected scenario won’t change."));
   int warnings=value.optInt("warnings");if(warnings>0)message+=local("\n有 ","\nUnsupported items: ")+warnings+local(" 项不受支持的内容；请修正来源配置后重新导入。",". Correct the source profile and import it again.");
   AlertDialog.Builder builder=new AlertDialog.Builder(this).setTitle(local("预览 · ","Preview · ")+value.optString("name")).setMessage(message).setNegativeButton(local("取消","Cancel"),null);
   // Unexecutable imported policy is never silently accepted by the mobile UI.
   if(warnings==0)builder.setPositiveButton(local("保存","Save"),(d,w)->{
    String candidate=preview;preview="";if(canEdit())mutate(()->new ProfileStore(this).commitPreview(candidate),local("来源已保存，当前场景保持不变。","Source saved. The selected scenario is unchanged."),local("配置已变化或保存失败，请重新预览。原配置保留。","The profile changed or couldn’t be saved. Preview again. The original profile is unchanged."));
   });
   AlertDialog dialog=builder.create();dialog.setOnDismissListener(d->{preview="";if(!busy&&!isDestroyed())reload("");});dialog.show();dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
  }catch(Exception e){preview="";reload(local("预览读取失败，原配置保留。请重新导入。","Couldn’t read the preview. The original profile is unchanged. Import again."));}
 }
 private interface Mutation{void run()throws Exception;}
 private void mutate(Mutation action,String success,String failure){
  setBusy(true);status.setText(local("正在保存配置来源…","Saving profile source…"));rows.removeAllViews();
  files.execute(()->{
   String message=success;try{if(TunnelService.active)throw new IOException("Session started");action.run();MobileSelection.invalidate();}catch(Exception e){message=failure;}
   final String result=message;runOnUiThread(()->{if(!isDestroyed())reload(result);});
  });
 }
}
