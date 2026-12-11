package com.xd.xdial.android;

import android.content.Context;
import android.view.Gravity;
import android.widget.LinearLayout;

final class HomeColumns extends LinearLayout {
 final LinearLayout connection,scenarios;
 private boolean wide;
 HomeColumns(Context context){super(context);setOrientation(VERTICAL);setGravity(Gravity.TOP|Gravity.CENTER_HORIZONTAL);connection=column(context);scenarios=column(context);}
 private LinearLayout column(Context context){LinearLayout result=new LinearLayout(context);result.setOrientation(VERTICAL);addView(result,new LayoutParams(-1,-2));return result;}
 @Override protected void onMeasure(int widthSpec,int heightSpec){
  int width=MeasureSpec.getSize(widthSpec);boolean nextWide=width>=HomeCard.dp(getContext(),660);
  if(nextWide!=wide){wide=nextWide;setOrientation(wide?HORIZONTAL:VERTICAL);
   LayoutParams first=new LayoutParams(wide?0:-1,-2,wide?1f:0f),second=new LayoutParams(wide?0:-1,-2,wide?1f:0f);
   if(wide){second.setMarginStart(HomeCard.dp(getContext(),32));second.topMargin=HomeCard.dp(getContext(),26);}connection.setLayoutParams(first);scenarios.setLayoutParams(second);
  }
  int limit=HomeCard.dp(getContext(),wide?1016:520);super.onMeasure(MeasureSpec.makeMeasureSpec(Math.min(width,limit),MeasureSpec.EXACTLY),heightSpec);
 }
}
