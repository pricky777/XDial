package com.xd.xdial.android;

final class LineKind {
 private LineKind(){}
 static String display(String kind,boolean english){
  switch(kind){case "direct":return english?"Direct":"直连";case "vpn":return "AnyConnect VPN";case "trojan":return "Trojan";case "ss":case "shadowsocks":return "Shadowsocks";case "vmess":return "VMess";case "tailscale":return "Tailscale";default:return kind;}
 }
}
