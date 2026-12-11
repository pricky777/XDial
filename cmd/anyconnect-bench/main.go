//go:build !windows

// Command anyconnect-bench runs the shared AnyConnect data path (sslcon, the
// gVisor bridge and in-process sing-box) as an ordinary process and exposes it
// as a local SOCKS5 proxy. It needs no NetworkExtension, signing or system
// extension, so two builds of the Go core can be compared on the same machine
// with the same measurement tools.
//
// Like the macOS Transparent Proxy provider, it reports the default Underlay
// interface and the interface snapshot to libbox and enables Underlay socket
// binding before starting. Every connection, including DNS (DoH to 1.1.1.1),
// leaves through the AnyConnect line. The server and username may come from
// the environment; the password is read from the terminal, or as one line from
// a pipe, and is never written to disk:
//
//	ANYCONNECT_SERVER=vpn.example.com go run ./cmd/anyconnect-bench -diagnostics diag.jsonl
//
// The process prints "READY socks5=127.0.0.1:<port>" once the tunnel is up and
// runs until it receives SIGINT or SIGTERM.
//
// -selftest runs the same startup path against an in-process mock gateway and
// exits; it needs no credentials and does not contact any real gateway.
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

type startOptions struct {
	server        string
	username      string
	password      string
	allowInsecure bool
	socksPort     int
	interfaceName string
}

func main() {
	socksPort := flag.Int("socks-port", 18964, "local SOCKS5 listen port on 127.0.0.1")
	diagnosticsPath := flag.String("diagnostics", "", "append a libbox diagnostics JSON line to this file at -interval")
	interval := flag.Duration("interval", time.Second, "diagnostics sampling interval")
	interfaceName := flag.String("interface", "", "Underlay interface name (default: the interface routing to the public Internet)")
	selfTest := flag.Bool("selftest", false, "start against an in-process mock gateway, verify the SOCKS listener and exit")
	flag.Parse()

	if *selfTest {
		report, err := runSelfTest(*socksPort, *interfaceName)
		if err != nil {
			fmt.Printf("SELFTEST FAILED: %v\n", err)
			os.Exit(1)
		}
		fmt.Printf("SELFTEST OK %s\n", report)
		return
	}

	input := bufio.NewReader(os.Stdin)
	server := strings.TrimSpace(os.Getenv("ANYCONNECT_SERVER"))
	if server == "" {
		server = prompt(input, "AnyConnect server: ", false)
	}
	username := strings.TrimSpace(os.Getenv("ANYCONNECT_USERNAME"))
	if username == "" {
		username = prompt(input, "Username: ", false)
	}
	password := prompt(input, "Password: ", true)
	if server == "" || username == "" || password == "" {
		log.Fatal("server, username and password are required")
	}

	box, underlay, err := startBench(startOptions{
		server:        server,
		username:      username,
		password:      password,
		socksPort:     *socksPort,
		interfaceName: *interfaceName,
	})
	password = ""
	if err != nil {
		log.Fatalf("start: %v", err)
	}
	fmt.Printf("READY socks5=127.0.0.1:%d underlay=%s\n", *socksPort, underlay)

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)

	var ticks <-chan time.Time
	var diagnostics *os.File
	if *diagnosticsPath != "" {
		diagnostics, err = os.OpenFile(*diagnosticsPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
		if err != nil {
			_ = box.Stop()
			log.Fatalf("open diagnostics: %v", err)
		}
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
			if diagnostics != nil {
				// The samples are the bench's output; a failed close can mean
				// they never reached disk, so it must not pass silently.
				if err := diagnostics.Close(); err != nil {
					log.Fatalf("close diagnostics: %v", err)
				}
			}
			return
		}
	}
}

// startBench prepares libbox the way the macOS Transparent Proxy provider does
// and starts the AnyConnect line. On failure nothing is left running.
func startBench(opts startOptions) (*libbox.Libbox, string, error) {
	configJSON, err := benchConfig(opts.socksPort)
	if err != nil {
		return nil, "", fmt.Errorf("build config: %w", err)
	}
	engine.SetInboundTCPAudit(true)
	box := libbox.New(callback{})
	underlay, err := configureUnderlay(box, opts.interfaceName)
	if err != nil {
		return nil, "", err
	}
	log.Printf("underlay interface %s; connecting to %s", underlay, opts.server)
	if err := box.StartResolvedWithInsecure(
		opts.server,
		"",
		opts.username,
		opts.password,
		opts.allowInsecure,
		configJSON,
	); err != nil {
		_ = box.Stop()
		return nil, "", err
	}
	return box, underlay, nil
}

// prompt reads one value from the terminal, or one line from a pipe so a
// wrapper script can hand over the password without placing it in argv or the
// process environment.
func prompt(input *bufio.Reader, label string, secret bool) string {
	interactive := term.IsTerminal(int(os.Stdin.Fd()))
	if interactive {
		fmt.Fprint(os.Stderr, label)
	}
	if secret && interactive {
		value, err := term.ReadPassword(int(os.Stdin.Fd()))
		fmt.Fprintln(os.Stderr)
		if err != nil {
			log.Fatalf("read %s: %v", strings.TrimSuffix(label, ": "), err)
		}
		return string(value)
	}
	line, err := input.ReadString('\n')
	if err != nil && line == "" {
		log.Fatalf("read %s: %v", strings.TrimSuffix(label, ": "), err)
	}
	return strings.TrimRight(line, "\r\n")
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
	if _, err := file.Write(append(data, '\n')); err != nil {
		log.Printf("write diagnostics: %v", err)
	}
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
