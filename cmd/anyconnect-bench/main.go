//go:build !windows

// Command anyconnect-bench runs the shared AnyConnect data path (sslcon, the
// gVisor bridge and in-process sing-box) as an ordinary process and exposes it
// as a local SOCKS5 proxy. It needs no NetworkExtension, signing or system
// extension, so two builds of the Go core can be compared on the same machine
// with the same measurement tools.
//
// Every connection, including DNS (DoH to 1.1.1.1), leaves through the
// AnyConnect line. Credentials come from the environment or an interactive
// prompt and are never written to disk:
//
//	ANYCONNECT_SERVER=vpn.example.com go run ./cmd/anyconnect-bench -diagnostics diag.jsonl
//
// The process prints "READY socks5=127.0.0.1:<port>" once the tunnel is up and
// runs until it receives SIGINT or SIGTERM.
package main

import (
	"bufio"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"golang.org/x/term"

	"github.com/kafeifei/xdial/core/engine"
	"github.com/kafeifei/xdial/core/libbox"
)

type callback struct{}

func (callback) OnStatusChanged(statusJSON string) { log.Printf("[status] %s", statusJSON) }
func (callback) OnError(code int, message string)  { log.Printf("[error %d] %s", code, message) }

func main() {
	socksPort := flag.Int("socks-port", 18964, "local SOCKS5 listen port on 127.0.0.1")
	diagnosticsPath := flag.String("diagnostics", "", "append a libbox diagnostics JSON line to this file at -interval")
	interval := flag.Duration("interval", time.Second, "diagnostics sampling interval")
	flag.Parse()

	server := strings.TrimSpace(os.Getenv("ANYCONNECT_SERVER"))
	if server == "" {
		server = prompt("AnyConnect server: ", false)
	}
	username := os.Getenv("ANYCONNECT_USERNAME")
	if username == "" {
		username = prompt("Username: ", false)
	}
	password := os.Getenv("ANYCONNECT_PASSWORD")
	if password == "" {
		password = prompt("Password: ", true)
	}
	if server == "" || username == "" || password == "" {
		log.Fatal("server, username and password are required")
	}

	configJSON, err := benchConfig(*socksPort)
	if err != nil {
		log.Fatalf("build config: %v", err)
	}

	engine.SetInboundTCPAudit(true)
	box := libbox.New(callback{})
	log.Printf("connecting to %s", server)
	if err := box.Start(server, username, password, configJSON); err != nil {
		log.Fatalf("start: %v", err)
	}
	password = ""
	fmt.Printf("READY socks5=127.0.0.1:%d\n", *socksPort)

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)

	var ticks <-chan time.Time
	var diagnostics *os.File
	if *diagnosticsPath != "" {
		diagnostics, err = os.OpenFile(*diagnosticsPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
		if err != nil {
			log.Fatalf("open diagnostics: %v", err)
		}
		defer diagnostics.Close()
		ticker := time.NewTicker(*interval)
		defer ticker.Stop()
		ticks = ticker.C
		writeDiagnostics(diagnostics, box)
	}

	for {
		select {
		case <-ticks:
			writeDiagnostics(diagnostics, box)
		case <-stop:
			if diagnostics != nil {
				writeDiagnostics(diagnostics, box)
			}
			log.Println("disconnecting")
			if err := box.Stop(); err != nil {
				log.Printf("stop: %v", err)
			}
			return
		}
	}
}

func prompt(label string, secret bool) string {
	fmt.Fprint(os.Stderr, label)
	if secret {
		value, err := term.ReadPassword(int(os.Stdin.Fd()))
		fmt.Fprintln(os.Stderr)
		if err != nil {
			log.Fatalf("read %s: %v", strings.TrimSuffix(label, ": "), err)
		}
		return string(value)
	}
	line, err := bufio.NewReader(os.Stdin).ReadString('\n')
	if err != nil && line == "" {
		log.Fatalf("read %s: %v", strings.TrimSuffix(label, ": "), err)
	}
	return strings.TrimSpace(line)
}

func writeDiagnostics(file *os.File, box *libbox.Libbox) {
	line := struct {
		Time        string          `json:"time"`
		Diagnostics json.RawMessage `json:"diagnostics"`
	}{
		Time:        time.Now().Format(time.RFC3339Nano),
		Diagnostics: json.RawMessage(box.Diagnostics()),
	}
	data, err := json.Marshal(line)
	if err != nil {
		log.Printf("encode diagnostics: %v", err)
		return
	}
	_, _ = file.Write(append(data, '\n'))
}

func benchConfig(socksPort int) (string, error) {
	cfg := map[string]any{
		"log": map[string]any{"level": "warn"},
		"dns": map[string]any{
			"servers": []map[string]any{
				{"tag": "line-doh", "type": "https", "server": "1.1.1.1", "detour": "vpn"},
			},
			"final":    "line-doh",
			"strategy": "ipv4_only",
		},
		"inbounds": []map[string]any{
			{
				"type":        "socks",
				"tag":         "socks-in",
				"listen":      "127.0.0.1",
				"listen_port": socksPort,
			},
		},
		"outbounds": []map[string]any{
			{"type": "vpn", "tag": "vpn"},
		},
		"route": map[string]any{
			"rules": []map[string]any{
				{"action": "resolve", "server": "line-doh", "strategy": "ipv4_only"},
			},
			"final": "vpn",
		},
	}
	data, err := json.Marshal(cfg)
	return string(data), err
}
