package com.xd.xdial.android;

import android.content.Context;

public final class HomeProblem {
 public final String title, detail;

 private final Kind kind;
 private final String reason;

 public String title(Context context){return context.getString(kind.titleRes);}
 public String detail(Context context){return context.getString(R.string.hh_problem,ServiceText.display(context,reason),context.getString(kind.adviceRes));}

 enum Kind {
  NETWORK(R.string.hh_network,R.string.hh_network_help,"系统网络不可用","请确认当前网络可以上网，再重新连接。"),
  VPN(R.string.hh_vpn,R.string.hh_vpn_advice,"系统 VPN 不可用","请检查其他 VPN 是否已断开，并在重新连接时允许 VPN 请求。"),
  PROFILE(R.string.hh_profile,R.string.hh_profile_help,"连接配置未就绪","请检查当前配置来源和所选场景，再重新连接。"),
  EXIT(R.string.hh_exit,R.string.hh_exit_help,"出口未就绪","请检查所选线路及出口节点是否可用，再重新连接。"),
  SCENE(R.string.hh_scene,R.string.hh_scene_help,"场景切换未完成","请确认当前场景和线路设置，再重新连接。"),
  SESSION(R.string.hh_session,R.string.hh_session_help,"连接未能建立","请重新连接；如果仍然失败，请检查当前场景的线路设置。");

  final int titleRes, adviceRes;
  final String title, advice;
  Kind(int titleRes,int adviceRes,String title,String advice){this.titleRes=titleRes;this.adviceRes=adviceRes;this.title=title;this.advice=advice;}
 }

 HomeProblem(Kind kind,String reason){this.kind=kind;this.reason=reason;title=kind.title;detail=reason+"\n"+kind.advice;}
}
