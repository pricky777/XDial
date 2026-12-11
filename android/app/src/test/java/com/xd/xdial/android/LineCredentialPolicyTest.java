package com.xd.xdial.android;

public final class LineCredentialPolicyTest {
 private static void verify(String credential,String... identityFields){
  if(!LineCredentialPolicy.canReuse(credential,field->!field.equals("name"),false))throw new AssertionError(credential);
  if(LineCredentialPolicy.canReuse(credential,field->true,true))throw new AssertionError("TLS downgrade");
  for(String changed:identityFields){
   if(LineCredentialPolicy.canReuse(credential,field->!field.equals(changed),false))throw new AssertionError(changed);
  }
 }
 public static void main(String[] args){
  verify("vpn_password","vpn_server","vpn_username");
  verify("trojan_password","trojan_server","trojan_port","trojan_sni");
  verify("anytls_password","anytls_server","anytls_port","anytls_sni");
  verify("ss_password","ss_server","ss_port","ss_method");
  verify("vmess_uuid","vmess_server","vmess_port","vmess_alt_id");
  if(LineCredentialPolicy.canReuse("unknown",field->true,false))throw new AssertionError("Unknown credential");
 }
}
