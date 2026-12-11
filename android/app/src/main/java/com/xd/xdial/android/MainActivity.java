package com.xd.xdial.android;

import android.app.*;
import android.os.*;
import android.content.*;
import android.net.VpnService;
import android.view.*;
import android.widget.*;
import libbox.Libbox;

public final class MainActivity extends LocalizedActivity {
 private TextView status;
 private TextView diagnostics;
 private LinearLayout home,settings;
 private ConnectionAlertSettings alertSettings;
 private ScrollView scroll;
 private LinearLayout settingsBar;
 private DialView dial;
 private Switch automatic;
 private LinearLayout scenarios;
 private TextView chosenScenario,selectionNote,disclosureLabel,disclosureChevron;
 private TextView disclosureText(LinearLayout parent,int size,int color,boolean emphasis){
  TextView text=new TextView(this);text.setTextSize(size);text.setTextColor(color);if(emphasis)text.setTypeface(android.graphics.Typeface.create("sans-serif-medium",0));
  LinearLayout.LayoutParams params=new LinearLayout.LayoutParams(-2,-2);if(parent.getChildCount()>0){params.topMargin=dp(8);}parent.addView(text,params);return text;
 }
 private LinearLayout scenarioDisclosure(LinearLayout parent,boolean dark){
  int secondary=dark?0xffb7c2c4:0xff606d70,accent=dark?0xffaccdd0:0xff405e69;
  LinearLayout panel=new LinearLayout(this);panel.setOrientation(1);panel.setPadding(dp(16),dp(16),dp(16),dp(16));panel.setBackground(new android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf(0x22356f73),HomeCard.shape(dark?0xff263237:0xffffffff,dp(22)),null));
  LinearLayout.LayoutParams params=new LinearLayout.LayoutParams(-1,-2);params.topMargin=dp(10);parent.addView(panel,params);
  disclosureText(panel,13,secondary,false).setText(t("当前选择","Current selection"));chosenScenario=disclosureText(panel,17,dark?0xffeef3f4:0xff202e33,true);selectionNote=disclosureText(panel,14,secondary,false);
  LinearLayout foot=new LinearLayout(this);foot.setGravity(Gravity.CENTER_VERTICAL);LinearLayout.LayoutParams footer=new LinearLayout.LayoutParams(-1,-2);footer.topMargin=dp(8);panel.addView(foot,footer);disclosureLabel=disclosureText(foot,14,accent,true);disclosureLabel.setLayoutParams(new LinearLayout.LayoutParams(0,-2,1));disclosureChevron=disclosureText(foot,16,accent,true);disclosureChevron.setLayoutParams(new LinearLayout.LayoutParams(-2,-2));
  panel.setFocusable(true);panel.setOnClickListener(view->{expanded=!expanded;refreshSelection();});return panel;
 }
 private LinearLayout cards;
 private LinearLayout homeAccounts,settingsAccounts,settingsAccountSection;
 private boolean expanded;
 private Button card(LinearLayout container,String label,Runnable action){
  Button row=new Button(this);row.setAllCaps(false);row.setText(label);row.setGravity(Gravity.START|Gravity.CENTER_VERTICAL);row.setPadding(dp(18),dp(12),dp(18),dp(12));
  android.graphics.drawable.GradientDrawable surface=new android.graphics.drawable.GradientDrawable();surface.setCornerRadius(dp(18));surface.setColor((getResources().getConfiguration().uiMode&48)==32?0xff243434:0xffedf4f3);
  row.setBackground(new android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf(0x30356f73),surface,null));LinearLayout.LayoutParams params=new LinearLayout.LayoutParams(-1,-2);params.topMargin=dp(6);container.addView(row,params);row.setOnClickListener(v->action.run());return row;
 }
 private TextView section(String label){TextView view=new TextView(this);view.setText(label);view.setTextSize(18);view.setTypeface(null,1);view.setPadding(0,dp(14),0,dp(4));return view;}
 private boolean refreshingSelection;
 private boolean connectAfterLocation;
 private boolean connectOnLaunch;
 private Chronometer duration; private TextView hint; private Button importCard;
 private final HomeTraffic traffic=new HomeTraffic();
 private TextView rate;
 private boolean companySeed; private Button signIn,problemCard;
 private HomeProblem dismissedProblem;
 private TextView emptyNote;
 private String requiredAccount="",requiredName="";
 /** VPN accounts the scenario's routes can use, default first; decided by the Go core. */
 private static org.json.JSONObject scenarioAccounts(String profile,String scenario)throws Exception{return VpnAccounts.forScenario(profile,scenario);}
 private Button removeVpn;
 private boolean reviewingVpnRemoval;
 private void updateVpnRemoval(boolean report){
  SystemVpnSettings.Grant grant=SystemVpnSettings.grant(this);
  removeVpn.setVisibility(grant==SystemVpnSettings.Grant.NOT_ALLOWED?View.GONE:View.VISIBLE);
  if(!report)return;
  boolean removed=grant==SystemVpnSettings.Grant.NOT_ALLOWED;
  String title=removed?t("VPN 授权已移除","VPN permission removed"):grant==SystemVpnSettings.Grant.ALLOWED?t("未移除","Not removed"):t("无法确认移除结果","Removal not confirmed");
  String message=removed?t("下次连接时，系统会再次请求授权。XDial 里的配置和账号已保留。","Android will ask for permission again on the next connection. Your XDial configuration and account are kept."):grant==SystemVpnSettings.Grant.ALLOWED?t("系统仍允许 XDial 建立 VPN。","Android still allows XDial to establish a VPN."):t("请在系统 VPN 设置中查看 XDial 是否仍在列表里。","Check whether XDial is still listed in system VPN settings.");
  new AlertDialog.Builder(this).setTitle(title).setMessage(message).setPositiveButton(android.R.string.ok,null).show();
 }
 private boolean canRemoveVpn(){return !TunnelService.active && !TunnelService.settingUp;}
 private void confirmVpnRemoval(){
  if(!canRemoveVpn())return;
  new AlertDialog.Builder(this).setTitle(t("移除系统 VPN 配置？","Remove the system VPN profile?"))
   .setMessage(t("在系统 VPN 设置中，点 XDial 旁的设置按钮，选择「移除 VPN」（也可能叫「忘记 VPN」或「删除」）。这不会移除 XDial 里的账号、线路或场景；下次连接时，系统会再次请求授权。","In system VPN settings, open the settings next to XDial and choose Remove VPN, Forget VPN or Delete. Your XDial account, lines and scenarios are kept. Android will ask for permission again the next time you connect."))
   .setNegativeButton(t("取消","Cancel"),null).setPositiveButton(t("前往系统设置","Open VPN Settings"),(dialog,which)->{if(canRemoveVpn())reviewingVpnRemoval=SystemVpnSettings.open(this);}).show();
 }
 private void renderHero(){
  if(removeVpn!=null){boolean enabled=canRemoveVpn();removeVpn.setEnabled(enabled);removeVpn.setAlpha(enabled?1f:.45f);}
  boolean active=TunnelService.active,ready=active&&TunnelService.connectedSince!=0,needsLogin=!active&&!requiredAccount.isEmpty(),setup=TunnelService.settingUp;
  HomeProblem issue=TunnelService.homeProblem;boolean showProblem=!active&&issue!=null&&issue!=dismissedProblem;problemCard.setVisibility(showProblem?View.VISIBLE:View.GONE);if(showProblem)problemCard.setText(issue.title(this)+t("  ·  查看详情  ›","  ·  View details  ›"));
  dial.show(setup||showProblem?DialView.Phase.ATTENTION:ready?DialView.Phase.CONNECTED:active?DialView.Phase.WORKING:DialView.Phase.IDLE,setup?t("取消 Tailscale 设置","Cancel Tailscale setup"):ready?t("断开连接","Disconnect"):active?t("取消连接","Cancel connection"):needsLogin?t("登录","Sign in to ")+requiredName:t("连接","Connect"));
  status.setText(setup?t("正在设置 Tailscale","Setting up Tailscale"):needsLogin&&"未连接".equals(TunnelService.state)?t("还没登录","Not signed in"):ServiceText.display(this,TunnelService.state));
  if(needsLogin){hint.setText(companySeed?t("登录公司账号后就能连接","Sign in to your company account to connect"):t("登录账号后就能连接","Sign in to your account to connect"));}signIn.setVisibility(needsLogin?View.VISIBLE:View.GONE);if(needsLogin)signIn.setText(t("登录","Sign in to ")+requiredName);
  rate.setVisibility(ready?View.VISIBLE:View.GONE);if(ready&&home.getVisibility()==View.VISIBLE){rate.setText(traffic.sample(this,TunnelService.connectedSince));}else traffic.reset();
 }
 private void syncDuration(){long since=TunnelService.connectedSince;hint.setVisibility(since==0?View.VISIBLE:View.GONE);hint.setText(TunnelService.active?t("轻点拨盘取消","Tap the dial to cancel"):t("轻点拨盘连接","Tap the dial to connect"));if(since==0){duration.stop();duration.setVisibility(View.GONE);}else if(duration.getVisibility()!=View.VISIBLE||duration.getBase()!=since){duration.setBase(since);duration.setVisibility(View.VISIBLE);duration.start();}}
 private void option(SettingsForm form,LinearLayout layout,String label,String key){Switch control=form.toggle(layout,label);control.setChecked(ConnectionOptions.enabled(this,key));control.setOnCheckedChangeListener((button,checked)->ConnectionOptions.set(this,key,checked));}
 private boolean lastActive;
 private long lastSelectionRevision;
 private TextView connectionStatus;
 private String lastConnectionState="";
 private final Handler handler = new Handler();
 private final Runnable refresh = new Runnable() { @Override public void run() { syncDuration(); diagnostics.setText((ServiceText.display(MainActivity.this,TunnelService.surveyResult)+"\n"+ServiceText.display(MainActivity.this,TunnelService.probeResult)).trim()); if(lastActive!=TunnelService.active||lastSelectionRevision!=TunnelService.selectionRevision||!lastConnectionState.equals(TunnelService.state)){lastSelectionRevision=TunnelService.selectionRevision;lastActive=TunnelService.active;lastConnectionState=TunnelService.state;connectionStatus.setText(ServiceText.display(MainActivity.this,lastConnectionState));refreshSelection();}renderHero();handler.postDelayed(this, 500); } };
 @Override public void onCreate(Bundle saved) {
  super.onCreate(saved);
  reviewingVpnRemoval=saved!=null&&saved.getBoolean("reviewingVpnRemoval");
  connectOnLaunch=saved==null&&Intent.ACTION_MAIN.equals(getIntent().getAction())&&getIntent().hasCategory(Intent.CATEGORY_LAUNCHER)&&ConnectionOptions.enabled(this,ConnectionOptions.OPEN);
  scroll=new ScrollView(this);scroll.setFillViewport(true);
  LinearLayout layout = new LinearLayout(this); layout.setOrientation(1);layout.setPadding(dp(20),dp(20),dp(20),dp(24));scroll.addView(layout);
  LinearLayout screen=new LinearLayout(this);screen.setOrientation(LinearLayout.VERTICAL);settingsBar=new LinearLayout(this);settingsBar.setOrientation(LinearLayout.VERTICAL);settingsBar.setPaddingRelative(dp(16),0,dp(16),0);screen.addView(settingsBar);screen.addView(scroll,new LinearLayout.LayoutParams(-1,0,1));
  screen.setOnApplyWindowInsetsListener((view,insets)->{if(Build.VERSION.SDK_INT>=30){android.graphics.Insets bars=insets.getInsets(WindowInsets.Type.systemBars());view.setPadding(bars.left,bars.top,bars.right,bars.bottom);}else{view.setPadding(insets.getSystemWindowInsetLeft(),insets.getSystemWindowInsetTop(),insets.getSystemWindowInsetRight(),insets.getSystemWindowInsetBottom());}return insets;});
  boolean dark=(getResources().getConfiguration().uiMode&48)==32;scroll.setBackground(new android.graphics.drawable.GradientDrawable(android.graphics.drawable.GradientDrawable.Orientation.TOP_BOTTOM,dark?new int[]{0xff1d292d,0xff182125}:new int[]{0xffcfd8dc,0xffe9edef,0xffe9edef}));home=new LinearLayout(this);home.setOrientation(1);layout.addView(home);
  settings=new LinearLayout(this);settings.setOrientation(1);layout.addView(settings);
  LinearLayout header=new LinearLayout(this);header.setGravity(Gravity.CENTER_VERTICAL);home.addView(header);
  TextView title = new TextView(this); title.setText("XDial"); title.setTextSize(22);header.addView(title,new LinearLayout.LayoutParams(0,-2,1));
  ImageButton preferences=new ImageButton(this);preferences.setImageResource(R.drawable.home_settings);preferences.setScaleType(ImageView.ScaleType.CENTER);preferences.setContentDescription(t("设置","Settings"));preferences.setTooltipText(t("设置","Settings"));header.addView(preferences,new LinearLayout.LayoutParams(dp(48),dp(48)));preferences.setOnClickListener(v->showSettings(true));
  preferences.setBackground(new android.graphics.drawable.InsetDrawable(new android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf(0x223f5c69),HomeCard.shape(getColor(R.color.home_card_surface),dp(18)),null),dp(6)));title.setTypeface(null,1);title.setTextColor(getColor(R.color.home_card_ink));
  HomeColumns columns=new HomeColumns(this);LinearLayout.LayoutParams bounds=new LinearLayout.LayoutParams(-1,-2);bounds.gravity=Gravity.CENTER_HORIZONTAL;home.addView(columns,bounds);LinearLayout hero=columns.connection,choices=columns.scenarios;
  status = new TextView(this); status.setTextSize(30);status.setTypeface(null,1);status.setGravity(Gravity.CENTER);
  dial = new DialView(this);
  LinearLayout.LayoutParams wheel=new LinearLayout.LayoutParams(-1,dp(Math.max(172,Math.min(250,(int)(getResources().getConfiguration().screenHeightDp*.30)))));wheel.topMargin=dp(20);wheel.bottomMargin=dp(10);hero.addView(dial,wheel);hero.addView(status);
  hint=new TextView(this);hint.setGravity(Gravity.CENTER);hint.setTextSize(15);hint.setPadding(0,dp(6),0,0);hint.setTextColor(getColor(R.color.home_card_secondary));hero.addView(hint);duration=new Chronometer(this);duration.setGravity(Gravity.CENTER);duration.setVisibility(View.GONE);hero.addView(duration);
  dial.setOnClickListener(v -> {
   if (TunnelService.active) { dial.actionStarted();startService(new Intent(this,TunnelService.class).setAction("stop")); return; }
   if(!requiredAccount.isEmpty()){accountPage(requiredAccount);return;}
   Intent consent = VpnService.prepare(this);
   if (consent != null) startActivityForResult(consent, 1); else connect();
  });
  FrameLayout accessory=new FrameLayout(this);hero.addView(accessory,new LinearLayout.LayoutParams(-1,dp(70)));rate=new TextView(this);rate.setGravity(Gravity.CENTER);rate.setTypeface(android.graphics.Typeface.MONOSPACE);rate.setPadding(dp(16),0,dp(16),0);rate.setBackground(HomeCard.shape(dark?0xff344247:0xfffafcfc,dp(24)));rate.setVisibility(View.GONE);accessory.addView(rate,new FrameLayout.LayoutParams(-2,dp(38),Gravity.CENTER));signIn=new Button(this);signIn.setAllCaps(false);signIn.setTextSize(17);signIn.setTypeface(android.graphics.Typeface.create("sans-serif-medium",0));signIn.setTextColor(getColor(R.color.home_card_surface));signIn.setStateListAnimator(null);signIn.setBackgroundTintList(null);signIn.setBackground(new android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf(0x33ffffff),HomeCard.shape(getColor(R.color.home_card_accent),dp(16)),null));signIn.setVisibility(View.GONE);signIn.setOnClickListener(view->{if(!requiredAccount.isEmpty())accountPage(requiredAccount);});accessory.addView(signIn,new FrameLayout.LayoutParams(-1,dp(54),Gravity.CENTER));
  problemCard=card(hero,t("连接问题  ›","Connection problem  ›"),()->{HomeProblem issue=TunnelService.homeProblem;if(issue!=null)new AlertDialog.Builder(this).setTitle(issue.title(this)).setMessage(issue.detail(this)).setNegativeButton(t("知道了","Got it"),(dialog,which)->{dismissedProblem=issue;renderHero();}).setPositiveButton(t("再试一次","Try again"),(dialog,which)->{if(!TunnelService.active)dial.performClick();}).show();});problemCard.setVisibility(View.GONE);
  LinearLayout routing=new LinearLayout(this);routing.setGravity(Gravity.CENTER_VERTICAL);LinearLayout.LayoutParams routeParams=new LinearLayout.LayoutParams(-1,-2);choices.addView(routing,routeParams);routing.addView(section(t("上网方式","Routing")),new LinearLayout.LayoutParams(0,-2,1));
  automatic=new Switch(this);automatic.setTextSize(14);automatic.setText(t("自动","Auto"));routing.addView(automatic);
  scenarios=scenarioDisclosure(choices,dark);cards=new LinearLayout(this);cards.setOrientation(1);choices.addView(cards);
  emptyNote=section(t("还没有场景","No scenarios yet"));choices.addView(emptyNote);
  importCard=card(choices,t("导入场景与配置  ›","Import scenarios and configuration  ›"),()->startActivity(new Intent(this,ProfileSourcesActivity.class)));choices.addView(section(t("账号","Account")));homeAccounts=accountGroup(choices);
  SettingsForm form=new SettingsForm(settings,dark);
  int settingsSurface=dark?0xff192226:0xffe9edef;screen.setBackgroundColor(settingsSurface);settingsBar.setBackgroundColor(settingsSurface);
  new SettingsForm(settingsBar,dark).header(t("设置","Settings"),t("完成","Done"),()->showSettings(false));
  settingsAccountSection=accountGroup(settings);
  settingsAccounts=new SettingsForm(settingsAccountSection,dark).group(t("账号","Account"));
  automatic.setChecked(true);
  automatic.setOnCheckedChangeListener((button,enabled)->{
   if(refreshingSelection)return;
   try {MobileSelection.get(this).automatic(enabled);TunnelService.homeObservation="";expanded=false;refreshSelection();
    if(enabled && checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION)!=android.content.pm.PackageManager.PERMISSION_GRANTED)
     requestLocation();
   } catch(Exception e){Toast.makeText(this,t("请先导入配置，连接期间不能改变选择","Import a configuration first. You cannot change the selection while connected."),Toast.LENGTH_SHORT).show();refreshSelection();}
  });
  LinearLayout connection=form.group(t("连接","Connection"));option(form,connection,t("打开 XDial 后自动连接","Connect when XDial opens"),ConnectionOptions.OPEN);option(form,connection,t("掉线后自动重连","Reconnect after a drop"),ConnectionOptions.RETRY);option(form,connection,t("换网络后自动连回","Reconnect when the network changes"),ConnectionOptions.HANDOVER);connectionStatus=form.status(connection,t("当前状态","Status"));connectionStatus.setText(ServiceText.display(this,TunnelService.state));form.foot(t("开启「打开 XDial 后自动连接」时，打开应用会连接一次。开启「换网络后自动连回」时，首次连接遇到断网或超时，会在网络恢复后重试。手动断开会取消重连；切到后台再回来也不会重新连接。","With connect on open enabled, XDial connects once when it opens. With network-change reconnect enabled, if the first connection loses network access or times out, XDial retries when the network recovers. Disconnecting manually cancels the retry; returning to the app does not reconnect."));
  alertSettings=new ConnectionAlertSettings(this,form);

  LinearLayout advanced=form.group(t("高级","Advanced"));


  form.icon(advanced,t("线路与规则","Lines & Rules"),R.drawable.settings_sliders,true,()->startActivity(new Intent(this,LinesRulesActivity.class)));
  form.icon(advanced,t("导出配置","Export Configuration"),R.drawable.settings_transfer_out,false,()->startActivity(new Intent(this,ProfileSourcesActivity.class).putExtra("transfer","export")));
  form.icon(advanced,t("导入配置","Import Configuration"),R.drawable.settings_transfer_in,false,()->startActivity(new Intent(this,ProfileSourcesActivity.class).putExtra("transfer","import")));
  form.foot(t("一般不用改。导出的文件不含账号和密码。","You rarely need these. Exports never include accounts or passwords."));
  Runnable openPolicy=()->{try{startActivity(new Intent(Intent.ACTION_VIEW,android.net.Uri.parse("https://xindong.github.io/XDial/privacy/")));}catch(android.content.ActivityNotFoundException unavailable){Toast.makeText(this,t("未找到可打开隐私政策的浏览器","No browser is available to open the privacy policy."),Toast.LENGTH_LONG).show();}};
  LinearLayout help=form.group(t("帮助","Help"));form.icon(help,t("诊断信息","Diagnostics"),R.drawable.settings_diagnostics,true,()->SettingsHelp.showDiagnostics(this,this::connectionChecks));form.icon(help,getString(R.string.hh_privacy),R.drawable.settings_hand,false,()->SettingsHelp.showPrivacy(this,t("阅读完整隐私政策","Read the full privacy policy"),openPolicy));
  diagnostics=new TextView(this){@Override protected void onTextChanged(CharSequence text,int start,int before,int count){super.onTextChanged(text,start,before,count);setVisibility(text==null||text.length()==0?View.GONE:View.VISIBLE);}};diagnostics.setPadding(dp(16),0,dp(16),0);help.addView(diagnostics);
  form.icon(help,t("隐私政策","Privacy policy"),R.drawable.settings_doc,false,openPolicy);

  String language=AppLanguage.choice(this);form.detail(help,t("语言","Language"),"system".equals(language)?t("跟随系统","System"):"en".equals(language)?"English":"简体中文",R.drawable.settings_globe,this::chooseLanguage);
  try{android.content.pm.PackageInfo info=getPackageManager().getPackageInfo(getPackageName(),0);form.detail(help,t("版本","Version"),info.versionName+" ("+info.versionCode+")",R.drawable.settings_info,null);}catch(android.content.pm.PackageManager.NameNotFoundException ignored){}
  form.foot(t("连接后可验证 DNS 和 HTTPS。系统 VPN 授权与通知由 Android 管理。","Connect to check DNS and HTTPS. Android manages VPN permission and notifications."));
  LinearLayout maintenance=form.group("");
  removeVpn=form.icon(maintenance,t("移除系统 VPN 配置","Remove System VPN Profile"),R.drawable.account_remove,false,this::confirmVpnRemoval);
  removeVpn.setTextColor(0xffcb3732);removeVpn.getCompoundDrawablesRelative()[0].setTint(0xffcb3732);
  Button reset=form.icon(maintenance,t("恢复默认配置","Restore defaults"),R.drawable.settings_restore,false,()->{if(TunnelService.active||TunnelService.settingUp){Toast.makeText(this,t("请先断开连接","Disconnect first"),Toast.LENGTH_LONG).show();return;}new AlertDialog.Builder(this).setTitle(t("恢复默认配置？","Restore defaults?" )).setMessage(CompanySeed.bundled(this)?t("线路、规则和场景会回到公司默认配置，账号需要重新登录。无法撤销。","Lines, rules and scenarios return to the company defaults. You will need to sign in again. This cannot be undone."):t("线路、规则和场景会被清空，回到初始状态。无法撤销。","Lines, rules and scenarios are cleared back to the initial state. This cannot be undone.")).setNegativeButton(t("取消","Cancel"),null).setPositiveButton(t("恢复","Restore"),(dialog,which)->{try{new ProfileStore(this).restoreDefaults();refreshSelection();}catch(Exception error){Toast.makeText(this,t("未恢复，原配置保留","Restore failed. Your configuration is unchanged."),Toast.LENGTH_LONG).show();}}).show();});reset.setTextColor(0xffcb3732);form.foot(CompanySeed.bundled(this)?t("恢复后使用公司预置的线路和场景，账号需要重新登录。","Restoring uses company defaults. You will need to sign in again."):t("恢复后清空线路、规则和场景，回到初始状态。","Restoring clears lines, rules and scenarios back to the initial state."));
  setContentView(screen);
  if(saved!=null){homeOffset=saved.getInt("homeOffset");settingsOffset=saved.getInt("settingsOffset");}
  expanded=saved!=null&&saved.getBoolean("expanded");displaySettings(saved!=null&&saved.getBoolean("settings"));
 }
 private void connectionChecks(){if(!TunnelService.active){Toast.makeText(this,t("请先连接，再运行连接检查。离线也可以查看诊断信息。","Connect before running checks. You can still view diagnostics offline."),Toast.LENGTH_LONG).show();return;}new AlertDialog.Builder(this).setTitle(t("连接检查工具","Connection checks")).setItems(new String[]{t("记录运行计数","Record runtime counters"),t("验证 DNS 与 HTTPS","Check DNS and HTTPS"),t("验证安全存储","Check secure storage")},(d,index)->{if(TunnelService.active)startService(new Intent(this,TunnelService.class).setAction(index==0?"diagnose":index==1?"probe":"identity-test"));}).show();}
 private String t(String zh,String en){return AppLanguage.english(this)?en:zh;}
 private void chooseLanguage(){
  String[] values={"en","zh","system"};String current=AppLanguage.choice(this);
  String[] labels={"English","简体中文",t("跟随系统","System")};
  new AlertDialog.Builder(this).setTitle(t("语言","Language")).setSingleChoiceItems(labels,java.util.Arrays.asList(values).indexOf(current),(dialog,index)->{
   dialog.dismiss();if(!values[index].equals(current)){AppLanguage.set(this,values[index]);recreate();}
  }).setNegativeButton(t("取消","Cancel"),null).show();
 }
 private int homeOffset,settingsOffset;
 private void showSettings(boolean opened){
  if(opened==(settings.getVisibility()==View.VISIBLE))return;
  if(opened){homeOffset=scroll.getScrollY();}else settingsOffset=scroll.getScrollY();
  displaySettings(opened);
 }
 private void displaySettings(boolean opened){
  settingsBar.setVisibility(opened?View.VISIBLE:View.GONE);
  if(opened)updateVpnRemoval(false);
  LinearLayout page=(LinearLayout)settings.getParent();int inset=dp(opened?16:20);page.setPadding(inset,dp(opened?8:20),inset,dp(24));boolean night=(getResources().getConfiguration().uiMode&48)==32;page.setBackgroundColor(opened?(night?0xff192226:0xffe9edef):android.graphics.Color.TRANSPARENT);
  home.setVisibility(opened?View.GONE:View.VISIBLE);settings.setVisibility(opened?View.VISIBLE:View.GONE);
  scroll.getViewTreeObserver().addOnPreDrawListener(new ViewTreeObserver.OnPreDrawListener(){@Override public boolean onPreDraw(){
   scroll.getViewTreeObserver().removeOnPreDrawListener(this);
   if(opened==(settings.getVisibility()==View.VISIBLE)){scroll.scrollTo(0,opened?settingsOffset:homeOffset);}return true;
  }});
 }
 @Override public void onBackPressed(){if(settings.getVisibility()==View.VISIBLE){showSettings(false);}else super.onBackPressed();}
 @Override protected void onSaveInstanceState(Bundle out){super.onSaveInstanceState(out);out.putBoolean("reviewingVpnRemoval",reviewingVpnRemoval);boolean opened=settings.getVisibility()==View.VISIBLE;out.putBoolean("settings",opened);out.putInt("homeOffset",opened?homeOffset:scroll.getScrollY());out.putInt("settingsOffset",opened?scroll.getScrollY():settingsOffset);out.putBoolean("expanded",expanded);}
 private int dp(int value){return Math.round(value*getResources().getDisplayMetrics().density);}
 private String join(org.json.JSONArray values,String separator)throws Exception{
  StringBuilder result=new StringBuilder();for(int i=0;i<values.length();i++){if(i>0)result.append(separator);result.append(values.getString(i));}return result.toString();
 }
 private void requestLocation() { requestPermissions(new String[]{android.Manifest.permission.ACCESS_COARSE_LOCATION,android.Manifest.permission.ACCESS_FINE_LOCATION},2); }
 private boolean locationAvailable(){return checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION)==android.content.pm.PackageManager.PERMISSION_GRANTED && (Build.VERSION.SDK_INT>=28?((android.location.LocationManager)getSystemService(LOCATION_SERVICE)).isLocationEnabled():android.provider.Settings.Secure.getInt(getContentResolver(),android.provider.Settings.Secure.LOCATION_MODE,0)!=0);}
 private void startConnection(){dial.actionStarted();startForegroundService(new Intent(this,TunnelService.class));}
 private void connect() {
  try {
   if(MobileSelection.get(this).snapshot().getBoolean("automatic") && !locationAvailable()) {
    if(checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION)!=android.content.pm.PackageManager.PERMISSION_GRANTED){connectAfterLocation=true;requestLocation();}
    else confirmWithoutWifi();
    return;
   }
   startConnection();
  }catch(Exception error){Toast.makeText(this,t("请先选择有效配置","Select a valid configuration first."),Toast.LENGTH_LONG).show();}
 }
 private void confirmWithoutWifi(){new AlertDialog.Builder(this).setTitle(t("Wi-Fi 自动选择不可用","Automatic Wi-Fi selection is unavailable")).setMessage(t("读取 Wi-Fi 名称需要精确位置权限和系统定位开关。继续后只能按地区判断；也可以返回设置权限或手动选择场景。","Reading Wi-Fi names requires precise location permission and Location turned on. Continue to select by region only, or go back to change permissions or choose a scenario manually."))
  .setNegativeButton(t("返回","Go back"),null).setPositiveButton(t("仅按地区继续","Continue by region only"),(d,w)->startConnection()).show();}
 @Override public void onRequestPermissionsResult(int request,String[] permissions,int[] results){super.onRequestPermissionsResult(request,permissions,results);if(request==ConnectionAlertSettings.PERMISSION_REQUEST){alertSettings.refresh();return;}if(request==2){refreshSelection();if(connectAfterLocation){connectAfterLocation=false;if(locationAvailable()){startConnection();}else confirmWithoutWifi();}}}
 @Override protected void onActivityResult(int request,int result,Intent data) { super.onActivityResult(request,result,data); if(request==1 && result==RESULT_OK) connect(); }
 private void chooseScenario() {
  if(TunnelService.settingUp){Toast.makeText(this,t("请先结束账号设置","Finish account setup first."),Toast.LENGTH_SHORT).show();return;}
  try {
   MobileSelection selection=MobileSelection.get(this);
   org.json.JSONObject state=selection.snapshot();org.json.JSONArray choices=state.getJSONArray("choices");
   String[] names=new String[choices.length()];String[] ids=new String[choices.length()];int selected=-1;
   for(int i=0;i<choices.length();i++){org.json.JSONObject choice=choices.getJSONObject(i);names[i]=choice.getString("name");ids[i]=choice.getString("id");if(ids[i].equals(state.getString("selected")))selected=i;}
   new AlertDialog.Builder(this).setTitle(t("场景","Scenarios")).setSingleChoiceItems(names,selected,(d,index)->{
    try {
     if(TunnelService.active)startService(new Intent(this,TunnelService.class).setAction("switch-scenario").putExtra("scenario",ids[index]));
     else{selection.select(ids[index]);refreshSelection();Toast.makeText(this,t("场景已选择","Scenario selected"),Toast.LENGTH_SHORT).show();}
     d.dismiss();
    }
    catch(Exception e){Toast.makeText(this,t("无法保存场景，原配置保留","Could not save the scenario. Your configuration is unchanged."),Toast.LENGTH_LONG).show();}
   }).setNegativeButton(t("取消","Cancel"),null).show();
  } catch(Exception e){Toast.makeText(this,t("请先导入有效配置","Import a valid configuration first."),Toast.LENGTH_LONG).show();}
 }
 private LinearLayout accountGroup(LinearLayout parent){LinearLayout group=new LinearLayout(this);group.setOrientation(1);parent.addView(group);return group;}
 private void refreshAccounts(String profile,String preferred)throws Exception{
  homeAccounts.removeAllViews();settingsAccounts.removeAllViews();
  org.json.JSONArray accounts=VpnAccounts.list(profile);
  org.json.JSONObject selected=null;
  for(int index=0;index<accounts.length();index++){
   org.json.JSONObject account=accounts.getJSONObject(index);
   if(!preferred.isEmpty()&&preferred.equals(account.getString("id"))){selected=account;break;}
   if(selected==null||!selected.getBoolean("complete")&&account.getBoolean("complete"))selected=account;
  }
  if(selected!=null){String id=selected.getString("id"),name=selected.optString("name").isEmpty()?t("VPN 账号","VPN account"):selected.getString("name"),detail=selected.getBoolean("complete")?selected.getString("username"):t("未登录","Not signed in");
   HomeCard.add(homeAccounts,"◉",name,detail,false,true,()->accountPage(id));HomeCard.settingsAccount(settingsAccounts,name,detail,()->accountPage(id));
  }
  if(homeAccounts.getChildCount()==0)card(homeAccounts,t("添加 VPN 账号  ›","Add VPN account  ›"),()->accountPage(""));
 }
 private org.json.JSONObject accountLine(String profile,String id)throws Exception{org.json.JSONArray lines=new org.json.JSONObject(profile).getJSONArray("lines");for(int index=0;index<lines.length();index++){org.json.JSONObject item=lines.getJSONObject(index);if(id.equals(item.optString("id"))&&"vpn".equals(item.optString("type")))return item;}throw new IllegalStateException();}
 private LinearLayout accountSurface(LinearLayout parent){
  LinearLayout group=new LinearLayout(this);group.setOrientation(1);group.setPadding(dp(16),0,dp(8),0);group.setBackground(HomeCard.shape(getColor(R.color.home_card_surface),dp(16)));
  LinearLayout.LayoutParams params=new LinearLayout.LayoutParams(-1,-2);params.topMargin=dp(16);parent.addView(group,params);return group;
 }
 private Button accountAction(String label){
  Button action=new Button(this,null,android.R.attr.borderlessButtonStyle);action.setAllCaps(false);action.setText(label);action.setMinHeight(dp(48));action.setTextColor(getColor(R.color.home_card_accent));return action;
 }
 private EditText accountField(LinearLayout parent,String title,int type,String value){
  EditText field=new EditText(this);field.setHint(title);field.setSingleLine(true);field.setBackgroundColor(0);field.setTextSize(17);field.setTextColor(getColor(R.color.home_card_ink));field.setHintTextColor(getColor(R.color.home_card_secondary));field.setPadding(0,dp(8),dp(8),dp(8));
  field.setInputType(type|android.text.InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);field.setText(value);
  field.setSaveEnabled(false);field.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);
  field.setImeOptions(android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING|android.view.inputmethod.EditorInfo.IME_FLAG_NO_EXTRACT_UI|android.view.inputmethod.EditorInfo.IME_ACTION_NEXT);
  field.setMinHeight(dp(56));parent.addView(field);return field;
 }
 private void accountPage(String id){
  try{ProfileStore store=new ProfileStore(this);boolean create=id.isEmpty();String original=store.load();org.json.JSONObject line=create?new org.json.JSONObject():accountLine(original,id);
   boolean locked=TunnelService.active||TunnelService.settingUp;
   Dialog page=new Dialog(this,R.style.XDialAccountTheme);Window window=page.getWindow();window.addFlags(WindowManager.LayoutParams.FLAG_SECURE);
   if(android.os.Build.VERSION.SDK_INT==26&&(getResources().getConfiguration().uiMode&android.content.res.Configuration.UI_MODE_NIGHT_MASK)!=android.content.res.Configuration.UI_MODE_NIGHT_YES){View decor=window.getDecorView();decor.setSystemUiVisibility(decor.getSystemUiVisibility()|View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);}
   FrameLayout content=new FrameLayout(page.getContext());content.setFitsSystemWindows(true);page.setContentView(content);
   LinearLayout sheet=new LinearLayout(page.getContext());sheet.setOrientation(1);sheet.setPadding(dp(22),dp(12),dp(22),dp(12));sheet.setFocusableInTouchMode(true);content.addView(sheet,new FrameLayout.LayoutParams(-1,-1));
   boolean dark=(getResources().getConfiguration().uiMode&android.content.res.Configuration.UI_MODE_NIGHT_MASK)==android.content.res.Configuration.UI_MODE_NIGHT_YES;
   int ink=getColor(R.color.home_card_ink),secondary=getColor(R.color.home_card_secondary),accent=getColor(R.color.home_card_accent);
   sheet.setBackgroundColor(dark?0xff192226:0xfff2f5f5);Button cancel=accountAction(t("取消","Cancel"));sheet.addView(cancel,-2,-2);cancel.setOnClickListener(view->page.dismiss());
   ScrollView panel=new ScrollView(this);sheet.addView(panel,new LinearLayout.LayoutParams(-1,0,1));LinearLayout fields=new LinearLayout(this);fields.setOrientation(1);fields.setPadding(0,0,0,dp(20));panel.addView(fields);
   String lineName=line.optString("name").trim();TextView title=section(create?t("添加 VPN 账号","Add VPN account"):t("登录","Sign in to ")+(lineName.isEmpty()?t("VPN 账号","VPN account"):lineName));title.setTextSize(28);title.setTextColor(ink);fields.addView(title);
   TextView intro=new TextView(this);intro.setTextSize(16);intro.setTextColor(secondary);intro.setText(locked?t("断开连接后才能修改账号。","Disconnect before changing this account."):t("填写这条线路的账号，只需要填这一次。","Enter the credentials for this connection. You only need to do this once."));fields.addView(intro);
   EditText name=create?accountField(accountSurface(fields),t("场景名称","Scenario name"),android.text.InputType.TYPE_CLASS_TEXT,""):null;
   String oldUser=line.optString("vpn_username"),oldServer=line.optString("vpn_server");boolean saved=!line.optString("vpn_password").isEmpty();
   LinearLayout credentials=accountSurface(fields);EditText user=accountField(credentials,t("用户名","Username"),android.text.InputType.TYPE_CLASS_TEXT,oldUser);
   View divider=new View(this);divider.setBackgroundColor(getColor(R.color.home_card_hairline));credentials.addView(divider,-1,dp(1));
   LinearLayout passwordRow=new LinearLayout(this);passwordRow.setGravity(Gravity.CENTER_VERTICAL);credentials.addView(passwordRow);
   EditText pass=accountField(passwordRow,t("密码","Password"),android.text.InputType.TYPE_CLASS_TEXT|android.text.InputType.TYPE_TEXT_VARIATION_PASSWORD,"");pass.setLayoutParams(new LinearLayout.LayoutParams(0,-2,1));
   ImageButton reveal=new ImageButton(this,null,android.R.attr.borderlessButtonStyle);reveal.setImageResource(R.drawable.account_eye);reveal.setColorFilter(secondary);reveal.setContentDescription(t("显示密码","Show password"));passwordRow.addView(reveal,dp(48),dp(48));
   reveal.setOnClickListener(view->{boolean show=pass.getTransformationMethod()!=null;int start=pass.getSelectionStart(),end=pass.getSelectionEnd();pass.setTransformationMethod(show?null:android.text.method.PasswordTransformationMethod.getInstance());if(start>=0&&end>=0){pass.setSelection(start,end);}reveal.setSelected(show);reveal.setImageResource(show?R.drawable.account_eye_slash:R.drawable.account_eye);reveal.setColorFilter(secondary);reveal.setContentDescription(show?t("隐藏密码","Hide password"):t("显示密码","Show password"));});
   LinearLayout address=accountSurface(fields);EditText server=accountField(address,t("服务器地址:端口","Server address:port"),android.text.InputType.TYPE_CLASS_TEXT|android.text.InputType.TYPE_TEXT_VARIATION_URI,oldServer);
   if(!oldServer.trim().isEmpty()){
    address.setVisibility(View.GONE);LinearLayout summary=new LinearLayout(this);summary.setGravity(Gravity.CENTER_VERTICAL);summary.setPadding(0,dp(8),0,0);fields.addView(summary);
    TextView endpointLabel=new TextView(this);endpointLabel.setText(t("服务器  ","Server  "));endpointLabel.setTextColor(secondary);summary.addView(endpointLabel);
    TextView endpointValue=new TextView(this);endpointValue.setText(oldServer);endpointValue.setTextColor(ink);endpointValue.setSingleLine();endpointValue.setEllipsize(android.text.TextUtils.TruncateAt.MIDDLE);summary.addView(endpointValue,new LinearLayout.LayoutParams(0,-2,1));
    Button edit=accountAction(t("修改","Edit"));summary.addView(edit);edit.setEnabled(!locked);edit.setOnClickListener(view->{summary.setVisibility(View.GONE);address.setVisibility(View.VISIBLE);server.requestFocus();getSystemService(android.view.inputmethod.InputMethodManager.class).showSoftInput(server,android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT);});
   }
   TextView error=new TextView(this);error.setTextColor(dark?0xffffb4ab:0xffa32d28);error.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);error.setVisibility(View.GONE);fields.addView(error);
   TextView privacy=new TextView(this);privacy.setTextColor(secondary);privacy.setPadding(0,dp(12),0,0);privacy.setText(t("账号和密码仅保存在本机加密存储中。","Your username and password are stored encrypted on this device only."));fields.addView(privacy);
   java.util.function.BooleanSupplier reuse=()->saved&&server.getText().toString().trim().equals(oldServer)&&user.getText().toString().trim().equals(oldUser);
   if(!create&&(saved||!oldUser.isEmpty())){
    int danger=error.getCurrentTextColor();Button forget=accountAction(t("移除本机账号","Remove local account"));forget.setTextColor(danger);forget.setTextSize(17);forget.setTypeface(android.graphics.Typeface.DEFAULT,android.graphics.Typeface.BOLD);forget.setMinHeight(dp(56));forget.setGravity(Gravity.START|Gravity.CENTER_VERTICAL);forget.setPaddingRelative(dp(16),0,dp(16),0);
    android.graphics.drawable.GradientDrawable tile=HomeCard.shape(dark?0xff3d2c2d:0xffffefed,dp(16));tile.setStroke(dp(1),dark?0xff815855:0xffe5b7b2);forget.setBackground(new android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf(0x33896764),tile,null));
    android.graphics.drawable.Drawable trash=getDrawable(R.drawable.account_remove).mutate();trash.setTint(danger);forget.setCompoundDrawablesRelativeWithIntrinsicBounds(trash,null,null,null);forget.setCompoundDrawablePadding(dp(12));LinearLayout.LayoutParams actionParams=new LinearLayout.LayoutParams(-1,-2);actionParams.topMargin=dp(20);fields.addView(forget,actionParams);forget.setEnabled(!locked);forget.setAlpha(locked?0.5f:1f);
    TextView scope=new TextView(this);scope.setText(t("只移除此手机保存的登录信息，保留线路和场景。","Only removes the sign-in saved on this phone. Lines and scenarios are kept."));scope.setTextSize(13);scope.setTextColor(secondary);scope.setPaddingRelative(dp(4),dp(6),dp(4),0);fields.addView(scope);
    forget.setOnClickListener(view->new AlertDialog.Builder(this).setTitle(t("移除本机账号？","Remove local account?"))
     .setMessage(lineName+"\n\n"+t("将从此设备删除这条线路保存的用户名和密码。线路和场景会保留；下次连接需要重新登录。服务器上的账号不受影响。","This deletes the saved username and password for this line on this device. The line, scenarios and server account are kept. Sign in again to connect."))
     .setNegativeButton(t("取消","Cancel"),null).setPositiveButton(t("移除","Remove"),(dialog,which)->{try{
      store.forgetVpnAccount(original,id);page.dismiss();refreshSelection();Toast.makeText(this,t("已移除本机账号","Local account removed"),Toast.LENGTH_SHORT).show();
     }catch(Exception failure){error.setText(t("未移除。请断开连接并重新打开账号页。","Not removed. Disconnect and reopen this account."));error.setVisibility(View.VISIBLE);}}).show());
   }
   Button submit=accountAction(t("登录并连接","Sign in and connect"));sheet.addView(submit,-1,-2);submit.setBackground(new android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf(0x33888888),HomeCard.shape(accent,dp(16)),null));submit.setTextColor(dark?0xff182528:0xffffffff);submit.setOnClickListener(view->{try{
    if(locked||TunnelService.active||TunnelService.settingUp||!original.equals(store.load())){error.setVisibility(View.VISIBLE);error.setText(t("配置或连接已变化，请关闭后重新打开。","The configuration or connection changed. Close and reopen this form."));return;}
    String endpoint=server.getText().toString().trim(),username=user.getText().toString().trim(),secret=pass.getText().toString();
    if(secret.isEmpty()&&reuse.getAsBoolean())secret=line.optString("vpn_password");
    if(!SignInForm.validEndpoint(endpoint)||username.isEmpty()||secret.isEmpty()||(create&&name.getText().toString().trim().isEmpty()))return;
    String updated=create?Libbox.addAnyConnectScenario(original,name.getText().toString(),endpoint,username,secret):VpnAccounts.update(original,id,endpoint,username,secret);
    store.saveIdleResource(original,updated);refreshSelection();page.dismiss();showSettings(false);Intent consent=VpnService.prepare(this);if(consent!=null){startActivityForResult(consent,1);}else connect();
   }catch(Exception failure){error.setVisibility(View.VISIBLE);error.setText(t("无法完成登录，请检查服务器地址、当前配置和 VPN 授权。","Could not sign in. Check the server address, current configuration and VPN permission."));}});
   submit.setGravity(Gravity.CENTER);for(View control:new View[]{name,user,pass,reveal,server})if(control!=null)control.setEnabled(!locked);
   SignInForm.onChange(()->{String endpoint=server.getText().toString().trim();boolean valid=SignInForm.validEndpoint(endpoint),keep=reuse.getAsBoolean();
    pass.setHint(keep?t("密码（留空保留已保存密码）","Password (leave blank to keep saved password)"):saved?t("请重新输入密码","Re-enter password"):t("密码","Password"));error.setVisibility(endpoint.isEmpty()||valid?View.GONE:View.VISIBLE);error.setText(endpoint.isEmpty()||valid?"":t("请输入有效的 HTTPS 服务器地址。","Enter a valid HTTPS server address."));
    submit.setEnabled(!locked&&line.optBoolean("enabled",true)&&valid&&!user.getText().toString().trim().isEmpty()&&(keep||pass.length()>0)&&(!create||!name.getText().toString().trim().isEmpty()));submit.setAlpha(submit.isEnabled()?1f:0.5f);
   },name,user,pass,server);
   if(name!=null)name.setOnEditorActionListener((view,action,event)->{if(action!=android.view.inputmethod.EditorInfo.IME_ACTION_NEXT){return false;}user.requestFocus();return true;});
   user.setOnEditorActionListener((view,action,event)->{if(action!=android.view.inputmethod.EditorInfo.IME_ACTION_NEXT){return false;}pass.requestFocus();return true;});
   server.setOnEditorActionListener((view,action,event)->{if(action!=android.view.inputmethod.EditorInfo.IME_ACTION_NEXT){return false;}(create?name:user).requestFocus();return true;});
   pass.setImeOptions((pass.getImeOptions()&~android.view.inputmethod.EditorInfo.IME_MASK_ACTION)|android.view.inputmethod.EditorInfo.IME_ACTION_GO);pass.setOnEditorActionListener((view,action,event)->{if(action!=android.view.inputmethod.EditorInfo.IME_ACTION_GO){return false;}if(submit.isEnabled()){submit.performClick();}return true;});
   EditText initial=locked?null:oldServer.trim().isEmpty()?server:oldUser.trim().isEmpty()?user:!saved?pass:null;
   if(initial!=null){initial.requestFocus();}else{sheet.requestFocus();}window.setGravity(Gravity.BOTTOM);window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE|(initial==null?WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_HIDDEN:WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE));
   page.setOnDismissListener(dialog->pass.getText().clear());page.show();window.setLayout(-1,-1);
  }catch(Exception failure){Toast.makeText(this,t("无法读取账号，请重新打开配置","Could not load the account. Reopen the configuration."),Toast.LENGTH_LONG).show();}
 }
 private String autoReason(String current){
  String reason=TunnelService.homeObservation;
  if(reason.equals("checking"))return t("正在判断当前网络…","Checking the current network…");
  if(reason.equals("wifi"))return t("已连上场景登记的 Wi-Fi","On a Wi-Fi registered for this scenario");
  if(reason.equals("wifi_pending"))return t("暂时读不到 Wi-Fi 名称，保留当前场景","Wi-Fi name unavailable. Keeping the current scenario.");
  if(reason.startsWith("region:")){String country=new java.util.Locale("",reason.substring(7)).getDisplayCountry(getResources().getConfiguration().getLocales().get(0));return t("网络出口地区：","Network exit region: ")+country;}
  if(reason.equals("unknown"))return t("未识别当前网络，暂沿用「","Network unidentified. Keeping “")+current+t("」","”");
  return t("等待判断当前网络","Waiting to identify the current network");
 }
 private void refreshSelection() {
  refreshingSelection=true;
  try {
   org.json.JSONObject state=MobileSelection.get(this).snapshot();automatic.setEnabled(true);boolean auto=state.getBoolean("automatic");automatic.setChecked(auto);cards.removeAllViews();
   org.json.JSONArray choices=state.getJSONArray("choices");
   String stored=new ProfileStore(this).load();org.json.JSONObject profile=new org.json.JSONObject(stored);
   org.json.JSONObject needs=scenarioAccounts(stored,state.optString("selected"));String preferred=needs.getString("preferred");requiredAccount=needs.getString("required");
   if(!requiredAccount.isEmpty()){org.json.JSONObject line=HomeCard.byId(profile.optJSONArray("lines"),requiredAccount);requiredName=line.optString("name",t("VPN 账号","VPN account"));}
   companySeed=CompanySeed.bundled(this);
   refreshAccounts(stored,preferred);importCard.setText(companySeed?t("管理公司场景  ›","Manage company scenarios  ›"):t("导入场景与配置  ›","Import scenarios and configuration  ›"));importCard.setVisibility(choices.length()==0?View.VISIBLE:View.GONE);emptyNote.setText(t("还没有场景 · 导入配置，或添加 VPN 账号与场景","No scenarios yet. Import a configuration or add a VPN account and scenario."));emptyNote.setVisibility(choices.length()==0?View.VISIBLE:View.GONE);automatic.setVisibility(choices.length()==0?View.GONE:View.VISIBLE);String current=t("未选择","None selected");for(int index=0;index<choices.length();index++){org.json.JSONObject choice=choices.getJSONObject(index);String id=choice.getString("id"),name=choice.getString("name");boolean selected=id.equals(state.getString("selected"));if(selected)current=name;
    org.json.JSONObject scene=HomeCard.byId(profile.optJSONArray("scenarios"),id);if(!auto||expanded)HomeCard.add(cards,HomeCard.icon(scene,profile),name,(!auto&&selected?t("手动选择 · ","Manual selection · "):"")+HomeCard.summary(this,scene,profile),selected,false,()->{if(selected){return;}if(TunnelService.settingUp){Toast.makeText(this,t("请先结束账号设置","Finish account setup first."),Toast.LENGTH_SHORT).show();return;}if(TunnelService.active){new AlertDialog.Builder(this).setTitle(t("切换到「","Switch to “")+name+t("」？","”?" )).setMessage(t("新场景准备好后接手，正在进行的下载或通话可能会短暂中断。","The new routing takes over once ready. Downloads or calls in progress may be interrupted briefly.")).setNegativeButton(t("取消","Cancel"),null).setPositiveButton(t("切换","Switch"),(d,w)->startService(new Intent(this,TunnelService.class).setAction("switch-scenario").putExtra("scenario",id))).show();}else try{MobileSelection.get(this).select(id);refreshSelection();}catch(Exception error){Toast.makeText(this,t("无法保存场景，原配置保留","Could not save the scenario. Your configuration is unchanged."),Toast.LENGTH_LONG).show();}});}
   chosenScenario.setText(current);selectionNote.setText(autoReason(current));disclosureLabel.setText(expanded?t("收起场景","Hide scenarios"):t("展开场景 · 手动调整","Show scenarios · Adjust manually"));disclosureChevron.setText(expanded?"⌃":"⌄");scenarios.setContentDescription(t("当前选择","Current selection")+" · "+current+" · "+selectionNote.getText()+" · "+disclosureLabel.getText());scenarios.setVisibility(auto&&choices.length()>0?View.VISIBLE:View.GONE);
  } catch(Exception ignored){requiredAccount="";homeAccounts.removeAllViews();settingsAccounts.removeAllViews();emptyNote.setText(t("场景暂不可用，请检查配置来源","Scenarios are unavailable. Check the configuration source."));emptyNote.setVisibility(View.VISIBLE);importCard.setVisibility(View.VISIBLE);cards.removeAllViews();scenarios.setVisibility(View.GONE);automatic.setEnabled(false);}
  finally{settingsAccountSection.setVisibility(settingsAccounts.getChildCount()==0?View.GONE:View.VISIBLE);refreshingSelection=false;}
 }
 @Override protected void onPostResume(){super.onPostResume();if(!connectOnLaunch){return;}connectOnLaunch=false;if(TunnelService.active||!requiredAccount.isEmpty()||VpnService.prepare(this)!=null){return;}try{if(MobileSelection.get(this).snapshot().getJSONArray("choices").length()>0)connect();}catch(Exception ignored){}}
 @Override protected void onResume() { super.onResume();boolean report=reviewingVpnRemoval;reviewingVpnRemoval=false;updateVpnRemoval(report); alertSettings.refresh(); refreshSelection(); handler.post(refresh); }
 @Override protected void onPause() { handler.removeCallbacks(refresh);traffic.reset(); super.onPause(); }
}
