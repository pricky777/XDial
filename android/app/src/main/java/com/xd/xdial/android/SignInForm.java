package com.xd.xdial.android;

import android.text.Editable;
import android.text.TextWatcher;
import android.widget.EditText;
import java.net.URI;
import java.net.URISyntaxException;

final class SignInForm {
 static boolean validEndpoint(String endpoint){
  try{
   URI uri=new URI(endpoint.contains("://")?endpoint:"https://"+endpoint);
   return "https".equalsIgnoreCase(uri.getScheme()) && uri.getHost()!=null
     && uri.getRawUserInfo()==null && uri.getRawQuery()==null && uri.getRawFragment()==null
     && (uri.getRawPath().isEmpty() || uri.getRawPath().equals("/"))
     && !uri.getRawAuthority().endsWith(":") && uri.getPort()!=0 && uri.getPort()<=65535;
  }catch(URISyntaxException invalid){return false;}
 }

 static void onChange(Runnable update,EditText... fields){
  TextWatcher watcher=new TextWatcher(){
   @Override public void beforeTextChanged(CharSequence text,int start,int count,int after){}
   @Override public void onTextChanged(CharSequence text,int start,int before,int count){}
   @Override public void afterTextChanged(Editable value){update.run();}
  };
  for(EditText field:fields)if(field!=null)field.addTextChangedListener(watcher);
  update.run();
 }
}
