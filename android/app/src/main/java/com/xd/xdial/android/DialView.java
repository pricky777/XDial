package com.xd.xdial.android;

import android.animation.ValueAnimator;
import android.content.Context;
import android.content.res.Configuration;
import android.database.ContentObserver;
import android.graphics.*;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.provider.Settings;
import android.view.*;
import android.view.accessibility.AccessibilityNodeInfo;

/** Native rotary gesture; no network or scenario decisions live in the view. */
final class DialView extends View {
 private static final float DISC=6.6f, ORBIT=4.65f, HOLE=1.1f, HUB=2.4f, STOP=47.5f, BAR=1.2f, PITCH=3.39f;
 private static final int[] SEQUENCE={1,0,3,2,0,4};
 private final float[] angles=new float[6], limits=new float[6];
 private final Paint paint=new Paint(Paint.ANTI_ALIAS_FLAG);
 private final int ink,accent,slop;
 enum Phase { IDLE, WORKING, ATTENTION, CONNECTED }
 private enum Stage { GAP, PULL, HOLD, BACK }
 private Phase phase=Phase.IDLE;
 private Stage stage=Stage.GAP;
 private int sequence,active=-1,candidate=-1;
 private float rotation,elapsed,downX,downY,lastAngle;
 private boolean moved,atStop,manualReturn;
 private long lastFrame;
 private static final double PRESS_DECAY=.62*2*Math.PI/.3, PRESS_FREQUENCY=2*Math.PI/.3*Math.sqrt(1-.62*.62);
 private float pressScale=1,pressTarget=1,pressVelocity;
 private long pressTime;
 private long feedbackUntil;
 private final Runnable releasePulse=()->{if(!isPressed()){updatePress(SystemClock.uptimeMillis(),ValueAnimator.areAnimatorsEnabled());pressTarget=1;invalidate();}};
 private final ContentObserver motionObserver=new ContentObserver(new Handler(Looper.getMainLooper())) {
  @Override public void onChange(boolean selfChange){invalidate();}
 };
 DialView(Context context) {
  super(context);setLayerType(View.LAYER_TYPE_SOFTWARE,null);setClickable(true);setFocusable(true);setContentDescription(context.getString(R.string.hh_connect));
  ink=color(android.R.attr.textColorPrimary);accent=color(android.R.attr.colorAccent);
  slop=ViewConfiguration.get(context).getScaledTouchSlop();
  float spacing=2*asinDegrees(PITCH/(2*ORBIT));
  float last=STOP+asinDegrees((PITCH-HOLE+BAR/2)/ORBIT);
  float contact=STOP-asinDegrees((HOLE+BAR/2+.12f)/ORBIT);
  for(int index=0;index<angles.length;index++){
   angles[index]=last+spacing*(angles.length-1-index);
   limits[index]=(contact-angles[index]+360)%360;
  }
 }
 private static float asinDegrees(float ratio){return (float)Math.toDegrees(Math.asin(ratio));}
 private int color(int attr) {
  android.content.res.TypedArray values=getContext().obtainStyledAttributes(new int[]{attr});
  int result=values.getColor(0,Color.GRAY);values.recycle();return result;
 }
 void show(Phase next,String action){
  if(!action.contentEquals(getContentDescription()))setContentDescription(action);
  if(SystemClock.uptimeMillis()<feedbackUntil && next!=Phase.ATTENTION)next=Phase.WORKING;
  if(phase==next)return;
  if(isShown() && isAttachedToWindow()){
   if(next==Phase.CONNECTED)performHapticFeedback(android.os.Build.VERSION.SDK_INT>=30?HapticFeedbackConstants.CONFIRM:HapticFeedbackConstants.CONTEXT_CLICK);
   else if(next==Phase.WORKING || phase==Phase.WORKING)performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK);
  }
  phase=next;active=candidate=-1;manualReturn=false;stage=rotation>0?Stage.BACK:Stage.GAP;
  sequence=0;elapsed=0;lastFrame=0;invalidate();
 }
 void actionStarted(){
  if(!ValueAnimator.areAnimatorsEnabled())return;
  feedbackUntil=SystemClock.uptimeMillis()+450;
  show(Phase.WORKING,getContentDescription().toString());
 }
 private float scale(){return Math.min(getWidth(),getHeight())*.43f/DISC;}
 private static float cos(float angle){return (float)Math.cos(Math.toRadians(angle));}
 private static float sin(float angle){return (float)Math.sin(Math.toRadians(angle));}
 private static int alpha(int color,int opacity){return (color&0xffffff)|(opacity<<24);}
 private void fill(int color){paint.setStyle(Paint.Style.FILL);paint.setColor(color);}
 private void stroke(int color,float width){paint.setStyle(Paint.Style.STROKE);paint.setColor(color);paint.setStrokeWidth(width);paint.setStrokeCap(Paint.Cap.ROUND);}
 @Override public void setPressed(boolean pressed){
  if(pressed!=isPressed()){
   long now=SystemClock.uptimeMillis();
   updatePress(now,ValueAnimator.areAnimatorsEnabled());
   pressTarget=pressed?.955f:1;pressTime=now;invalidate();
  }
  super.setPressed(pressed);
 }
 private boolean updatePress(long now,boolean motion){
  if(!motion){pressScale=1;pressVelocity=0;pressTime=now;return false;}
  if(pressScale==pressTarget && pressVelocity==0)return false;
  double seconds=(now-pressTime)/1000.0,offset=pressScale-pressTarget;
  double sine=Math.sin(PRESS_FREQUENCY*seconds),cosine=Math.cos(PRESS_FREQUENCY*seconds),decay=Math.exp(-PRESS_DECAY*seconds);
  double quadrature=(pressVelocity+PRESS_DECAY*offset)/PRESS_FREQUENCY;
  double nextOffset=decay*(offset*cosine+quadrature*sine);
  pressVelocity=(float)(decay*PRESS_FREQUENCY*(quadrature*cosine-offset*sine)-PRESS_DECAY*nextOffset);
  pressTime=now;pressScale=(float)(pressTarget+nextOffset);
  if(Math.abs(nextOffset)<.0001 && Math.abs(pressVelocity)<.002){pressScale=pressTarget;pressVelocity=0;return false;}
  return true;
 }
 @Override protected void onDraw(Canvas canvas) {
  super.onDraw(canvas);
  boolean motion=ValueAnimator.areAnimatorsEnabled();
  long now=SystemClock.uptimeMillis();
  if(motion){
   float dt=lastFrame==0?0:Math.min(.05f,(now-lastFrame)/1000f);
   advance(dt);
  }else if(phase==Phase.WORKING || active<0){
   rotation=0;active=-1;manualReturn=false;stage=Stage.GAP;elapsed=0;
  }
  boolean animating=motion && (phase==Phase.WORKING || (active<0 && rotation>0));
  lastFrame=animating?now:0;
  float unit=scale();if(unit<=0)return;
  boolean dark=(getResources().getConfiguration().uiMode&Configuration.UI_MODE_NIGHT_MASK)==Configuration.UI_MODE_NIGHT_YES;
  boolean lit=phase==Phase.CONNECTED || phase==Phase.ATTENTION;
  int tint=phase==Phase.CONNECTED?0xff259474:phase==Phase.ATTENTION?0xffb66c26:accent;
  int face=lit?tint:dark?0xff39464a:Color.WHITE;
  canvas.save();canvas.translate(getWidth()/2f,getHeight()/2f);canvas.scale(unit,unit);
  boolean pressing=updatePress(now,motion);
  canvas.scale(pressScale,pressScale);
  float width=Math.max(dp(2.5f)/unit,DISC*.028f),ring=DISC+Math.max(dp(9)/unit,DISC*.11f)-width/2;
  fill(alpha(tint,lit?76:phase==Phase.WORKING?51:12));paint.setShadowLayer(.6f,0,0,paint.getColor());canvas.drawCircle(0,0,ring,paint);paint.clearShadowLayer();
  stroke(lit?tint:alpha(ink,phase==Phase.IDLE?18:50),width);canvas.drawCircle(0,0,ring,paint);
  if(phase==Phase.WORKING){stroke(tint,width);canvas.drawArc(-ring,-ring,ring,ring,motion?(now%1600)*.225f:-90,94,false,paint);}
  fill(face);paint.setShadowLayer(.4f,0,.2f,0x24000000);canvas.drawCircle(0,0,DISC,paint);paint.clearShadowLayer();
  for(int index=0;index<angles.length;index++){
   float angle=angles[index]+rotation;
   fill(lit?0xf0ffffff:index==active?tint:alpha(ink,41));
   canvas.drawCircle(cos(angle)*ORBIT,sin(angle)*ORBIT,HOLE,paint);
   if(lit && index==active){fill(alpha(tint,140));canvas.drawCircle(cos(angle)*ORBIT,sin(angle)*ORBIT,HOLE,paint);}
  }
  float inner=3.43f+BAR/2,outer=6.25f-BAR/2;
  if(lit){stroke(tint,BAR+dp(5)/unit);drawStop(canvas,inner,outer);}
  stroke(lit?0xf0ffffff:alpha(ink,102),BAR);drawStop(canvas,inner,outer);
  fill(lit?0x33ffffff:face);paint.setShadowLayer(.28f,0,.14f,0x23000000);canvas.drawCircle(0,0,HUB,paint);paint.clearShadowLayer();
  stroke(lit?0x61ffffff:alpha(ink,40),dp(1)/unit);canvas.drawCircle(0,0,HUB,paint);
  stroke(lit?Color.WHITE:phase==Phase.WORKING?tint:getResources().getColor(R.color.home_card_accent,getContext().getTheme()),.22f);
  canvas.drawArc(-.88f,-.88f,.88f,.88f,-52,284,false,paint);canvas.drawLine(0,-1,0,-.1f,paint);
  canvas.restore();if(animating || pressing)postInvalidateOnAnimation();
 }
 private void drawStop(Canvas canvas,float inner,float outer){canvas.drawLine(cos(STOP)*inner,sin(STOP)*inner,cos(STOP)*outer,sin(STOP)*outer,paint);}
 private float dp(float value){return value*getResources().getDisplayMetrics().density;}
 private void advance(float dt){
  if(phase!=Phase.WORKING){if(active<0 && rotation>0){unwind(dt);}return;}
  elapsed+=dt;
  switch(stage){
   case GAP:
    if(elapsed>=.16f){active=SEQUENCE[sequence];sequence=(sequence+1)%SEQUENCE.length;stage=Stage.PULL;elapsed=0;}break;
   case PULL:
    float target=limits[active],progress=Math.min(1,elapsed/(.22f+target/520));
    rotation=target*progress*progress*(3-2*progress);
    if(progress==1){stage=Stage.HOLD;elapsed=0;}break;
   case HOLD:
    if(elapsed>=.1f){active=-1;stage=Stage.BACK;elapsed=0;}break;
   case BACK:
    unwind(dt);if(rotation==0){stage=Stage.GAP;elapsed=0;}break;
  }
 }
 private void unwind(float dt){
  float next=Math.max(0,rotation-330*dt);
  if(manualReturn){
   if(next==0){performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK);manualReturn=false;}
   else tick(next);
  }
  rotation=next;
 }
 private void tick(float next){if((int)(next/30)!=(int)(rotation/30))performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK);}
 private int holeAt(float x,float y){
  float closest=1.5f*HOLE;int best=-1;
  for(int index=0;index<angles.length;index++){
   float angle=angles[index]+rotation;
   float distance=(float)Math.hypot(x-cos(angle)*ORBIT,y-sin(angle)*ORBIT);
   if(distance<=closest){best=index;closest=distance;}
  }
  return best;
 }
 @Override public boolean onTouchEvent(MotionEvent event) {
  if(!isEnabled() || scale()<=0)return false;
  float x=(event.getX()-getWidth()/2f)/scale(),y=(event.getY()-getHeight()/2f)/scale();
  float angle=(float)Math.toDegrees(Math.atan2(y,x));
  switch(event.getActionMasked()) {
   case MotionEvent.ACTION_DOWN:
    if(Math.hypot(x,y)>DISC+Math.max(DISC*.11f,dp(9)/scale()))return false;
    downX=event.getX();downY=event.getY();lastAngle=angle;moved=false;atStop=false;
    candidate=phase==Phase.WORKING?-1:holeAt(x,y);
    setPressed(true);if(candidate>=0){getParent().requestDisallowInterceptTouchEvent(true);}invalidate();return true;
   case MotionEvent.ACTION_POINTER_DOWN:
    moved=true;candidate=-1;finishTouch();return true;
   case MotionEvent.ACTION_MOVE:
    if(!moved && Math.hypot(event.getX()-downX,event.getY()-downY)>slop){
     moved=true;setPressed(false);if(candidate>=0){active=candidate;manualReturn=false;}invalidate();
    }
    if(moved && candidate>=0 && active==candidate){
     float delta=(angle-lastAngle+540)%360-180;lastAngle=angle;
     if(Math.hypot(x,y)>HUB/2){
      float limit=limits[active],next=Math.min(limit,Math.max(0,rotation+delta));
      if(next>=limit && !atStop){atStop=true;performHapticFeedback(HapticFeedbackConstants.LONG_PRESS);}
      else {tick(next);if(next<limit-4)atStop=false;}
      rotation=next;invalidate();
     }
    }return true;
   case MotionEvent.ACTION_UP:
    boolean click=!moved && Math.hypot(event.getX()-downX,event.getY()-downY)<=slop;
    finishTouch();if(click){performClick();}return true;
   case MotionEvent.ACTION_CANCEL:finishTouch();return true;
  }
  return super.onTouchEvent(event);
 }
 private void finishTouch(){
  if(phase!=Phase.WORKING && active>=0){manualReturn=rotation>0;active=-1;lastFrame=0;}
  candidate=-1;setPressed(false);getParent().requestDisallowInterceptTouchEvent(false);invalidate();
 }
 @Override public boolean performClick(){
  removeCallbacks(releasePulse);
  if(ValueAnimator.areAnimatorsEnabled()){pressTime=SystemClock.uptimeMillis();pressTarget=.955f;postDelayed(releasePulse,90);invalidate();}
  super.performClick();return true;
 }
 @Override protected void onAttachedToWindow(){super.onAttachedToWindow();getContext().getContentResolver().registerContentObserver(Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE),false,motionObserver);}
 @Override protected void onDetachedFromWindow(){
  getContext().getContentResolver().unregisterContentObserver(motionObserver);
  active=candidate=-1;rotation=elapsed=0;sequence=0;stage=Stage.GAP;manualReturn=false;lastFrame=0;setPressed(false);super.onDetachedFromWindow();
 }
 @Override public void onInitializeAccessibilityNodeInfo(AccessibilityNodeInfo info){super.onInitializeAccessibilityNodeInfo(info);info.setClassName(android.widget.Button.class.getName());}
}
