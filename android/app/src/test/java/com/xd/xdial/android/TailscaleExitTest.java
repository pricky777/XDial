package com.xd.xdial.android;

public final class TailscaleExitTest {
 public static void main(String[] args){
  for(String ok:new String[]{"100.64.0.8","fd7a:115c:a1e0::1"})if(!TailscaleExit.literalAddress(ok))throw new AssertionError(ok);
  for(String bad:new String[]{"","0.0.0.0","::","example.com","100.64.0","1.2.3.4.5","100.64.0.8 "})if(TailscaleExit.literalAddress(bad))throw new AssertionError(bad);
 }
}
