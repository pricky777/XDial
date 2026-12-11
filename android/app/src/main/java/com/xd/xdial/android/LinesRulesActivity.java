package com.xd.xdial.android;

import android.app.AlertDialog;
import android.net.VpnService;
import android.os.Handler;
import libbox.Libbox;
import android.content.Intent;
import android.content.res.Configuration;
import android.os.Bundle;
import android.view.View;
import android.view.WindowManager;
import android.widget.*;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import org.json.*;

public final class LinesRulesActivity extends LocalizedActivity {
 private static final String[] KEYS={"lines","rule_sets","scenarios"};
 private static final String[] ZH={"线路","规则","场景"},EN={"Lines","Rules","Scenarios"};
 private static final class Entry {
  final String id,title,summary,details;
  boolean enabled;
  String lineType;
  Entry(String id,String title,String summary,String details){this.id=id;this.title=title;this.summary=summary;this.details=details;}
  @Override public String toString(){return title;}
 }
 private final ExecutorService reader=Executors.newSingleThreadExecutor();
 private ArrayList<ArrayList<Entry>> snapshot;
 private ListView list;
 private SwipeRow revealed;
 private TextView status;
 private LinearLayout actions;
 private SettingsForm form;
 private Button add;
 PopupMenu newAddMenu(){return new PopupMenu(this,add,android.view.Gravity.END,0,R.style.LineTypePopup);}
 private final Handler handler=new Handler(android.os.Looper.getMainLooper());
 private String pendingLine,pendingTitle,dialogLine,dialogTitle;
 private int section,generation;
 private boolean failed;
 String t(String chinese,String english){return AppLanguage.english(this)?english:chinese;}
 private int dp(int value){return Math.round(value*getResources().getDisplayMetrics().density);}

 @Override protected void onCreate(Bundle state){
  super.onCreate(state);getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
  if(state!=null){pendingLine=state.getString("pendingLine");pendingTitle=state.getString("pendingTitle");}
  section=state==null?0:Math.max(0,Math.min(KEYS.length-1,state.getInt("section")));
  LinearLayout page=new LinearLayout(this);page.setOrientation(LinearLayout.VERTICAL);page.setFitsSystemWindows(true);
  LinearLayout body=new LinearLayout(this);body.setOrientation(LinearLayout.VERTICAL);body.setPadding(dp(16),dp(8),dp(16),dp(8));page.addView(body,-1,-1);
  boolean dark=(getResources().getConfiguration().uiMode&Configuration.UI_MODE_NIGHT_MASK)==Configuration.UI_MODE_NIGHT_YES;
  body.setBackgroundColor(dark?0xff1c2629:0xffe9edef);form=new SettingsForm(body,dark);
  LinearLayout bar=new LinearLayout(this);bar.setGravity(android.view.Gravity.CENTER_VERTICAL);body.addView(bar);
  Button back=new Button(this, null,android.R.attr.borderlessButtonStyle);back.setText(t("‹ 设置","‹ Settings"));back.setTextSize(16);back.setAllCaps(false);back.setTextColor(getColor(R.color.home_card_accent));back.setContentDescription(t("返回设置","Back to settings"));back.setOnClickListener(v->finish());bar.addView(back,dp(84),dp(52));
  TextView title=new TextView(this);title.setGravity(android.view.Gravity.CENTER);title.setTextColor(getColor(R.color.home_card_ink));title.setTextSize(18);title.setTypeface(null,1);title.setText(t("线路与规则","Lines & Rules"));bar.addView(title,new LinearLayout.LayoutParams(0,-2,1));
  add=new Button(this,null,android.R.attr.borderlessButtonStyle);add.setText("＋");add.setTextSize(24);add.setTextColor(getColor(R.color.home_card_accent));bar.addView(add,dp(84),dp(52));
  HorizontalScrollView strip=new HorizontalScrollView(this);strip.setHorizontalScrollBarEnabled(false);body.addView(strip);
  strip.setFillViewport(true);RadioGroup tabs=new RadioGroup(this);tabs.setOrientation(LinearLayout.HORIZONTAL);tabs.setPadding(dp(3),dp(3),dp(3),dp(3));tabs.setBackground(HomeCard.shape(getColor(R.color.home_card_hairline),dp(14)));strip.addView(tabs);
  for(int index=0;index<KEYS.length;index++){
   final int tab=index;RadioButton choice=new RadioButton(this);choice.setId(View.generateViewId());choice.setText(t(ZH[index],EN[index]));choice.setButtonDrawable(null);choice.setGravity(android.view.Gravity.CENTER);choice.setMinHeight(dp(36));choice.setMinimumHeight(dp(36));choice.setTextSize(14);choice.setPaddingRelative(dp(9),0,dp(9),0);choice.setTextColor(getColor(R.color.home_card_ink));
   android.graphics.drawable.StateListDrawable segment=new android.graphics.drawable.StateListDrawable();segment.addState(new int[]{android.R.attr.state_checked},HomeCard.shape(getColor(R.color.home_card_surface),dp(11)));segment.addState(new int[]{},HomeCard.shape(android.graphics.Color.TRANSPARENT,dp(11)));choice.setBackground(new android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf(0x335b808a),segment,null));tabs.addView(choice,new RadioGroup.LayoutParams(-2,-2,1));choice.setChecked(index==section);
   choice.setOnClickListener(view->{section=tab;render();});
  }
  status=new TextView(this);status.setPadding(dp(8),dp(12),dp(8),dp(8));status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);body.addView(status);
  list=new ListView(this);list.setSaveEnabled(false);list.setBackground(HomeCard.shape(getColor(R.color.home_card_surface),dp(10)));list.setClipToOutline(true);list.setDivider(new android.graphics.drawable.ColorDrawable(getColor(R.color.home_card_hairline)));list.setDividerHeight(dp(1));body.addView(list,new LinearLayout.LayoutParams(-1,0,1));
  actions=form.group(t("管理","Manage"));setContentView(page);
  if(state!=null&&state.getString("dialogLine")!=null)showTailscale(state.getString("dialogLine"),state.getString("dialogTitle"));
 }
 @Override protected void onSaveInstanceState(Bundle state){super.onSaveInstanceState(state);state.putInt("section",section);state.putString("pendingLine",pendingLine);state.putString("pendingTitle",pendingTitle);state.putString("dialogLine",dialogLine);state.putString("dialogTitle",dialogTitle);}
 @Override protected void onResume(){super.onResume();reload();}
 @Override protected void onDestroy(){generation++;handler.removeCallbacksAndMessages(null);reader.shutdownNow();super.onDestroy();}
 void reload(){
  if(isDestroyed()||isFinishing())return;
  final int request=++generation;failed=false;if(snapshot==null)render();
  reader.execute(()->{
   ArrayList<ArrayList<Entry>> result=null;
   try{JSONObject profile=new JSONObject(new ProfileStore(this).load());result=summarize(profile,profile);}catch(Exception ignored){}
   final ArrayList<ArrayList<Entry>> loaded=result;
   runOnUiThread(()->{if(request!=generation||isFinishing()){return;}snapshot=loaded;failed=loaded==null;render();});
  });
 }
 private static int count(JSONObject item,String key){JSONArray values=item.optJSONArray(key);return values==null?0:values.length();}
 private String name(JSONObject item){String value=item.optString("name").trim();return value.isEmpty()?t("未命名","Unnamed"):value;}
 private ArrayList<ArrayList<Entry>> summarize(JSONObject profile,JSONObject full)throws JSONException{
  ArrayList<ArrayList<Entry>> sections=new ArrayList<>();HashMap<String,String> exits=new HashMap<>();exits.put("direct",t("直连","Direct"));
  for(int tab=0;tab<KEYS.length;tab++){
   ArrayList<Entry> rows=new ArrayList<>();sections.add(rows);JSONArray items=profile.optJSONArray(KEYS[tab]);
   for(int index=0;items!=null&&index<items.length();index++){
    JSONObject item=items.getJSONObject(index);String title=name(item),detail;boolean blocked=false;
    switch(tab){
     case 0:
      exits.put(item.getString("id"),title);detail="direct".equals(item.optString("type"))?"Direct":LineKind.display(item.optString("type"),AppLanguage.english(this));break;
     case 1:
      boolean builtIn=ResourceDeletion.builtInRule(item.getString("id"));blocked=builtIn||ResourceDeletion.ruleInUse(full,item);
      String host=android.net.Uri.parse(item.optString("url")).getHost();detail="url".equals(item.optString("type"))?(host==null?t("URL 规则","URL rule"):host):count(item,"domains")+t(" 个域名"," domains")+" · "+count(item,"cidrs")+" CIDR";
      detail+=" · "+(builtIn?t("内建，不可删除","Built-in, cannot delete"):blocked?t("场景引用中，不可删除","Used by a scenario, cannot delete"):TunnelService.active||TunnelService.settingUp?t("断开后可删除","Delete when disconnected"):t("可删除","Can delete"));break;
     default:
      String exit=exits.get(item.optString("default_line_id"));detail=t("默认：","Default: ")+(exit==null?t("未指定或不可用","Unspecified or unavailable"):exit)+" · "+count(item,"bindings")+t(" 条规则"," rules");

    }
    Entry entry=new Entry(item.getString("id"),title,detail,tab<2?details(tab,item,detail):item.getString("id").equals(profile.optString("active_scenario_id"))?"selected":"");entry.lineType=item.optString("type");entry.enabled=item.optBoolean("enabled");rows.add(entry);
   }
  }
  return sections;
 }
 private String yesNo(boolean value){return value?t("是","Yes"):t("否","No");}
 private String details(int tab,JSONObject item,String summary){
  String type=item.optString("type");StringBuilder fields=new StringBuilder(summary);
  if(tab==0){
   if(type.equals("selector")||type.equals("urltest"))fields.append(t("\n成员线路数：","\nMember lines: ")).append(count(item,"group_members"));
   else if(type.equals("tailscale"))fields.append("\nMagicDNS: ").append(yesNo(item.optBoolean("tailscale_magic_dns")));
   else fields.append("\nTCP Fast Open: ").append(yesNo(item.optBoolean("tfo")));
   if(type.equals("vpn")||type.equals("trojan")||type.equals("anytls"))fields.append(t("\n跳过证书验证：","\nSkip certificate verification: ")).append(yesNo(item.optBoolean("allow_insecure")));
  }else{
   if(type.equals("url"))fields.append(t("\n已配置规则地址：","\nRule URL configured: ")).append(yesNo(!item.optString("url").isEmpty()));
   if(type.equals("application"))fields.append(t("\n应用数：","\nApplications: ")).append(count(item,"applications")).append(t("\n进程数：","\nProcesses: ")).append(count(item,"processes"));
   if(type.equals("group"))fields.append(t("\n子条件数：","\nConditions: ")).append(count(item,"conditions"));
   fields.append(t("\n反向匹配：","\nInvert match: ")).append(yesNo(item.optBoolean("invert")));
  }
  return fields.toString();
 }
 private void showDetails(Entry entry){
  android.app.AlertDialog dialog=new android.app.AlertDialog.Builder(this).setTitle(entry.title)
   .setMessage(entry.details)
   .setNeutralButton(t("编辑","Edit"),(button,which)->edit(entry.id))
   .setPositiveButton(section==0?t("返回线路","Back to lines"):t("返回规则","Back to rules"),null).create();
  if(section==0&&"tailscale".equals(entry.lineType))dialog.setButton(AlertDialog.BUTTON_NEGATIVE,t("登录与出口节点","Sign-in and exit node"),(button,which)->tailscale(entry.id,entry.title));
  dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);dialog.show();
 }
 void tailscale(String line,String title){
  if(TunnelService.ownsSetup(line)){showTailscale(line,title);return;}
  if(TunnelService.active||TunnelService.settingUp){Toast.makeText(this,t("请先断开连接并结束其他线路设置。","Disconnect or finish the other line’s setup first."),Toast.LENGTH_LONG).show();return;}
  new AlertDialog.Builder(this).setTitle(title).setMessage(t("登录并发现可用出口节点。设置期间不会接管设备流量。","Sign in to discover available exit nodes. Setup does not route device traffic."))
   .setNegativeButton(android.R.string.cancel,null).setPositiveButton(t("开始设置","Start setup"),(dialog,which)->{
    pendingLine=line;pendingTitle=title;
    Intent consent=VpnService.prepare(this);
    if(consent==null){completeConsent(true);}else startActivityForResult(consent,3);
   }).show();
 }
 @Override protected void onActivityResult(int request,int result,Intent data){
  super.onActivityResult(request,result,data);if(request==3)completeConsent(result==RESULT_OK);
 }
 private void completeConsent(boolean granted){
  String line=pendingLine,title=pendingTitle;pendingLine=null;pendingTitle=null;
  if(!granted||line==null)return;
  startForegroundService(new Intent(this,TunnelService.class).setAction("tailscale-setup").putExtra("line",line));
  showTailscale(line,title);
 }
 private void showTailscale(String line,String title){
  dialogLine=line;dialogTitle=title;
  LinearLayout content=new LinearLayout(this);content.setOrientation(1);content.setPadding(dp(24),0,dp(24),0);
  TextView info=new TextView(this);content.addView(info);
  Button login=new Button(this);login.setText(t("获取登录链接","Get sign-in link"));content.addView(login);
  Button browser=new Button(this);browser.setText(t("在浏览器中登录","Sign in with browser"));content.addView(browser);
  Button nodes=new Button(this);nodes.setText(t("选择出口节点","Choose exit node"));content.addView(nodes);
  Button logout=new Button(this);logout.setText(t("退出 Tailscale 登录","Sign out of Tailscale"));content.addView(logout);
  logout.setOnClickListener(v->new AlertDialog.Builder(this).setTitle(title).setMessage(t("退出此线路使用的 Tailscale 身份？共享该身份的线路下次连接时需要重新登录。","Sign out of this line’s Tailscale identity? Lines that share this identity will need to sign in again."))
   .setNegativeButton(t("取消","Cancel"),null).setPositiveButton(t("退出登录","Sign out"),(d,w)->startService(new Intent(this,TunnelService.class).putExtra("line",line).setAction("tailscale-logout"))).show());
  final String[] authURL={""};
  login.setOnClickListener(v->startService(new Intent(this,TunnelService.class).putExtra("line",line).setAction("tailscale-login")));
  browser.setOnClickListener(v->{
   if(!TunnelService.ownsSetup(line)||!Libbox.validateTailscaleAuthURL(authURL[0]))return;
   try{startActivity(new Intent(Intent.ACTION_VIEW,android.net.Uri.parse(authURL[0])));}catch(Exception error){Toast.makeText(this,t("没有可用浏览器，请安装浏览器后重试","No browser is available. Install one and try again."),Toast.LENGTH_LONG).show();}
  });
  nodes.setOnClickListener(v->{
   try{
    if(!TunnelService.ownsSetup(line))return;
    org.json.JSONArray all=new org.json.JSONObject(TunnelService.tailscaleStatus).getJSONArray("exit_nodes");
    java.util.ArrayList<String> names=new java.util.ArrayList<>(),ids=new java.util.ArrayList<>();
    for(int i=0;i<all.length();i++){org.json.JSONObject node=all.getJSONObject(i);if(node.optBoolean("online")){names.add(node.getString("name"));ids.add(node.getString("id"));}}
    if(ids.isEmpty()){Toast.makeText(this,t("没有在线出口，请在 Tailscale 管理端启用出口节点","No exit nodes are online. Enable an exit node in the Tailscale admin console."),Toast.LENGTH_LONG).show();return;}
    new AlertDialog.Builder(this).setTitle(t("在线出口节点","Online exit nodes")).setItems(names.toArray(new String[0]),(d,index)->startService(new Intent(this,TunnelService.class).putExtra("line",line).setAction("tailscale-select").putExtra("node",ids.get(index)))).setNegativeButton(t("取消","Cancel"),null).show();
   }catch(Exception error){Toast.makeText(this,t("节点列表暂不可用，请稍后重试","The node list is unavailable. Try again later."),Toast.LENGTH_LONG).show();}
  });
  AlertDialog dialog=new AlertDialog.Builder(this).setTitle(title).setView(content).setNegativeButton(t("收起","Close"),null)
   .setNeutralButton(t("结束设置","End setup"),(d,w)->startService(new Intent(this,TunnelService.class).putExtra("line",line).setAction("tailscale-end"))).create();
  Runnable update=new Runnable(){@Override public void run(){
   if(!dialog.isShowing())return;
   boolean owned=TunnelService.ownsSetup(line);
   String backend="",device="";authURL[0]="";
   if(owned)try{org.json.JSONObject status=new org.json.JSONObject(TunnelService.tailscaleStatus);device=status.optString("device_name");backend=status.optString("backend_state");authURL[0]=status.optString("auth_url");}catch(Exception ignored){}
   String label=backend.equals("Running")?t("已登录，可选择出口节点","Signed in. Choose an exit node."):backend.equals("NeedsMachineAuth")?t("请在 Tailscale 管理端批准此设备","Approve this device in the Tailscale admin console."):backend.equals("NeedsLogin")?t("等待浏览器登录","Waiting for browser sign-in"):t("正在准备账号连接","Preparing account connection");
   info.setText(owned?(device.isEmpty()?"":device+"\n")+label+"\n"+ServiceText.display(LinesRulesActivity.this,TunnelService.setupMessage):ServiceText.display(LinesRulesActivity.this,TunnelService.state));
   login.setEnabled(owned&&!backend.equals("Running"));browser.setEnabled(owned&&Libbox.validateTailscaleAuthURL(authURL[0]));nodes.setEnabled(owned&&backend.equals("Running"));logout.setEnabled(owned&&backend.equals("Running"));
   dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setEnabled(owned);
   handler.postDelayed(this,500);
  }};
  dialog.setOnShowListener(d->{dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);handler.post(update);});
  dialog.setOnDismissListener(d->{handler.removeCallbacks(update);dialogLine=null;dialogTitle=null;authURL[0]="";reload();});dialog.show();
 }
 private void edit(String id){
  if(TunnelService.active||TunnelService.settingUp){Toast.makeText(this,t("请先断开连接并结束账号设置。","Disconnect and finish account setup first."),Toast.LENGTH_LONG).show();return;}
  if(section==0){LineEditor.open(this,id);}else if(section==1)RuleEditor.open(this,id);
 }
 private View scenarioRow(Entry entry){
  LinearLayout row=new LinearLayout(this);row.setGravity(android.view.Gravity.CENTER_VERTICAL);row.setPaddingRelative(dp(6),dp(6),dp(14),dp(6));row.setMinimumHeight(dp(62));boolean current="selected".equals(entry.details);
  ImageButton use=new ImageButton(this);use.setBackgroundColor(0);use.setImageResource(current?R.drawable.home_checked:R.drawable.home_circle);use.setColorFilter(current?0xff29b663:getColor(R.color.home_card_tertiary));use.setContentDescription((current?t("正在使用：","In use: "):t("使用场景：","Use scenario: "))+entry.title);use.setEnabled(!TunnelService.active&&!TunnelService.settingUp&&!current);row.addView(use,dp(48),dp(48));use.setOnClickListener(view->{try{if(TunnelService.active||TunnelService.settingUp){return;}MobileSelection.get(this).select(entry.id);reload();}catch(Exception failure){Toast.makeText(this,t("未切换，请断开后重试","Not switched. Disconnect and retry."),Toast.LENGTH_LONG).show();}});
  LinearLayout copy=new LinearLayout(this);copy.setOrientation(1);row.addView(copy,new LinearLayout.LayoutParams(0,-2,1));TextView name=new TextView(this);name.setText(entry.title);name.setTextSize(17);name.setTextColor(getColor(R.color.home_card_ink));copy.addView(name);TextView summary=new TextView(this);summary.setText(entry.summary);summary.setTextSize(13);summary.setTextColor(getColor(R.color.home_card_secondary));copy.addView(summary);ImageView arrow=new ImageView(this);arrow.setImageResource(R.drawable.home_chevron);arrow.setColorFilter(getColor(R.color.home_card_tertiary));row.addView(arrow,dp(14),dp(18));row.setFocusable(true);row.setOnClickListener(view->startActivity(new Intent(this,ScenariosActivity.class).putExtra("scene",entry.id)));return row;
 }
 private int lineIcon(String type){switch(type){case "direct":return R.drawable.exit_direct;case "vpn":return R.drawable.line_office;case "tailscale":return R.drawable.line_mesh;default:return R.drawable.line_network;}}
 private View resourceRow(Entry entry,boolean line){
  LinearLayout row=new LinearLayout(this);row.setGravity(android.view.Gravity.CENTER_VERTICAL);row.setMinimumHeight(dp(60));row.setPaddingRelative(dp(16),dp(8),dp(16),dp(8));
  boolean locked=ResourceDeletion.builtInRule(entry.id);ImageView badge=new ImageView(this);badge.setImageResource(line?lineIcon(entry.lineType):locked?R.drawable.rule_lock:entry.enabled?R.drawable.home_checked:R.drawable.home_circle);badge.setColorFilter(line||locked?getColor(R.color.home_card_accent):entry.enabled?0xff29b663:getColor(R.color.home_card_tertiary));badge.setContentDescription(line?entry.summary:locked?t("内建规则","Built-in rule"):entry.enabled?t("已启用","Enabled"):t("已停用","Disabled"));row.addView(badge,dp(21),dp(21));
  LinearLayout copy=new LinearLayout(this);copy.setOrientation(LinearLayout.VERTICAL);copy.setPaddingRelative(dp(12),0,dp(8),0);row.addView(copy,new LinearLayout.LayoutParams(0,-2,1));TextView title=new TextView(this);title.setText(entry.title);title.setTextSize(17);title.setTextColor(getColor(R.color.home_card_ink));copy.addView(title);TextView summary=new TextView(this);summary.setText(entry.summary);summary.setTextSize(13);summary.setTextColor(getColor(R.color.home_card_secondary));copy.addView(summary);
  if(line&&!entry.enabled){TextView off=new TextView(this);off.setText(t("停用","Off"));off.setTextSize(13);off.setTextColor(getColor(R.color.home_card_secondary));off.setPaddingRelative(0,0,dp(6),0);row.addView(off);}
  ImageView arrow=new ImageView(this);arrow.setImageResource(R.drawable.home_chevron);arrow.setColorFilter(getColor(R.color.home_card_tertiary));row.addView(arrow,dp(12),dp(16));return row;
 }
 private View wrap(Entry entry, View face){
  face.setOnClickListener(view->{if(revealed!=null){revealed.setOpen(false);return;}if(section==2){startActivity(new Intent(this,ScenariosActivity.class).putExtra("scene",entry.id));}else if(TunnelService.active||TunnelService.settingUp){showDetails(entry);}else edit(entry.id);});
  if(TunnelService.active||TunnelService.settingUp||section==0&&entry.id.equals("direct")||section==1&&ResourceDeletion.builtInRule(entry.id))return face;
  return new SwipeRow(face,entry);
 }
 private final class SwipeRow extends FrameLayout {
  final View face; final ImageButton trash; final int width=dp(72),slop=android.view.ViewConfiguration.get(LinesRulesActivity.this).getScaledTouchSlop();float downX,downY,start;boolean dragging;
  SwipeRow(View foreground,Entry entry){super(LinesRulesActivity.this);face=foreground;trash=new ImageButton(getContext());trash.setImageResource(R.drawable.account_remove);trash.setBackgroundColor(getColor(R.color.home_card_accent));trash.setContentDescription(t("删除：","Delete: ")+entry.title);trash.setVisibility(INVISIBLE);addView(trash,new FrameLayout.LayoutParams(width,-1,android.view.Gravity.RIGHT));face.setBackgroundColor(getColor(R.color.home_card_surface));addView(face,new FrameLayout.LayoutParams(-1,-2));final int tab=section;
   trash.setOnClickListener(view->{trash.setEnabled(false);setOpen(false);ResourceDeletion.delete(LinesRulesActivity.this,tab,entry.id);});face.setOnLongClickListener(view->{setOpen(true);return true;});
  }
  void setOpen(boolean open){if(open&&revealed!=null&&revealed!=this){revealed.setOpen(false);}if(open){revealed=this;}else if(revealed==this){revealed=null;}trash.setVisibility(VISIBLE);face.animate().translationX(open?-width:0).setDuration(150).withEndAction(()->{if(revealed!=this)trash.setVisibility(INVISIBLE);}).start();}
  @Override public boolean onInterceptTouchEvent(android.view.MotionEvent event){switch(event.getActionMasked()){
   case android.view.MotionEvent.ACTION_DOWN: downX=event.getX();downY=event.getY();start=face.getTranslationX();dragging=false;if(revealed!=null&&revealed!=this){revealed.setOpen(false);}break;
   case android.view.MotionEvent.ACTION_MOVE:float delta=event.getX()-downX;if(Math.abs(delta)>slop&&Math.abs(delta)>Math.abs(event.getY()-downY)*1.25&&(delta<0||start<0)){getParent().requestDisallowInterceptTouchEvent(true);dragging=true;face.animate().cancel();trash.setVisibility(VISIBLE);return true;}break;
  }return false;}
  @Override public boolean onTouchEvent(android.view.MotionEvent event){if(!dragging){return super.onTouchEvent(event);}float shift=Math.max(-width,Math.min(0,start+event.getX()-downX));if(event.getActionMasked()==android.view.MotionEvent.ACTION_MOVE){face.setTranslationX(shift);}else if(event.getActionMasked()==android.view.MotionEvent.ACTION_UP||event.getActionMasked()==android.view.MotionEvent.ACTION_CANCEL){dragging=false;setOpen(event.getActionMasked()!=android.view.MotionEvent.ACTION_CANCEL&&shift< -width/2f);getParent().requestDisallowInterceptTouchEvent(false);}return true;}
 }
 private void render(){
  revealed=null;
  String heading=t(ZH[section],EN[section]);ArrayList<Entry> rows=snapshot==null?new ArrayList<>():snapshot.get(section);
  status.setText(snapshot==null?(failed?t("无法读取配置库。","Could not read the profile library."):t("正在读取配置…","Reading configuration…")):rows.isEmpty()?t("暂无"+heading,"No "+heading.toLowerCase(java.util.Locale.ROOT)):heading+" · "+rows.size()+(section<2?t(" · 点按查看详情"," · Tap for details"):""));
  boolean rules=section==1;
  status.setGravity(android.view.Gravity.CENTER);status.setVisibility(rows.isEmpty()?View.VISIBLE:View.GONE);
  list.setVisibility(rows.isEmpty()?View.GONE:View.VISIBLE);LinearLayout.LayoutParams layout=new LinearLayout.LayoutParams(-1,-2);layout.topMargin=rows.isEmpty()?0:dp(12);list.setLayoutParams(layout);
  list.setDividerHeight(rules?1:dp(1));
  list.setAdapter(new ArrayAdapter<Entry>(this,android.R.layout.simple_list_item_2,android.R.id.text1,rows){
   @Override public View getView(int position,View recycled,android.view.ViewGroup parent){
    Entry entry=getItem(position);return section==2?wrap(entry,scenarioRow(entry)):wrap(entry,resourceRow(entry,section==0));
   }
   @Override public boolean areAllItemsEnabled(){return true;}
   @Override public boolean isEnabled(int position){return true;}
  });
  actions.removeAllViews();if(failed)form.action(actions,t("重试","Retry"),this::reload);
  add.setVisibility(View.VISIBLE);add.setEnabled(snapshot!=null&&!TunnelService.active&&!TunnelService.settingUp);add.setContentDescription(section==0?t("添加线路","Add line"):section==1?t("添加规则","Add rule"):t("新建场景","New scenario"));
  add.setOnClickListener(view->{if(section==2){ScenariosActivity.addScenario(this);}else edit(null);});


  actions.setVisibility(actions.getChildCount()==0?View.GONE:View.VISIBLE);((View)((LinearLayout)actions.getParent()).getChildAt(((LinearLayout)actions.getParent()).indexOfChild(actions)-1)).setVisibility(actions.getVisibility());
 }
}
