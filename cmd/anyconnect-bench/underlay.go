//go:build !windows

package main

import (
	"encoding/json"
	"fmt"
	"net"
	"strings"

	"github.com/kafeifei/xdial/core/libbox"
)

type interfaceSnapshot struct {
	Name  string `json:"name"`
	Index int    `json:"index"`
	Type  string `json:"type"`
}

// configureUnderlay mirrors the Transparent Proxy provider's platform setup:
// interface snapshot, default Underlay interface and Underlay socket binding.
// Without a name it picks the interface the kernel would use for the public
// Internet; the UDP "connection" only consults the routing table and sends
// nothing.
func configureUnderlay(box *libbox.Libbox, name string) (string, error) {
	var underlay *net.Interface
	var err error
	if name != "" {
		underlay, err = net.InterfaceByName(name)
	} else {
		underlay, err = routedInterface("1.1.1.1:53")
	}
	if err != nil {
		return "", fmt.Errorf("choose underlay interface: %w", err)
	}

	interfaces, err := net.Interfaces()
	if err != nil {
		return "", fmt.Errorf("list interfaces: %w", err)
	}
	snapshots := make([]interfaceSnapshot, 0, len(interfaces))
	for _, iface := range interfaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		snapshots = append(snapshots, interfaceSnapshot{
			Name:  iface.Name,
			Index: iface.Index,
			Type:  interfaceType(iface.Name),
		})
	}
	data, err := json.Marshal(snapshots)
	if err != nil {
		return "", fmt.Errorf("encode interfaces: %w", err)
	}

	box.SetUnderlayInterfaceBinding(true)
	if err := box.SetNetworkInterfaces(string(data)); err != nil {
		return "", err
	}
	box.SetDefaultInterface(underlay.Name, underlay.Index)
	return fmt.Sprintf("%s(index=%d)", underlay.Name, underlay.Index), nil
}

func routedInterface(target string) (*net.Interface, error) {
	conn, err := net.Dial("udp4", target)
	if err != nil {
		return nil, err
	}
	defer conn.Close()
	local := conn.LocalAddr().(*net.UDPAddr).IP
	interfaces, err := net.Interfaces()
	if err != nil {
		return nil, err
	}
	for i := range interfaces {
		addrs, err := interfaces[i].Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			if prefix, ok := addr.(*net.IPNet); ok && prefix.IP.Equal(local) {
				return &interfaces[i], nil
			}
		}
	}
	return nil, fmt.Errorf("no interface owns local address %s", local)
}

// interfaceType is only informational for the bench: sing-box uses it for
// network_type rules, which the bench configuration does not contain.
func interfaceType(name string) string {
	if strings.HasPrefix(name, "en") {
		return "ethernet"
	}
	return "other"
}
