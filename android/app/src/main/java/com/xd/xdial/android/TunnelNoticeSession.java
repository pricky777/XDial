package com.xd.xdial.android;

final class TunnelNoticeSession {
 private boolean open;
 private String running, reconnectTarget;

 synchronized void begin(){open=true;running=null;reconnectTarget=null;}

 synchronized void reconnect(String target){if(open&&running!=null)reconnectTarget=target;}

 synchronized boolean ready(String id){
  if(!open)return false;
  boolean switched=id.equals(reconnectTarget)&&!id.equals(running);
  reconnectTarget=null;running=id;
  return switched;
 }

 synchronized boolean switched(String id){
  if(!open||running==null||running.equals(id))return false;
  running=id;
  return true;
 }

 synchronized boolean end(){
  boolean wasRunning=open&&running!=null;
  open=false;running=null;reconnectTarget=null;
  return wasRunning;
 }
}
