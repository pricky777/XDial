package com.xd.xdial.android;

import android.content.Context;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public final class ServiceText {
 private static final Pattern TIMESTAMP=Pattern.compile("([0-9]{2}:[0-9]{2}:[0-9]{2}  )(.+)");
 private static final Pattern ERROR=Pattern.compile("连接错误（(-?[0-9]+)）");
 private static final Pattern STAGE=Pattern.compile("(.+)失败（([A-Za-z0-9_$]*)）");
 private static final Pattern PROBE=Pattern.compile("UDP DNS=(通过|失败)；HTTPS=(通过|失败)");
 private static final String RETRY_OFF=" · 自动重试已关闭";
 private ServiceText(){}

 public static String display(Context context,String serviceText){
  if(serviceText==null||serviceText.isEmpty()||!AppLanguage.english(context))return serviceText;
  if(serviceText.indexOf('\n')<0)return line(serviceText);
  String[] lines=serviceText.split("\n",-1);
  for(int index=0;index<lines.length;index++)lines[index]=line(lines[index]);
  return String.join("\n",lines);
 }

 private static String line(String value){
  Matcher time=TIMESTAMP.matcher(value);
  if(time.matches())return time.group(1)+message(time.group(2));
  if(value.startsWith("网络地区："))return "Network region: "+value.substring("网络地区：".length());
  if(value.endsWith(RETRY_OFF)){
   String reason=value.substring(0,value.length()-RETRY_OFF.length());
   String translated=message(reason);
   if(!reason.equals(translated))return translated+" · Automatic retry is off";
  }
  return message(value);
 }

 private static String message(String value){
  switch(value){
   case "请先为此场景选择默认出口":return "Choose a default exit for this scenario first.";
   case "未连接":return "Disconnected";
   case "正在启动":return "Starting";
   case "等待可用网络":return "Waiting for a network";
   case "等待系统释放 VPN":return "Waiting for the system to release the VPN";
   case "正在连接":return "Connecting";
   case "正在验证连接":return "Verifying connection";
   case "正在重试":return "Retrying";
   case "账号设置 · 未接管流量":return "Account setup · traffic is not routed";
   case "配置导入 · 未接管流量":return "Importing profile · traffic is not routed";
   case "已连接":return "Connected";
   case "正在结束连接":return "Disconnecting";
   case "断开":return "Disconnect";
   case "连接状态":return "Connection status";
   case "暂无记录":return "No events yet";
   case "场景切换完成":return "Scenario switch complete";
   case "网络已变化，自动连回已关闭":return "Network changed. Automatic reconnection is off.";
   case "请打开浏览器完成登录":return "Open your browser to finish signing in.";
   case "暂未取得登录地址，请检查网络后重试":return "Could not get the sign-in URL. Check your network and try again.";
   case "已退出登录":return "Signed out";
   case "退出登录未完成，请检查网络后重试":return "Could not sign out. Check your network and try again.";
   case "Tailscale 出口节点已保存":return "Tailscale exit node saved.";
   case "节点暂不可用或无法保存，请刷新后重试":return "The node is unavailable or could not be saved. Refresh and try again.";
   case "无法保存场景，原配置保留":return "Could not save the scenario. Your previous profile was kept.";
   case "安全存储验收失败":return "Secure storage check failed";
   case "配置下载超时":return "Profile download timed out";
   case "系统仍有 VPN 连接，请先断开后重试":return "Another VPN is still connected. Disconnect it and try again.";
   case "无法取得系统网络，请检查 VPN 状态":return "Cannot access the system network. Check VPN status.";
   case "网络已断开，等待恢复":return "Network disconnected. Waiting for it to return.";
   case "连接尝试已结束":return "Connection attempt ended";
   case "连接状态异常，请重新连接":return "Unexpected connection state. Please reconnect.";
   case "正在下载配置（未接管流量）":return "Downloading profile (traffic is not routed)";
   case "正在判断网络地区":return "Checking network region";
   case "网络地区未查到，保留场景":return "Network region unknown. Keeping the current scenario.";
   case "准备配置失败":return "Profile preparation failed";
   case "Tailscale 账号设置（未接管流量）":return "Tailscale account setup (traffic is not routed)";
   case "启动数据面失败":return "Could not start traffic routing";
   case "配置下载未完成，原配置保留":return "Profile download did not finish. Your previous profile was kept.";
   case "网络暂不可用，正在重试":return "Network unavailable. Retrying.";
   case "等待网络恢复":return "Waiting for the network to return";
   case "暂时无法读取账号状态":return "Account status is temporarily unavailable";
   case "出口连接超时":return "Exit connection timed out";
   case "正在验证出口连接":return "Verifying exit connection";
   case "出口未就绪，请检查 Tailscale 登录、授权和节点状态":return "Exit not ready. Check Tailscale sign-in, authorization and node status.";
   case "请等待连接就绪后选择场景":return "Wait for the connection before choosing a scenario.";
   case "已连接 · 手动选择":return "Connected · manual selection";
   case "线路身份变化，正在重新连接":return "Line identity changed. Reconnecting.";
   case "正在准备场景 · 原连接继续使用":return "Preparing scenario · current connection stays active";
   case "场景重新连接失败，请重试":return "Could not reconnect to the scenario. Try again.";
   case "场景准备失败 · 原连接继续使用":return "Scenario preparation failed · current connection stays active";
   case "场景准备已取消 · 原连接继续使用":return "Scenario preparation canceled · current connection stays active";
   case "场景清理异常，请重新连接":return "Scenario cleanup failed. Please reconnect.";
   case "场景保存异常，请重新连接":return "Could not save the scenario. Please reconnect.";
   case "场景切换失败 · 原连接继续使用":return "Scenario switch failed · current connection stays active";
   case "VPN 授权已撤销":return "VPN permission revoked";
   case "VPN 未承载测试请求":return "The test request did not use the VPN";
   case "配置库迁移、旧文件保留、重读、损坏拒绝：通过":return "Profile migration, old-file retention, reload and corruption rejection: passed";
   case "Keystore 持久化、记录隔离、篡改拒绝、删除：通过":return "Keystore persistence, record isolation, tamper rejection and deletion: passed";
   case "系统网络不可用":return "System network unavailable";
   case "系统 VPN 不可用":return "System VPN unavailable";
   case "连接配置未就绪":return "Connection profile not ready";
   case "出口未就绪":return "Exit not ready";
   case "场景切换未完成":return "Scenario switch incomplete";
   case "连接未能建立":return "Could not connect";
   case "请确认当前网络可以上网，再重新连接。":return "Check that your network has internet access, then reconnect.";
   case "请检查其他 VPN 是否已断开，并在重新连接时允许 VPN 请求。":return "Disconnect any other VPN, then allow the VPN request when reconnecting.";
   case "请检查当前配置来源和所选场景，再重新连接。":return "Check the profile source and selected scenario, then reconnect.";
   case "请检查所选线路及出口节点是否可用，再重新连接。":return "Check that the selected line and exit node are available, then reconnect.";
   case "请确认当前场景和线路设置，再重新连接。":return "Check your scenario and line settings, then reconnect.";
   case "请重新连接；如果仍然失败，请检查当前场景的线路设置。":return "Reconnect. If it still fails, check the line settings for this scenario.";
  }
  Matcher error=ERROR.matcher(value);
  if(error.matches())return "Connection error ("+error.group(1)+")";
  Matcher stage=STAGE.matcher(value);
  if(stage.matches()){
   String action=stageName(stage.group(1));
   if(action!=null)return action+" failed ("+stage.group(2)+")";
  }
  Matcher probe=PROBE.matcher(value);
  if(probe.matches())return "UDP DNS="+probeResult(probe.group(1))+"; HTTPS="+probeResult(probe.group(2));
  return value;
 }

 private static String probeResult(String result){return "通过".equals(result)?"passed":"failed";}
 private static String stageName(String stage){
  switch(stage){
   case "配置读取":return "Reading the profile";
   case "系统网络":return "Accessing the system network";
   case "配置编译":return "Compiling the profile";
   case "核心初始化":return "Initializing the core";
   case "下载配置来源":return "Downloading the profile source";
   case "观察网络地区":return "Checking the network region";
   case "选择场景":return "Selecting the scenario";
   case "准备离线规则":return "Preparing offline rules";
   case "准备 Tailscale 登录":return "Preparing Tailscale sign-in";
   case "建立 TUN":return "Creating the TUN interface";
   case "启动数据面":return "Starting traffic routing";
   default:return null;
  }
 }
}
