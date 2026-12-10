package com.xd.xdial.android;

import android.os.SystemClock;
import android.content.Context;
import org.json.JSONObject;

final class HomeTraffic {
 private long session,time,download,upload;
 private String display;
 void reset(){session=0;time=0;display=null;}
 String sample(Context context,long since){
  if(session!=since){reset();session=since;}
  long now=SystemClock.elapsedRealtime();if(time!=0&&now-time<1000)return display;
  try{JSONObject totals=new JSONObject(TunnelService.homeTrafficTotals());long down=totals.getLong("download_bytes"),up=totals.getLong("upload_bytes");
   boolean comparable=time!=0&&down>=download&&up>=upload;double seconds=(now-time)/1000.0;
   display=context.getString(R.string.hh_rate,format(context,comparable?(down-download)/seconds:0),format(context,comparable?(up-upload)/seconds:0));time=now;download=down;upload=up;
  }catch(Exception unavailable){reset();}return display==null?context.getString(R.string.hh_rate,"—","—"):display;
 }
 private static String format(Context context,double value){String[] units={"B/s","KB/s","MB/s","GB/s","TB/s"};int unit=0;while(value>=1000&&unit<units.length-1){value/=1000;unit++;}return context.getString(R.string.hh_speed,value,units[unit]);}
}
