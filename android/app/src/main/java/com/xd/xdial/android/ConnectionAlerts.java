package com.xd.xdial.android;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;
import java.util.UUID;

final class ConnectionAlerts {
 static final String DISCONNECT="disconnect",SCENARIO="scenario";
 static final String CHANNEL="connection_events";
 private static final String STORE="notification_preferences";
 private ConnectionAlerts(){}
 static boolean enabled(Context context,String option){return context.getSharedPreferences(STORE,Context.MODE_PRIVATE).getBoolean(option,false);}
 static void set(Context context,String option,boolean enabled){context.getSharedPreferences(STORE,Context.MODE_PRIVATE).edit().putBoolean(option,enabled).apply();}
 static boolean available(Context context){
  if(Build.VERSION.SDK_INT>=33&&context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED)return false;
  NotificationManager manager=context.getSystemService(NotificationManager.class);
  if(manager==null||!manager.areNotificationsEnabled())return false;
  NotificationChannel channel=manager.getNotificationChannel(CHANNEL);
  return channel==null||channel.getImportance()!=NotificationManager.IMPORTANCE_NONE;
 }
 static void disconnected(Context context,boolean configurationDisabled){
  boolean english=AppLanguage.english(context);
  String title=configurationDisabled?(english?"XDial disconnected":"XDial 已断开"):(english?"XDial disconnected unexpectedly":"XDial 意外断线");
  String body=configurationDisabled?(english?"The system disabled XDial’s VPN configuration. Traffic is no longer going through XDial.":"系统已停用 XDial 的 VPN 配置，流量已停止通过 XDial。"):null;
  post(context,DISCONNECT,title,body);
 }
 static void scenario(Context context,String name){post(context,SCENARIO,AppLanguage.english(context)?"XDial switched scenarios":"XDial 场景已切换",name);}
 private static void post(Context context,String option,String title,String body){
  try{
   if(!enabled(context,option)||!available(context))return;
   NotificationManager manager=context.getSystemService(NotificationManager.class);
   NotificationChannel channel=new NotificationChannel(CHANNEL,AppLanguage.english(context)?"Connection alerts":"连接提醒",NotificationManager.IMPORTANCE_HIGH);
   channel.setSound(null,null);channel.enableVibration(false);manager.createNotificationChannel(channel);
   Intent open=new Intent(context,MainActivity.class).setFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP|Intent.FLAG_ACTIVITY_SINGLE_TOP);
   PendingIntent tap=PendingIntent.getActivity(context,2,open,PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
   Notification.Builder alert=new Notification.Builder(context,CHANNEL).setSmallIcon(android.R.drawable.ic_dialog_info).setContentTitle(title).setContentIntent(tap).setAutoCancel(true).setVisibility(Notification.VISIBILITY_PRIVATE);
   if(body!=null&&!body.isEmpty())alert.setContentText(body);
   manager.notify(UUID.randomUUID().toString(),2,alert.build());
  }catch(RuntimeException unavailable){android.util.Log.w("XDialAlerts","Event notification unavailable");}
 }
}
