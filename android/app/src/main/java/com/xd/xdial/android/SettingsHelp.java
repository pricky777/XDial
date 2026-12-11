package com.xd.xdial.android;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.os.Build;
import android.content.res.Configuration;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

public final class SettingsHelp {
 private SettingsHelp() {}

 private static final class Reader {
  final AlertDialog.Builder dialog;
  final SettingsForm form;
  final LinearLayout content;
  Reader(Activity activity,int title){
   boolean dark=(activity.getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK)==Configuration.UI_MODE_NIGHT_YES;
   dialog=new AlertDialog.Builder(activity,dark?android.R.style.Theme_Material_Dialog_Alert:android.R.style.Theme_Material_Light_Dialog_Alert);
   ScrollView scroll=new ScrollView(dialog.getContext());content=new LinearLayout(dialog.getContext());content.setOrientation(LinearLayout.VERTICAL);
   int inset=Math.round(16*activity.getResources().getDisplayMetrics().density);content.setPadding(inset,0,inset,inset);scroll.addView(content);
   scroll.setBackgroundColor(dark?0xff1d292d:0xffedf1f2);form=new SettingsForm(content,dark);
   dialog.setTitle(title).setView(scroll).setPositiveButton(R.string.hh_done,null);
  }
 }

 public static void showPrivacy(Activity activity,String policyTitle,Runnable openPolicy) {
  boolean dark=(activity.getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK)==Configuration.UI_MODE_NIGHT_YES;
  android.app.Dialog page=new android.app.Dialog(activity,dark?android.R.style.Theme_Material_Dialog_NoActionBar:android.R.style.Theme_Material_Light_Dialog_NoActionBar);
  LinearLayout root=new LinearLayout(activity);root.setOrientation(LinearLayout.VERTICAL);
  android.graphics.drawable.GradientDrawable surface=new android.graphics.drawable.GradientDrawable();float radius=dp(activity,20);
  surface.setCornerRadii(new float[]{radius,radius,radius,radius,radius,radius,radius,radius});surface.setColor(dark?0xff1d292d:0xfff2f2f7);root.setBackground(surface);root.setClipToOutline(true);
  SettingsForm form=new SettingsForm(root,dark);
  form.header(activity.getString(R.string.hh_privacy),activity.getString(R.string.hh_done),page::dismiss);
  ScrollView scroll=new ScrollView(activity);root.addView(scroll,-1,-1);
  LinearLayout content=new LinearLayout(activity);content.setOrientation(LinearLayout.VERTICAL);
  int inset=dp(activity,24);content.setPadding(inset,inset,inset,inset);scroll.addView(content);
  int ink=activity.getColor(R.color.home_card_ink),secondary=activity.getColor(R.color.home_card_secondary);
  content.addView(noticeText(activity,activity.getString(R.string.notice_intro),17,ink));
  int[][] sections={{R.array.notice_client,R.drawable.settings_hand},{R.array.notice_traffic,R.drawable.exit_direct},{R.array.notice_services,R.drawable.settings_globe},{R.array.notice_storage,R.drawable.settings_doc},{R.array.notice_server,R.drawable.settings_diagnostics},{R.array.notice_alerts,R.drawable.settings_sliders}};
  for(int[] section:sections){
   String[] items=activity.getResources().getStringArray(section[0]);TextView title=noticeText(activity,items[0],17,ink);
   title.setPadding(0,dp(activity,22),0,0);title.setTypeface(null,android.graphics.Typeface.BOLD);
   if(Build.VERSION.SDK_INT>=28)title.setAccessibilityHeading(true);
   android.graphics.drawable.Drawable icon=activity.getDrawable(section[1]).mutate();icon.setTint(ink);icon.setBounds(0,0,dp(activity,18),dp(activity,18));
   title.setCompoundDrawablesRelative(icon,null,null,null);title.setCompoundDrawablePadding(dp(activity,8));content.addView(title);
   for(int pos=1;pos<items.length;pos++){
    android.text.SpannableString point=new android.text.SpannableString(items[pos]);point.setSpan(new android.text.style.BulletSpan(dp(activity,8),secondary),0,point.length(),0);
    TextView text=noticeText(activity,point,15,secondary);text.setPadding(0,dp(activity,8),0,0);content.addView(text);
   }
  }
  android.widget.Button policy=form.action(content,policyTitle,openPolicy);policy.setTextColor(activity.getColor(R.color.home_card_accent));policy.setPadding(0,dp(activity,16),0,0);
  page.setContentView(root);android.view.Window window=page.getWindow();
  android.graphics.Rect frame=new android.graphics.Rect();activity.getWindow().getDecorView().getWindowVisibleDisplayFrame(frame);
  window.setBackgroundDrawableResource(android.R.color.transparent);window.setGravity(android.view.Gravity.BOTTOM|android.view.Gravity.CENTER_HORIZONTAL);
  window.setDimAmount(.32f);window.setWindowAnimations(android.R.style.Animation_InputMethod);
  window.setLayout(Math.min(frame.width(),dp(activity,640)),frame.height()-dp(activity,22));page.show();
 }
 private static int dp(Activity activity,int size){return Math.round(size*activity.getResources().getDisplayMetrics().density);}
 private static TextView noticeText(Activity activity,CharSequence text,int size,int color){TextView view=new TextView(activity);view.setTextSize(size);view.setTextColor(color);view.setText(text);return view;}

 public static void showDiagnostics(Activity activity,Runnable checks) {
  int status = TunnelService.settingUp ? R.string.hh_setup : TunnelService.active ? R.string.hh_started : R.string.hh_stopped;
  String report = activity.getString(R.string.hh_report, buildNumber(activity), Build.VERSION.SDK_INT, activity.getString(status), TunnelService.recentEvents(activity));
  Reader reader=new Reader(activity,R.string.hh_diagnostics);
  reader.form.passage(reader.content,report,true);
  reader.form.foot(activity.getString(R.string.hh_note, "").trim());
  reader.form.action(reader.content,AppLanguage.english(activity)?"Connection checks":"连接检查工具",checks);
  reader.dialog
   .setNeutralButton(R.string.hh_copy, (dialog, which) -> {
    ClipboardManager clipboard = activity.getSystemService(ClipboardManager.class);
    if (clipboard != null) clipboard.setPrimaryClip(ClipData.newPlainText(activity.getString(R.string.hh_clip), report));
   })
   .show();
 }

 private static String buildNumber(Activity activity) {
  try {
   PackageInfo info = activity.getPackageManager().getPackageInfo(activity.getPackageName(), 0);
   return Long.toString(Build.VERSION.SDK_INT >= 28 ? info.getLongVersionCode() : info.versionCode);
  } catch (PackageManager.NameNotFoundException unavailable) {
   return activity.getString(R.string.hh_unknown);
  }
 }
}
