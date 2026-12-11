//go:build !windows

package main

import (
	"bufio"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/binary"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"sync"
	"time"

	"golang.org/x/net/proxy"
)

// selfTestTarget is inside the address range the mock gateway assigns, so a
// SOCKS CONNECT to it must leave through the vpn outbound, the gVisor bridge
// and sslcon as a CSTP data frame carrying a TCP SYN.
const selfTestTarget = "10.0.0.80:80"

// runSelfTest exercises the real startup path (Underlay setup, AnyConnect
// handshake, bridge, sing-box and the SOCKS inbound) against an in-process
// gateway, then proves the data path by watching a SOCKS connection arrive at
// the gateway as a tunnelled SYN.
func runSelfTest(socksPort int, interfaceName string) (string, error) {
	gateway, err := startMockGateway()
	if err != nil {
		return "", fmt.Errorf("mock gateway: %w", err)
	}
	defer gateway.close()

	box, underlay, err := startBench(startOptions{
		server:        gateway.addr(),
		username:      "selftest",
		password:      "selftest",
		allowInsecure: true,
		socksPort:     socksPort,
		interfaceName: interfaceName,
	})
	if err != nil {
		return "", fmt.Errorf("start: %w", err)
	}
	defer func() { _ = box.Stop() }()

	dialer, err := proxy.SOCKS5("tcp", fmt.Sprintf("127.0.0.1:%d", socksPort), nil, proxy.Direct)
	if err != nil {
		return "", fmt.Errorf("socks dialer: %w", err)
	}
	go func() {
		conn, err := dialer.Dial("tcp", selfTestTarget)
		if err == nil {
			_ = conn.Close()
		}
	}()
	select {
	case <-gateway.synSeen:
	case <-time.After(10 * time.Second):
		return "", fmt.Errorf("SOCKS connection to %s never reached the gateway as a tunnelled SYN", selfTestTarget)
	}
	return fmt.Sprintf("underlay=%s handshake=ok sing-box=started socks=127.0.0.1:%d tunnel-syn=ok", underlay, socksPort), nil
}

type mockGateway struct {
	listener net.Listener
	synSeen  chan struct{}
	synOnce  sync.Once
	wg       sync.WaitGroup
	mu       sync.Mutex
	conns    []net.Conn
}

func startMockGateway() (*mockGateway, error) {
	cert, err := selfSignedCertificate()
	if err != nil {
		return nil, err
	}
	listener, err := tls.Listen("tcp4", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{cert}})
	if err != nil {
		return nil, err
	}
	g := &mockGateway{listener: listener, synSeen: make(chan struct{})}
	g.wg.Add(1)
	go func() {
		defer g.wg.Done()
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			g.mu.Lock()
			g.conns = append(g.conns, conn)
			g.mu.Unlock()
			g.wg.Add(1)
			go g.serve(conn)
		}
	}()
	return g, nil
}

func (g *mockGateway) addr() string { return g.listener.Addr().String() }

func (g *mockGateway) close() {
	_ = g.listener.Close()
	g.mu.Lock()
	for _, conn := range g.conns {
		_ = conn.Close()
	}
	g.mu.Unlock()
	g.wg.Wait()
}

func (g *mockGateway) serve(conn net.Conn) {
	defer g.wg.Done()
	defer conn.Close()
	reader := bufio.NewReader(conn)
	authStep := 0
	for {
		req, err := http.ReadRequest(reader)
		if err != nil {
			return
		}
		_, _ = io.Copy(io.Discard, req.Body)
		_ = req.Body.Close()
		switch req.Method {
		case http.MethodPost:
			authStep++
			body := `<config-auth type="auth-request"><auth><form action="/auth"/></auth></config-auth>`
			if authStep > 1 {
				body = `<config-auth type="complete"><session-token>selftest-token</session-token></config-auth>`
			}
			if _, err := fmt.Fprintf(conn, "HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n%s", len(body), body); err != nil {
				return
			}
		case http.MethodConnect:
			if _, err := fmt.Fprint(conn, "HTTP/1.1 200 OK\r\nX-CSTP-Address: 10.0.0.2\r\nX-CSTP-Netmask: 255.255.255.0\r\nX-CSTP-MTU: 1399\r\nX-CSTP-DNS: 10.0.0.53\r\nX-CSTP-DPD: 30\r\n\r\n"); err != nil {
				return
			}
			g.readCSTP(reader)
			return
		default:
			_, _ = fmt.Fprint(conn, "HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\n\r\n")
			return
		}
	}
}

// readCSTP consumes client CSTP frames (8-byte header, big-endian length at
// offset 4, type at offset 6) and records the first IPv4 TCP SYN.
func (g *mockGateway) readCSTP(reader io.Reader) {
	header := make([]byte, 8)
	for {
		if _, err := io.ReadFull(reader, header); err != nil {
			return
		}
		payload := make([]byte, binary.BigEndian.Uint16(header[4:6]))
		if _, err := io.ReadFull(reader, payload); err != nil {
			return
		}
		if header[6] != 0x00 || len(payload) < 40 || payload[0]>>4 != 4 || payload[9] != 6 {
			continue
		}
		ihl := int(payload[0]&0x0f) * 4
		if len(payload) >= ihl+14 && payload[ihl+13]&0x02 != 0 {
			g.synOnce.Do(func() { close(g.synSeen) })
		}
	}
}

func selfSignedCertificate() (tls.Certificate, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return tls.Certificate{}, err
	}
	template := x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "anyconnect-bench selftest"},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
		NotBefore:    time.Now().Add(-time.Minute),
		NotAfter:     time.Now().Add(time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
	}
	der, err := x509.CreateCertificate(rand.Reader, &template, &template, &key.PublicKey, key)
	if err != nil {
		return tls.Certificate{}, err
	}
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, nil
}
