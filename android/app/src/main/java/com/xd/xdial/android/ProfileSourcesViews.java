package com.xd.xdial.android;

import android.graphics.Typeface;
import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.drawable.RippleDrawable;
import android.os.Build;
import android.view.Gravity;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

final class ProfileSourcesViews {
 private ProfileSourcesViews(){}

 static void label(LinearLayout parent,String text,int size,boolean heading){
  TextView label=new TextView(parent.getContext());label.setText(text);label.setTextSize(size);
  float density=parent.getResources().getDisplayMetrics().density;
  label.setPadding(0,Math.round((heading?12:2)*density),0,Math.round(8*density));
  label.setTextColor(parent.getContext().getColor(heading?R.color.home_card_ink:R.color.home_card_secondary));label.setLineSpacing(0,1.12f);
  if(heading){label.setTypeface(label.getTypeface(),Typeface.BOLD);if(Build.VERSION.SDK_INT>=28)label.setAccessibilityHeading(true);}
  parent.addView(label);
 }

 static Button action(LinearLayout parent,boolean primary,String text,Runnable callback){
  Context context=parent.getContext();Button button=new Button(context);
  int surface=context.getColor(R.color.home_card_surface),accent=context.getColor(R.color.home_card_accent);
  button.setAllCaps(false);button.setText(text);button.setStateListAnimator(null);button.setTextSize(16);
  button.setGravity((primary?Gravity.CENTER_HORIZONTAL:Gravity.START)|Gravity.CENTER_VERTICAL);
  button.setMinHeight(HomeCard.dp(context,48));button.setPaddingRelative(HomeCard.dp(context,16),HomeCard.dp(context,10),HomeCard.dp(context,16),HomeCard.dp(context,10));
  button.setTextColor(new ColorStateList(new int[][]{new int[]{-android.R.attr.state_enabled},new int[]{}},new int[]{primary?surface:context.getColor(R.color.home_card_secondary),primary?surface:accent}));
  button.setBackground(new RippleDrawable(ColorStateList.valueOf(0x335b808a),HomeCard.shape(primary?accent:surface,HomeCard.dp(context,14)),null));
  LinearLayout.LayoutParams params=new LinearLayout.LayoutParams(-1,-2);params.bottomMargin=HomeCard.dp(context,6);parent.addView(button,params);button.setOnClickListener(view->callback.run());return button;
 }

 static void enableButtons(LinearLayout group,boolean enabled){
  for(int index=0;index<group.getChildCount();index++){
   if(group.getChildAt(index) instanceof Button)group.getChildAt(index).setEnabled(enabled);
  }
 }
}
