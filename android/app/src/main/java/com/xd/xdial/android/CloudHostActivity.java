package com.xd.xdial.android;

import android.os.Bundle;
import android.text.Editable;
import android.text.InputType;
import android.text.TextWatcher;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.widget.*;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import libbox.CloudHostSetup;
import libbox.Libbox;
import org.json.*;

public final class CloudHostActivity extends LocalizedActivity {
 private enum Stage { SERVER, SCANNING, KEY, INSPECTING, REVIEW, PLANNING, DEPLOYING, VERIFYING, UNVERIFIED, VERIFIED, SAVING, SAVED, UNAVAILABLE }
 private final ExecutorService worker=Executors.newSingleThreadExecutor();
 private final ScheduledExecutorService canceller=Executors.newSingleThreadScheduledExecutor();
 private ScheduledFuture<?> cancelTask;
 private final LinkedHashMap<String,String> titles=new LinkedHashMap<>(),events=new LinkedHashMap<>();
 private Stage stage=Stage.SERVER;
 private CloudHostSetup backend;
 private CloudHostForm form;
 private LinearLayout body,planArea;
 private Button scanButton;
 private TextView progress;
 private JSONObject key,report,plan,line,measurement;
 private String host="",user="",portText="",lineName="",error="";
 private int sshPort;
 private boolean english;
 private volatile boolean closed,cancelling;
 private String t(String zh,String en){return english?en:zh;}
 private String unavailable(){return t("操作未完成，请重试。","The operation did not complete. Try again.");}
 private int dp(int size){return Math.round(size*getResources().getDisplayMetrics().density);}
 private interface Call {String run() throws Exception;}
 private interface Success {void accept(JSONObject data)throws Exception;}
 private static String required(JSONObject value,String key)throws JSONException{
  Object field=value.get(key);if(!(field instanceof String)||((String)field).trim().isEmpty()){throw new JSONException("Missing field");}return (String)field;
 }
 private static JSONArray list(JSONObject value,String key)throws JSONException{
  Object field=value.get(key);return field==JSONObject.NULL?new JSONArray():value.getJSONArray(key);
 }
 @Override protected void onCreate(Bundle state){super.onCreate(state);getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
  english=AppLanguage.english(this);form=new CloudHostForm(this,english);form.onChange(()->{if(stage==Stage.SERVER&&scanButton!=null)scanButton.setEnabled(form.valid());});
  try{backend=Libbox.newCloudHostSetup();if(backend==null)stage=Stage.UNAVAILABLE;}catch(LinkageError failure){stage=Stage.UNAVAILABLE;}
  ScrollView scroll=new ScrollView(this);scroll.setFitsSystemWindows(true);scroll.setFillViewport(true);boolean dark=(getResources().getConfiguration().uiMode&48)==32;scroll.setBackgroundColor(dark?0xff192226:0xfff2f2f7);scroll.setSaveFromParentEnabled(false);body=column();body.setPadding(dp(16),dp(6),dp(16),dp(24));body.setFocusableInTouchMode(true);scroll.addView(body);setContentView(scroll);render();
 }
 private LinearLayout column(){LinearLayout group=new LinearLayout(this);group.setOrientation(LinearLayout.VERTICAL);return group;}
 private TextView text(LinearLayout parent,String content,int size){TextView label=new TextView(this);label.setTextSize(size);label.setText(content);label.setPadding(0,dp(5),0,dp(5));parent.addView(label);return label;}
 private Button action(LinearLayout parent,String title,Runnable run){Button button=new Button(this);button.setAllCaps(false);button.setText(title);button.setOnClickListener(view->run.run());parent.addView(button);return button;}
 private EditText field(String title,String value,boolean numeric,java.util.function.Consumer<String> change){text(body,title,15);EditText input=new EditText(this);input.setContentDescription(title);input.setSingleLine();if(numeric){input.setInputType(InputType.TYPE_CLASS_NUMBER);}input.setText(value);input.setSaveEnabled(false);body.addView(input);input.addTextChangedListener(new TextWatcher(){@Override public void beforeTextChanged(CharSequence value,int start,int count,int after){}@Override public void onTextChanged(CharSequence value,int start,int before,int count){change.accept(value.toString());}@Override public void afterTextChanged(Editable value){}});return input;}
 private String disclosure(){return t("部署后及每次重新测试都会通过代理访问 www.gstatic.com 验证 HTTPS，访问 1.1.1.1 查询出口 IP，并从 speed.cloudflare.com 下载测速（最多约 10 MB、12 秒）。这些服务看到服务器 IP、时间和请求地址，不会收到 SSH 凭据或线路密钥；设备和服务器都会消耗流量。","After setup and on each retest, the proxy contacts www.gstatic.com to verify HTTPS, 1.1.1.1 for the exit IP, and speed.cloudflare.com for speed (up to about 10 MB and 12 seconds). These services see the server IP, time and request address, not credentials. Both device and server use data.");}
 private void render(){if(closed){return;}body.removeAllViews();scanButton=null;
  FrameLayout bar=new FrameLayout(this);body.addView(bar);TextView title=new TextView(this);title.setText(t("添加我的云主机","Add My Server"));title.setTextSize(17);title.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);bar.addView(title,new FrameLayout.LayoutParams(-2,-2,android.view.Gravity.CENTER));
  if(stage!=Stage.SAVING&&stage!=Stage.DEPLOYING){Button close=new Button(this,null,android.R.attr.borderlessButtonStyle);close.setAllCaps(false);close.setText(stage==Stage.SAVED?t("完成","Done"):t("关闭","Close"));close.setMinWidth(dp(48));close.setMinimumWidth(dp(48));close.setTextColor(getColor(R.color.home_card_accent));close.setOnClickListener(view->exitWizard());bar.addView(close,new FrameLayout.LayoutParams(-2,dp(48),android.view.Gravity.START));}else bar.setMinimumHeight(dp(48));
  if(!error.isEmpty())text(body,error,16);
  switch(stage){
   case SERVER:
    View target=form.view();if(target.getParent()!=null){((ViewGroup)target.getParent()).removeView(target);}body.addView(target);
    scanButton=action(body,t("下一步：核对服务器指纹","Next: Check the Server Fingerprint"),this::scan);scanButton.setGravity(android.view.Gravity.START|android.view.Gravity.CENTER_VERTICAL);scanButton.setPaddingRelative(dp(16),0,dp(16),0);scanButton.setMinHeight(dp(48));scanButton.setTextSize(17);scanButton.setTypeface(android.graphics.Typeface.DEFAULT);scanButton.setLetterSpacing(0);scanButton.setStateListAnimator(null);scanButton.setBackground(new android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf(0x225b808a),HomeCard.shape(getColor(R.color.home_card_surface),dp(12)),null));scanButton.setTextColor(new android.content.res.ColorStateList(new int[][]{{-android.R.attr.state_enabled},{}},new int[]{getColor(R.color.home_card_tertiary),getColor(R.color.home_card_accent)}));LinearLayout.LayoutParams nextLayout=new LinearLayout.LayoutParams(-1,-2);nextLayout.topMargin=dp(24);scanButton.setLayoutParams(nextLayout);scanButton.setEnabled(form.valid());break;
   case KEY:
    text(body,host+":"+sshPort+" · "+key.optString("algorithm"),17);text(body,key.optString("fingerprint"),18).setTextIsSelectable(true);
    text(body,t("请在可信的云主机控制台独立核对 SSH 主机密钥，仅在指纹一致时继续。","Independently check the SSH host key in your trusted server console. Continue only if the fingerprints match."),16);text(body,key.optString("file"),14);
    action(body,t("指纹一致，登录并检查","It matches — sign in and inspect"),this::inspect);action(body,t("返回修改","Edit server"),this::restart);break;
   case REVIEW: review();break;
   case DEPLOYING: text(body,t("正在部署","Deploying"),18);progress=text(body,"",16);progress.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);showEvents();Button cancel=action(body,t("取消并撤销","Cancel and undo"),this::cancelDeploy);cancel.setEnabled(!cancelling);break;
   case VERIFIED: case UNVERIFIED:
    text(body,line.optString("ss_server")+":"+line.optInt("ss_port"),18);
    if(stage==Stage.VERIFIED){text(body,String.format(Locale.getDefault(),"HTTPS · %d ms · %.2f Mbps",measurement.optLong("latency_ms"),measurement.optDouble("mbps")),16);if(!measurement.optString("exit_ip").isEmpty()){text(body,t("出口 IP：","Exit IP: ")+measurement.optString("exit_ip"),16);}field(t("线路名称","Line name"),lineName,false,value->lineName=value);action(body,t("保存线路","Save line"),this::save);}
    else text(body,t("尚未验证，不能保存。请检查云服务商是否允许代理端口的 TCP 和 UDP 流量。","Not verified; saving is disabled. Check that your provider allows TCP and UDP on the proxy port."),16);
    text(body,disclosure(),14);action(body,t("重新测试","Test again"),this::verify);break;
   case SCANNING:text(body,t("正在读取 SSH 主机密钥…","Reading SSH host key…"),16);break;
   case INSPECTING:text(body,t("正在只读检查服务器…","Inspecting the server (read only)…"),16);break;
   case PLANNING:text(body,t("正在生成改动清单…","Preparing the change plan…"),16);break;
   case VERIFYING:text(body,t("正在通过新代理验证 HTTPS 并测速…","Verifying HTTPS and measuring speed through the new proxy…"),16);break;
   case SAVING:text(body,t("正在加密保存线路…","Saving the encrypted line…"),16);break;
   case SAVED:text(body,t("线路已保存，未更改当前场景。","Line saved. Your current scenario is unchanged."),16);break;
   case UNAVAILABLE:text(body,unavailable(),16);break;
  }
 }
 private void call(Stage busy,Stage fallback,Call request,Success success){stage=busy;error="";render();worker.execute(()->{
  if(closed){return;}JSONObject data=null;String message=unavailable();try{JSONObject reply=new JSONObject(request.run());if(Boolean.TRUE.equals(reply.get("ok"))){data=reply.getJSONObject("data");}else message=required(reply.getJSONObject("error"),english?"message_en":"message");}catch(Exception|LinkageError ignored){}
  JSONObject payload=data;String failure=message;runOnUiThread(()->{if(closed||isFinishing()||stage!=busy)return;
   if(payload!=null){try{success.accept(payload);return;}catch(Exception invalid){error=unavailable();}}else error=failure;
   stage=fallback;if(fallback==Stage.SERVER){resetSession();}render();
  });});}
 private void scan(){if(stage!=Stage.SERVER||!form.valid()){return;}try{JSONObject target=form.target("");host=required(target,"host");user=required(target,"user");sshPort=target.getInt("port");
   String request=new JSONObject().put("host",host).put("user",user).put("port",sshPort).toString();call(Stage.SCANNING,Stage.SERVER,()->backend.scanHostKey(request),data->{if(!required(data,"fingerprint").matches("SHA256:[A-Za-z0-9+/]{43}")){throw new JSONException("Invalid fingerprint");}required(data,"algorithm");key=data;stage=Stage.KEY;render();});
  }catch(JSONException invalid){error=unavailable();render();}}
 private void inspect(){if(stage!=Stage.KEY){return;}try{String fingerprint=key.getString("fingerprint");JSONObject target=form.target(fingerprint);
   if(!host.equals(required(target,"host"))||!user.equals(required(target,"user"))||sshPort!=target.getInt("port")||!fingerprint.equals(required(target,"host_key_fingerprint"))){throw new JSONException("Target changed");}String request=target.toString();form.clearSecrets();
   call(Stage.INSPECTING,Stage.SERVER,()->backend.connectAndInspect(request),data->{if(!fingerprint.equals(required(data.getJSONObject("host_key"),"fingerprint"))){throw new JSONException("Key mismatch");}list(data,"blocking");list(data,"notes");report=data;portText=String.valueOf(data.getInt("suggested_port"));stage=Stage.REVIEW;if(list(data,"blocking").length()==0&&port()>0){buildPlan();}else render();});
  }catch(JSONException invalid){restart();}}
 private int port(){try{int value=Integer.parseInt(portText);return value>=1024&&value<=65535?value:-1;}catch(NumberFormatException invalid){return -1;}}
 private void review(){try{text(body,report.optString("system")+" · "+report.optString("architecture")+" · "+report.optString("privilege"),17);if(report.has("sing_box_version"))text(body,"sing-box "+report.getString("sing_box_version"),15);
   for(String kind:new String[]{"blocking","notes"}){JSONArray items=list(report,kind);for(int index=0;index<items.length();index++)text(body,required(items.getJSONObject(index),english?"message_en":"message"),16);}
   if(list(report,"blocking").length()==0){JSONObject existing=report.optJSONObject("existing");if(existing!=null)text(body,t("保留此端口可复用已有代理：","Keep this port to reuse the existing proxy: ")+existing.getInt("port"),16);
    field(t("代理端口（TCP 和 UDP）","Proxy port (TCP and UDP)"),portText,true,value->{portText=value;plan=null;titles.clear();planArea.removeAllViews();});action(body,t("按此端口生成改动清单","Update plan for this port"),this::buildPlan);planArea=column();body.addView(planArea);if(plan!=null)showPlan();}
  }catch(JSONException invalid){plan=null;planArea=null;text(body,unavailable(),16);}action(body,t("返回修改","Edit server"),this::restart);}
 private void buildPlan(){if(stage!=Stage.REVIEW){return;}int requested=port();plan=null;titles.clear();if(requested<0){error=t("请输入 1024–65535 之间的端口。","Enter a port between 1024 and 65535.");render();return;}
  call(Stage.PLANNING,Stage.REVIEW,()->backend.plan(requested),data->{if(data.getInt("port")!=requested||port()!=requested){throw new JSONException("Port mismatch");}required(data,"method");JSONArray steps=list(data,"steps");if(steps.length()==0&&!data.getBoolean("reuse")){throw new JSONException("Empty plan");}for(int index=0;index<steps.length();index++){JSONObject step=steps.getJSONObject(index);titles.put(required(step,"id"),required(step,english?"title_en":"title"));}plan=data;stage=Stage.REVIEW;render();});}
 private void showPlan()throws JSONException{text(planArea,t("仅在你确认后，才会通过 SSH 安装或复用服务；需要时从 deb.sagernet.org 下载 sing-box。","Only after confirmation will SSH set up or reuse the service and install sing-box from deb.sagernet.org if needed."),14);JSONArray steps=list(plan,"steps");text(planArea,t("将在服务器上做的改动","Changes to your server"),18);if(steps.length()==0)text(planArea,t("无需改动，复用已有代理。","No changes needed; reuse the existing proxy."),16);
  for(int index=0;index<steps.length();index++){JSONObject step=steps.getJSONObject(index);text(planArea,(index+1)+". "+titles.get(step.getString("id")),16);if(step.has("detail"))text(planArea,step.getString("detail"),14);}text(planArea,disclosure(),14);action(planArea,plan.getBoolean("reuse")?t("确认并使用已有代理","Confirm and use existing proxy"):t("确认并部署","Confirm and deploy"),this::deploy);}
 private void deploy(){if(stage!=Stage.REVIEW||plan==null||port()!=plan.optInt("port")){return;}final int requested=port();final String method=plan.optString("method");events.clear();cancelling=false;
  call(Stage.DEPLOYING,Stage.SERVER,()->{if(closed||cancelling){throw new IllegalStateException();}return backend.deploy(requested,this::event);},data->{if(cancelling){stage=Stage.SERVER;resetSession();error=t("部署已在取消前完成。未保存线路；请重新检查服务器。","Setup finished before cancellation. No line was saved; inspect the server again.");render();return;}String server=required(data,"server");String expected=host.startsWith("[")&&host.endsWith("]")?host.substring(1,host.length()-1):host;
   if(!server.equals(expected)||requested!=data.getInt("port")||!method.equals(required(data,"method"))){throw new JSONException("Result mismatch");}line=new JSONObject().put("type","shadowsocks").put("enabled",true).put("id",UUID.randomUUID().toString()).put("name",defaultName()).put("ss_server",server).put("ss_port",requested).put("ss_password",required(data,"password")).put("ss_method",method);lineName=defaultName();worker.execute(backend::close);verify();});}
 private String defaultName(){return t("云主机 · ","My Server · ")+host;}
 private void requestCancel(){if(backend!=null&&cancelTask==null){backend.cancel();cancelTask=canceller.scheduleWithFixedDelay(backend::cancel,100,200,TimeUnit.MILLISECONDS);}}
 private void cancelDeploy(){if(stage==Stage.DEPLOYING&&!cancelling){cancelling=true;requestCancel();render();}}
 private void event(String json){try{JSONObject event=new JSONObject(json);String step=required(event,"step"),status=required(event,"status");runOnUiThread(()->{if(closed||stage!=Stage.DEPLOYING){return;}events.put(step,status);showEvents();});}catch(JSONException ignored){}}
 private void showEvents(){StringBuilder message=new StringBuilder();for(String step:events.keySet()){String status=events.get(step);switch(status){case "running":status=t("进行中","Running");break;case "done":status=t("完成","Done");break;case "failed":status=t("失败","Failed");break;case "rolling_back":status=t("正在撤销","Undoing");break;case "rolled_back":status=t("已撤销","Undone");break;default:continue;}message.append(titles.getOrDefault(step,step.equals("prepare")?t("准备配置目录","Prepare configuration folder"):step)).append(": ").append(status).append('\n');}if(cancelling){message.append(t("正在等待取消结果…","Waiting for cancellation…"));}progress.setText(message);}
 private void verify(){if(line==null||!(stage==Stage.DEPLOYING||stage==Stage.VERIFIED||stage==Stage.UNVERIFIED)){return;}String probe=line.toString();measurement=null;call(Stage.VERIFYING,Stage.UNVERIFIED,()->Libbox.probeStandaloneLineThroughput(probe,40000),data->{if(data.getLong("latency_ms")<0||data.getLong("download_bytes")<0||data.getLong("download_ms")<0||!Double.isFinite(data.getDouble("mbps"))||data.getDouble("mbps")<0){throw new JSONException("Invalid measurement");}measurement=data;stage=Stage.VERIFIED;render();});}
 private void save(){if(stage!=Stage.VERIFIED||measurement==null||line==null){return;}String name=lineName.trim().isEmpty()?defaultName():lineName.trim();final String verified=line.toString();stage=Stage.SAVING;error="";render();worker.execute(()->{boolean success=false;try{
   synchronized(MobileSelection.class){synchronized(ProfileStore.class){if(closed||TunnelService.active||TunnelService.settingUp){throw new IllegalStateException();}ProfileStore store=new ProfileStore(this);String expected=store.load();JSONObject draft=new JSONObject(expected);draft.getJSONArray("lines").put(new JSONObject(verified).put("name",name));store.saveIdleResource(expected,draft.toString());success=true;}}
  }catch(Exception|LinkageError ignored){}boolean saved=success;runOnUiThread(()->{if(closed){return;}if(saved){line=null;form.clearSecrets();stage=Stage.SAVED;}else{stage=Stage.VERIFIED;error=t("保存失败。请确认已断开连接，且当前配置允许修改。","Not saved. Disconnect and check that the current profile allows edits.");}render();});});}
 private void resetSession(){if(cancelTask!=null){cancelTask.cancel(false);cancelTask=null;}key=null;report=null;plan=null;line=null;measurement=null;cancelling=false;titles.clear();events.clear();form.clearSecrets();worker.execute(backend::close);}
 private void restart(){stage=Stage.SERVER;error="";resetSession();render();}
 private void release(){if(closed){return;}closed=true;if(form!=null){form.clearSecrets();}line=null;measurement=null;requestCancel();worker.execute(()->{try{if(backend!=null)backend.close();}finally{canceller.shutdownNow();}});worker.shutdown();}
 private void exitWizard(){if(stage==Stage.SAVING){return;}release();finish();}
 @Override public void onBackPressed(){if(stage==Stage.DEPLOYING){cancelDeploy();return;}exitWizard();}
 @Override protected void onDestroy(){release();super.onDestroy();}
}
