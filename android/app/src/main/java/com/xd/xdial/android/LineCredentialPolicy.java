package com.xd.xdial.android;

import java.util.function.Predicate;

final class LineCredentialPolicy {
 private LineCredentialPolicy(){}

 static boolean canReuse(String credential,Predicate<String> unchanged,boolean weakenedTLS){
  if(weakenedTLS)return false;
  switch(credential){
   case "vpn_password":return unchanged.test("vpn_server")&&unchanged.test("vpn_username");
   case "trojan_password":return unchanged.test("trojan_server")&&unchanged.test("trojan_port")&&unchanged.test("trojan_sni");
   case "anytls_password":return unchanged.test("anytls_server")&&unchanged.test("anytls_port")&&unchanged.test("anytls_sni");
   case "ss_password":return unchanged.test("ss_server")&&unchanged.test("ss_port")&&unchanged.test("ss_method");
   case "vmess_uuid":return unchanged.test("vmess_server")&&unchanged.test("vmess_port")&&unchanged.test("vmess_alt_id");
   default:return false;
  }
 }
}
