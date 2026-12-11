package com.xd.xdial.android;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;
import android.provider.Settings;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.Switch;

final class ConnectionAlertSettings {
 static final int PERMISSION_REQUEST=3;
 private final Activity activity;
 private final Switch disconnect,scenario;
 private final LinearLayout guidance;

 ConnectionAlertSettings(Activity activity,SettingsForm form){
  this.activity=activity;
  LinearLayout group=form.group(t("通知","Notifications"));
  disconnect=toggle(form,group,ConnectionAlerts.DISCONNECT,t("意外断线时通知","Notify on unexpected disconnect"));
  scenario=toggle(form,group,ConnectionAlerts.SCENARIO,t("场景切换时通知","Notify on scenario change"));
  guidance=new LinearLayout(activity);
  guidance.setOrientation(LinearLayout.VERTICAL);
  guidance.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
  form.passage(guidance,t("请在系统通知设置中允许 XDial 发送通知，并开启「连接提醒」。","In system notification settings, allow XDial notifications and turn on “Connection alerts”."),false);
  group.addView(guidance);
  form.action(guidance,t("系统通知设置","System notification settings"),()->activity.startActivity(new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE,activity.getPackageName())));
  refresh();
 }

 private String t(String zh,String en){return AppLanguage.english(activity)?en:zh;}

 private Switch toggle(SettingsForm form,LinearLayout group,String key,String title){
  Switch control=form.toggle(group,title);
  control.setChecked(ConnectionAlerts.enabled(activity,key));
  control.setOnCheckedChangeListener((button,checked)->{
   ConnectionAlerts.set(activity,key,checked);
   if(checked && Build.VERSION.SDK_INT>=33 && activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED){
    activity.requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},PERMISSION_REQUEST);
   }
   refresh();
  });
  return control;
 }

 void refresh(){
  boolean wanted=disconnect.isChecked()||scenario.isChecked();
  guidance.setVisibility(wanted&&!ConnectionAlerts.available(activity)?View.VISIBLE:View.GONE);
 }
}
