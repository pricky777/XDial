package com.xd.xdial.android;

import android.content.Context;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.util.TypedValue;
import android.view.Gravity;
import android.widget.*;

final class SettingsForm {
 private final LinearLayout root;
 private final Context context;
 private final boolean dark;
 private final int ink,secondary,accent;

 SettingsForm(LinearLayout root,boolean dark){
  this.root=root;context=root.getContext();this.dark=dark;
  ink=dark?0xffedf3f3:0xff1e3033;secondary=dark?0xffbdcbcc:0xff47595d;accent=dark?0xffa7dad7:0xff245c60;
 }
 private int dp(int size){return Math.round(size*context.getResources().getDisplayMetrics().density);}
 private TextView label(String text,int size,int color){TextView view=new TextView(context);view.setText(text);view.setTextSize(size);view.setTextColor(color);return view;}
 private void heading(TextView view){view.setTypeface(null,Typeface.BOLD);if(Build.VERSION.SDK_INT>=28)view.setAccessibilityHeading(true);}
 void header(String title,String done,Runnable close){
  FrameLayout bar=new FrameLayout(context);root.addView(bar);
  TextView name=label(title,17,ink);heading(name);bar.addView(name,new FrameLayout.LayoutParams(-2,-2,Gravity.CENTER));
  Button action=button(done,close);action.setTextColor(accent);action.setGravity(Gravity.END|Gravity.CENTER_VERTICAL);action.setMinWidth(dp(48));action.setMinimumWidth(dp(48));action.setPaddingRelative(dp(8),dp(4),dp(8),dp(4));action.setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));action.setLetterSpacing(0);bar.addView(action,new FrameLayout.LayoutParams(-2,-2,Gravity.END|Gravity.CENTER_VERTICAL));
  if(Build.VERSION.SDK_INT>=28)root.setAccessibilityPaneTitle(title);
 }
 void navigation(String title,String parent,Runnable back){FrameLayout bar=new FrameLayout(context);root.addView(bar,new LinearLayout.LayoutParams(-1,dp(50)));TextView caption=label(title,17,ink);heading(caption);bar.addView(caption,new FrameLayout.LayoutParams(-2,-2,Gravity.CENTER));Button action=button("‹ "+parent,back);action.setTextColor(accent);action.setPaddingRelative(0,0,dp(4),0);bar.addView(action,new FrameLayout.LayoutParams(-2,-1,Gravity.START));}
 LinearLayout group(String name){
  TextView title=label(name,14,secondary);heading(title);title.setPadding(dp(12),dp(20),dp(12),dp(6));root.addView(title);
  LinearLayout rows=new LinearLayout(context);rows.setOrientation(LinearLayout.VERTICAL);
  GradientDrawable surface=new GradientDrawable();surface.setColor(dark?0xff293639:0xffffffff);surface.setCornerRadius(dp(10));rows.setBackground(surface);rows.setClipToOutline(true);
  GradientDrawable divider=new GradientDrawable();divider.setColor(dark?0xff455356:0xffdce3e4);divider.setSize(1,dp(1));rows.setDividerDrawable(divider);rows.setShowDividers(LinearLayout.SHOW_DIVIDER_MIDDLE);rows.setDividerPadding(dp(16));root.addView(rows);return rows;
 }
 private void row(TextView view){view.setMinHeight(dp(48));view.setPaddingRelative(dp(16),dp(10),dp(16),dp(10));view.setGravity(Gravity.START|Gravity.CENTER_VERTICAL);view.setTextSize(16);view.setTextColor(ink);}
 private Button button(String title,Runnable action){
  Button view=new Button(context);view.setStateListAnimator(null);view.setAllCaps(false);view.setText(title);row(view);
  TypedValue selectable=new TypedValue();if(context.getTheme().resolveAttribute(android.R.attr.selectableItemBackground,selectable,true))view.setBackgroundResource(selectable.resourceId);
  view.setOnClickListener(clicked->action.run());return view;
 }
 Button action(LinearLayout group,String title,Runnable action){Button view=button(title,action);group.addView(view);return view;}
 Button icon(LinearLayout group,String title,int resource,boolean link,Runnable action){Button item=action(group,title,action);android.graphics.drawable.Drawable image=context.getDrawable(resource).mutate();image.setTint(accent);image.setBounds(0,0,dp(22),dp(22));android.graphics.drawable.Drawable arrow=link?context.getDrawable(R.drawable.home_chevron).mutate():null;if(arrow!=null){arrow.setTint(secondary);arrow.setBounds(0,0,dp(12),dp(16));}item.setCompoundDrawablesRelative(image,null,arrow,null);item.setCompoundDrawablePadding(dp(16));item.setTextColor(link?ink:accent);return item;}
 void detail(LinearLayout group,String title,String value,int resource,Runnable action){LinearLayout line=new LinearLayout(context);line.setGravity(Gravity.CENTER_VERTICAL);line.setMinimumHeight(dp(48));line.setPaddingRelative(dp(16),dp(8),dp(16),dp(8));group.addView(line);ImageView image=new ImageView(context);image.setImageResource(resource);image.setColorFilter(accent);line.addView(image,dp(22),dp(22));TextView name=label(title,16,ink);name.setPaddingRelative(dp(16),0,0,0);line.addView(name,new LinearLayout.LayoutParams(0,-2,1));line.addView(label(value,16,action==null?secondary:accent));if(action!=null){line.setFocusable(true);line.setOnClickListener(view->action.run());}}
 TextView status(LinearLayout group,String title){LinearLayout line=new LinearLayout(context);line.setGravity(Gravity.CENTER_VERTICAL);line.setPaddingRelative(dp(16),dp(10),dp(16),dp(10));line.setMinimumHeight(dp(48));group.addView(line);line.addView(label(title,16,ink),new LinearLayout.LayoutParams(0,-2,1));TextView value=label("",16,secondary);value.setMaxWidth(dp(180));value.setGravity(Gravity.END);line.addView(value);return value;}
 Switch toggle(LinearLayout group,String title){Switch view=new Switch(context);row(view);view.setSwitchPadding(dp(12));view.setText(title);group.addView(view);return view;}
 void value(LinearLayout group,String text){TextView view=label(text,16,ink);row(view);group.addView(view);}
 void foot(String text){TextView view=label(text,14,secondary);view.setPadding(dp(12),dp(6),dp(12),0);root.addView(view);}
 void passage(LinearLayout parent,String text,boolean report){
  TextView view=label(text,report?15:16,ink);view.setPadding(dp(16),dp(12),dp(16),dp(12));view.setLineSpacing(dp(2),1);view.setTextIsSelectable(true);
  if(report){view.setTypeface(Typeface.MONOSPACE);}parent.addView(view);
 }
}
