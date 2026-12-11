package com.xd.xdial.android;

import android.app.Activity;
import android.content.Context;
import android.content.res.Configuration;
import android.content.res.Resources;
import java.util.Locale;

final class AppLanguage {
 private static final String STORE="display_preferences", KEY="interface_language";
 private AppLanguage(){}
 static String choice(Context context){return context.getSharedPreferences(STORE,Context.MODE_PRIVATE).getString(KEY,"system");}
 static void set(Context context,String choice){
  if(!"en".equals(choice)&&!"zh".equals(choice)&&!"system".equals(choice))throw new IllegalArgumentException("Unsupported language");
  context.getSharedPreferences(STORE,Context.MODE_PRIVATE).edit().putString(KEY,choice).apply();
 }
 static boolean english(Context context){String value=choice(context);return "en".equals(value)||("system".equals(value)&&!"zh".equals(Resources.getSystem().getConfiguration().getLocales().get(0).getLanguage()));}
 static Context wrap(Context context){Configuration config=new Configuration(context.getResources().getConfiguration());config.setLocale(english(context)?Locale.ENGLISH:Locale.SIMPLIFIED_CHINESE);return context.createConfigurationContext(config);}
}

abstract class LocalizedActivity extends Activity {
 @Override protected void attachBaseContext(Context base){super.attachBaseContext(AppLanguage.wrap(base));}
}
