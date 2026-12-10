package com.xd.xdial.android;

public final class TunnelNoticeSessionTest {
 private static void check(boolean condition,String event){if(!condition)throw new AssertionError(event);}

 public static void main(String[] args){
  TunnelNoticeSession session=new TunnelNoticeSession();
  check(!session.switched("idle"),"idle selection");
  session.begin();
  check(!session.end(),"startup failure or revoke before traffic");
  check(!session.ready("late"),"late readiness after failure");
  session.begin();
  check(!session.ready("home"),"initial connection");
  check(!session.switched("home"),"same scenario");
  check(session.switched("work"),"committed live change");
  check(!session.switched("work"),"duplicate commit");
  session.reconnect("home");
  check(session.ready("home"),"reconnect target now carrying traffic");
  check(!session.ready("home"),"repeated readiness");
  session.reconnect("work");
  check(!session.ready("other"),"survey superseded reconnect target");
  check(!session.ready("work"),"ordinary later recovery");
  session.reconnect("home");
  check(session.end(),"terminal failure after running");
  check(!session.ready("home"),"failed reconnect cannot post scenario");
  check(!session.end(),"failure followed by revoke or teardown");
  session.begin();session.ready("work");
  session.end();
  check(!session.end(),"explicit stop followed by revoke");
  check(!session.switched("late"),"commit callback after stop");
 }
}
