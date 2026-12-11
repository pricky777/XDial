package com.xd.xdial.android;

import android.app.Activity;
import android.app.Fragment;
import android.content.Intent;
import android.content.res.Configuration;
import android.graphics.Typeface;
import android.os.Build;
import android.text.Editable;
import android.text.InputType;
import android.text.TextWatcher;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.widget.*;
import org.json.JSONException;
import org.json.JSONObject;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;

public final class CloudHostForm {
 private final Activity host;
 private final boolean english;
 private final LinearLayout root,keyFields;
 private final EditText address,port,user,password,key,passphrase;
 private boolean useKey;
 private Runnable listener;
 private boolean clearing;
 private long keyRevision;

 public CloudHostForm(Activity activity,boolean english){
  host=activity;this.english=english;
  host.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
  root=column();root.setSaveFromParentEnabled(false);root.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
  if(Build.VERSION.SDK_INT>=29)root.setImportantForContentCapture(View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS);
  boolean dark=(activity.getResources().getConfiguration().uiMode&Configuration.UI_MODE_NIGHT_MASK)==Configuration.UI_MODE_NIGHT_YES;
  SettingsForm form=new SettingsForm(root,dark);LinearLayout group=form.group(t("你的服务器","Your server"));
  address=input(group,t("地址","Address"),t("IP 或域名","IP or domain"),InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_URI);
  port=input(group,t("SSH 端口","SSH port"),"22",InputType.TYPE_CLASS_NUMBER);port.setText("22");
  user=input(group,t("用户名","User name"),"root",InputType.TYPE_CLASS_TEXT);user.setText("root");
  LinearLayout authRow=row(group);String authTitle=t("登录方式","Sign in with");label(authRow,authTitle);
  TextView method=new TextView(host);method.setTextSize(16);method.setTextColor(host.getColor(R.color.home_card_secondary));authRow.addView(method);
  TextView arrows=new TextView(host);arrows.setText("⌃\n⌄");arrows.setIncludeFontPadding(false);arrows.setTextSize(12);arrows.setPaddingRelative(dp(6),0,0,0);arrows.setTextColor(host.getColor(R.color.home_card_secondary));authRow.addView(arrows);
  for(int index=0;index<authRow.getChildCount();index++)authRow.getChildAt(index).setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
  authRow.setFocusable(true);android.util.TypedValue ripple=new android.util.TypedValue();if(host.getTheme().resolveAttribute(android.R.attr.selectableItemBackground,ripple,true))authRow.setBackgroundResource(ripple.resourceId);
  authRow.setAccessibilityDelegate(new View.AccessibilityDelegate(){@Override public void onInitializeAccessibilityNodeInfo(View view,android.view.accessibility.AccessibilityNodeInfo info){super.onInitializeAccessibilityNodeInfo(view,info);info.setClassName(Button.class.getName());info.setCanOpenPopup(true);}});
  keyFields=column();keyFields.setDividerDrawable(group.getDividerDrawable().getConstantState().newDrawable());keyFields.setDividerPadding(dp(16));keyFields.setShowDividers(LinearLayout.SHOW_DIVIDER_MIDDLE);group.addView(keyFields);
  String keyHint=t("粘贴私钥（-----BEGIN … PRIVATE KEY-----）","Paste the private key (-----BEGIN … PRIVATE KEY-----)");
  key=editor(keyHint,InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_FLAG_MULTI_LINE|InputType.TYPE_TEXT_VARIATION_PASSWORD);key.setSingleLine(false);key.setMinLines(4);key.setTypeface(Typeface.MONOSPACE);key.setGravity(Gravity.TOP|Gravity.START);keyFields.addView(key);
  form.action(keyFields,t("从文件读取私钥…","Read Key from File…"),this::pickKey);
  int secret=InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_PASSWORD;
  passphrase=editor(t("私钥密码短语（如有）","Key passphrase (if any)"),secret);keyFields.addView(passphrase);
  password=editor(t("密码","Password"),secret);group.addView(password);
  keyFields.setVisibility(View.GONE);
  form.foot(t("支持 Ubuntu 20.04+ 和 Debian 12+（amd64、arm64），需要 root 或 sudo 权限。密码和私钥仅在本机内存中用于本次设置，不会保存或写入日志。","Ubuntu 20.04+ and Debian 12+ (amd64, arm64) with root or sudo access are supported. The password and private key are used only in this device’s memory for this setup; they are never saved or logged."));
  for(EditText field:new EditText[]{address,port,user,password,key,passphrase})field.addTextChangedListener(new TextWatcher(){
   @Override public void beforeTextChanged(CharSequence value,int start,int count,int after){}
   @Override public void onTextChanged(CharSequence value,int start,int before,int count){if(field==key){keyRevision++;}changed();}
   @Override public void afterTextChanged(Editable value){}
  });
  String passwordName=t("密码","Password"),keyName=t("私钥","Private key");method.setText(passwordName);authRow.setContentDescription(authTitle+": "+passwordName);
  authRow.setOnClickListener(anchor->{
   PopupMenu menu=new PopupMenu(host,anchor,Gravity.END);menu.getMenu().add(1,1,0,passwordName);menu.getMenu().add(1,2,1,keyName);menu.getMenu().setGroupCheckable(1,true,true);menu.getMenu().findItem(useKey?2:1).setChecked(true);
   menu.setOnMenuItemClickListener(item->{boolean next=item.getItemId()==2;if(next!=useKey){useKey=next;keyRevision++;method.setText(item.getTitle());authRow.setContentDescription(authTitle+": "+item.getTitle());keyFields.setVisibility(useKey?View.VISIBLE:View.GONE);password.setHint(useKey?t("sudo 密码（非 root 且需要时）","sudo password (if needed)"):passwordName);changed();}return true;});menu.show();
  });
 }
 private String t(String chinese,String en){return english?en:chinese;}
 private int dp(int size){return Math.round(size*host.getResources().getDisplayMetrics().density);}
 private LinearLayout column(){LinearLayout column=new LinearLayout(host);column.setOrientation(LinearLayout.VERTICAL);return column;}
 private LinearLayout row(LinearLayout parent){LinearLayout row=new LinearLayout(host);row.setMinimumHeight(dp(48));row.setPaddingRelative(dp(16),0,dp(16),0);row.setGravity(Gravity.CENTER_VERTICAL);parent.addView(row);return row;}
 private TextView label(LinearLayout row,String title){TextView label=new TextView(host);label.setText(title);label.setTextColor(host.getColor(R.color.home_card_ink));label.setTextSize(16);row.addView(label,new LinearLayout.LayoutParams(0,-2,1));return label;}
 private EditText editor(String hint,int type){EditText edit=new EditText(host);edit.setId(View.generateViewId());edit.setSaveEnabled(false);edit.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);edit.setSingleLine(true);edit.setInputType(type|InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);edit.setImeOptions(edit.getImeOptions()|EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING|EditorInfo.IME_FLAG_NO_EXTRACT_UI);edit.setBackground(null);edit.setPaddingRelative(dp(16),dp(8),dp(16),dp(8));edit.setMinHeight(dp(48));edit.setTextSize(16);edit.setTextColor(host.getColor(R.color.home_card_ink));edit.setHintTextColor(host.getColor(R.color.home_card_secondary));edit.setHint(hint);return edit;}
 private void place(LinearLayout row,TextView label,EditText edit){label.setLabelFor(edit.getId());edit.setPaddingRelative(dp(4),dp(8),0,dp(8));edit.setGravity(Gravity.END|Gravity.CENTER_VERTICAL);row.addView(edit,new LinearLayout.LayoutParams(0,-2,2));}
 private EditText input(LinearLayout group,String title,String hint,int type){LinearLayout row=row(group);TextView label=label(row,title);EditText edit=editor(hint,type);place(row,label,edit);return edit;}
 private void changed(){if(!clearing&&listener!=null)listener.run();}
 public View view(){return root;}
 public void onChange(Runnable callback){listener=callback;}
 private int portNumber(){try{return Integer.parseInt(port.getText().toString());}catch(NumberFormatException invalid){return -1;}}
 private static boolean hasText(CharSequence value){for(int index=0;index<value.length();index++){if(!Character.isWhitespace(value.charAt(index))&&!Character.isSpaceChar(value.charAt(index))){return true;}}return false;}
 public boolean valid(){int number=portNumber();return hasText(address.getText())&&hasText(user.getText())&&number>=1&&number<=65535&&(useKey?hasText(key.getText()):password.length()>0);}
 public JSONObject target(String fingerprint)throws JSONException{
  int number=portNumber();JSONObject target=new JSONObject().put("host",address.getText().toString().trim()).put("port",number<0?22:number).put("user",user.getText().toString().trim());
  if(fingerprint==null||fingerprint.trim().isEmpty())return target;
  target.put("host_key_fingerprint",fingerprint);
  if(useKey){
   target.put("private_key",key.getText().toString());if(passphrase.length()>0)target.put("passphrase",passphrase.getText().toString());
   if(password.length()>0)target.put("password",password.getText().toString());
  }else target.put("password",password.getText().toString());
  return target;
 }
 public void clearSecrets(){clearing=true;keyRevision++;try{password.setText("");key.setText("");passphrase.setText("");}finally{clearing=false;}changed();}

 private void pickKey(){
  if(host.getFragmentManager().isStateSaved())return;
  KeyPicker picker=new KeyPicker();picker.form=this;picker.revision=++keyRevision;
  host.getFragmentManager().beginTransaction().add(picker,null).commitNow();
  Intent pick=new Intent(Intent.ACTION_GET_CONTENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE).putExtra(Intent.EXTRA_LOCAL_ONLY,true);
  try{picker.startActivityForResult(pick,1);}catch(android.content.ActivityNotFoundException unavailable){picker.remove();key.setError(t("无法打开文件选择器","File picker unavailable"));}
 }
 public static final class KeyPicker extends Fragment {
  private CloudHostForm form;private long revision;
  private void remove(){if(isAdded()){getFragmentManager().beginTransaction().remove(this).commitAllowingStateLoss();}form=null;}
  @Override public void onActivityResult(int request,int result,Intent data){
   CloudHostForm owner=form;remove();
   if(request!=1||result!=Activity.RESULT_OK||data==null||data.getData()==null||owner==null||owner.keyRevision!=revision)return;
   android.net.Uri uri=data.getData();if(!"content".equals(uri.getScheme()))return;
   new Thread(()->{
    byte[] bytes=new byte[65536];int count=0;boolean read=false;
    try(InputStream stream=owner.host.getContentResolver().openInputStream(uri)){
     while(stream!=null&&count<bytes.length){int size=stream.read(bytes,count,bytes.length-count);if(size<0){read=true;break;}if(size==0){break;}count+=size;}
    }catch(Exception unavailable){read=false;}
    final int length=read?count:-1;
    owner.host.runOnUiThread(()->{try{
     if(owner.keyRevision!=revision||!owner.root.isAttachedToWindow()||!owner.useKey)return;
     if(length<0){owner.key.setError(owner.t("请选择小于 64 KiB 的可读私钥文件","Choose a readable private key smaller than 64 KiB"));}else owner.key.setText(new String(bytes,0,length,StandardCharsets.UTF_8));
    }finally{Arrays.fill(bytes,(byte)0);}});
   }).start();
  }
 }
}
