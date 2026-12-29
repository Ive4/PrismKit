// SPDX-License-Identifier: MIT
package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/adapters"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/service"
)

const version = "0.1.0"

func main() {
	if len(os.Args) < 2 {
		printUsage()
		os.Exit(1)
	}
	cmd := os.Args[1]
	args := os.Args[2:]

	var err error
	switch cmd {
	case "serve":
		err = cmdServe(args)
	case "pair":
		err = cmdPair(args)
	case "scan":
		err = cmdScan(args)
	case "masters":
		err = cmdMasters(args)
	case "service":
		err = cmdService(args)
	case "version", "-v", "--version":
		fmt.Printf("prism-node %s (proto v%d, %s)\n", version, protocol.ProtocolVersion, protocol.CanonicalPlatform())
	case "help", "-h", "--help":
		printUsage()
	default:
		fmt.Fprintf(os.Stderr, "unknown subcommand: %s\n\n", cmd)
		printUsage()
		os.Exit(1)
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
}

func printUsage() {
	fmt.Print(`prism-node - PrismKit AI Session Node Worker (PrismSessionSync v1)

Usage:
  prism-node serve [--listen <addr:port>] [--port 37225] [--allow-lan] [--data-dir <dir>] [--home-dir <dir>]
  prism-node pair  [--port 37225] [--ttl 300] [--host <override-ip>] [--serve] [--data-dir <dir>]
  prism-node scan  [--tool <csv>] [--days <N>] [--json] [--home-dir <dir>]
  prism-node masters [ls|revoke <master_id|--all>] [--json] [--data-dir <dir>]
  prism-node service [install|uninstall|status]
  prism-node version
`)
}

func cmdServe(args []string) error {
	fs := flag.NewFlagSet("serve", flag.ContinueOnError)
	listen := fs.String("listen", "", "listen address:port (overrides --port)")
	port := fs.Int("port", protocol.DefaultPort, "listen port")
	allowLAN := fs.Bool("allow-lan", false, "allow RFC1918 LAN clients in addition to Tailscale/loopback")
	dataDir := fs.String("data-dir", protocol.DefaultDataDir(), "state directory for keys/tickets/masters")
	homeDir := fs.String("home-dir", "", "override home directory for session scanning")
	if err := fs.Parse(args); err != nil {
		return err
	}

	addr := strings.TrimSpace(*listen)
	if addr == "" {
		addr = fmt.Sprintf("0.0.0.0:%d", *port)
	}
	return runServer(addr, *allowLAN, *dataDir, *homeDir)
}

func runServer(addr string, allowLAN bool, dataDir, homeDir string) error {
	id, err := protocol.LoadOrCreateIdentity(dataDir)
	if err != nil {
		return err
	}
	scanner := adapters.NewScanner(homeDir)
	srvHandler := protocol.NewServer(protocol.ServerConfig{
		DataDir:  dataDir,
		Identity: id,
		Provider: scanner,
		AllowLAN: allowLAN,
	})

	httpSrv := &http.Server{
		Addr:              addr,
		Handler:           srvHandler,
		ReadHeaderTimeout: 10 * time.Second,
		WriteTimeout:      60 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return err
	}
	actualPort := ln.Addr().(*net.TCPAddr).Port
	pub, _ := id.PublicKey()
	fp := protocol.Fingerprint(pub)
	tsIP := protocol.DetectTailscaleIPv4()

	responder := protocol.NewDiscoveryResponder()
	if derr := responder.Start(protocol.DiscoveryUDPPort, func() protocol.DiscoveryBeaconPacket {
		stats := srvHandler.Stats()
		return protocol.DiscoveryBeaconPacket{
			NodeID:      id.NodeID,
			NodeName:    id.NodeName,
			Platform:    id.Platform,
			Port:        actualPort,
			Fingerprint: fp,
			TailscaleIP: protocol.DetectTailscaleIPv4(),
			AllowLAN:    srvHandler.AllowLAN(),
			PairingOpen: stats.PairingOpen,
		}
	}); derr != nil {
		fmt.Fprintf(os.Stderr, "warning: udp discovery beacon unavailable: %v\n", derr)
	}
	defer responder.Stop()

	fmt.Printf("prism-node listening on %s\n", ln.Addr().String())
	fmt.Printf("node_id=%s node_name=%s platform=%s allow_lan=%v\n", id.NodeID, id.NodeName, id.Platform, allowLAN)
	if tsIP != "" {
		fmt.Printf("tailscale_ip=%s\n", tsIP)
	}

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	go func() {
		<-sigCh
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = httpSrv.Shutdown(ctx)
	}()

	err = httpSrv.Serve(ln)
	if err == http.ErrServerClosed {
		return nil
	}
	return err
}

func cmdPair(args []string) error {
	fs := flag.NewFlagSet("pair", flag.ContinueOnError)
	port := fs.Int("port", protocol.DefaultPort, "worker port")
	ttl := fs.Int("ttl", protocol.DefaultPairTTL, "pairing ticket TTL in seconds")
	hostOverride := fs.String("host", "", "override host/IP in pairing URI")
	serveNow := fs.Bool("serve", false, "also start serving immediately after generating ticket")
	allowLAN := fs.Bool("allow-lan", false, "allow RFC1918 LAN clients when --serve is set")
	dataDir := fs.String("data-dir", protocol.DefaultDataDir(), "state directory")
	homeDir := fs.String("home-dir", "", "override home directory when --serve is set")
	if err := fs.Parse(args); err != nil {
		return err
	}

	id, err := protocol.LoadOrCreateIdentity(*dataDir)
	if err != nil {
		return err
	}
	pub, err := id.PublicKey()
	if err != nil {
		return err
	}
	fp := protocol.Fingerprint(pub)

	host := strings.TrimSpace(*hostOverride)
	if host == "" {
		if tsIP := protocol.DetectTailscaleIPv4(); tsIP != "" {
			host = tsIP
		} else {
			host = "127.0.0.1"
		}
	}
	hostPort := host
	if _, _, err := net.SplitHostPort(host); err != nil {
		hostPort = net.JoinHostPort(host, strconv.Itoa(*port))
	}

	ticket, err := protocol.CreatePairTicket(*dataDir, hostPort, *ttl)
	if err != nil {
		return err
	}
	uri := protocol.BuildPairingURI(hostPort, id.NodeID, id.NodeName, id.Platform, fp, ticket.Code)

	fmt.Printf("Pairing code (expires in %ds, max %d attempts): %s\n", *ttl, protocol.MaxPairAttempts, ticket.Code)
	fmt.Printf("Node: %s (%s, %s)\n", id.NodeName, id.Platform, id.NodeID)
	fmt.Printf("Host: %s\n", hostPort)
	fmt.Printf("URI:  %s\n", uri)

	if *serveNow {
		return runServer(fmt.Sprintf("0.0.0.0:%d", *port), *allowLAN, *dataDir, *homeDir)
	}
	return nil
}

func cmdScan(args []string) error {
	fs := flag.NewFlagSet("scan", flag.ContinueOnError)
	toolCSV := fs.String("tool", "", "comma-separated tool filter")
	days := fs.Int("days", 0, "limit to sessions updated within N days (0 = all)")
	asJSON := fs.Bool("json", false, "output JSON")
	homeDir := fs.String("home-dir", "", "override home directory")
	dataDir := fs.String("data-dir", protocol.DefaultDataDir(), "state directory")
	if err := fs.Parse(args); err != nil {
		return err
	}

	id, err := protocol.LoadOrCreateIdentity(*dataDir)
	if err != nil {
		return err
	}
	scanner := adapters.NewScanner(*homeDir)
	scanner.Days = *days
	if strings.TrimSpace(*toolCSV) != "" {
		tools := make(map[string]bool)
		for _, t := range strings.Split(*toolCSV, ",") {
			t = strings.ToLower(strings.TrimSpace(t))
			if t != "" {
				tools[t] = true
			}
		}
		scanner.Tools = tools
	}

	sessions := scanner.Scan(id)
	if *asJSON {
		enc := json.NewEncoder(os.Stdout)
		enc.SetIndent("", "  ")
		return enc.Encode(sessions)
	}

	counts := make(map[string]int)
	for _, s := range sessions {
		counts[s.Tool]++
	}
	fmt.Printf("Found %d session(s) on %s (%s)\n", len(sessions), id.NodeName, id.Platform)
	for _, tool := range protocol.AllTools {
		if c := counts[tool]; c > 0 {
			fmt.Printf("  %-14s %d\n", tool, c)
		}
	}
	return nil
}

func cmdMasters(args []string) error {
	sub := "ls"
	rest := args
	if len(args) > 0 && !strings.HasPrefix(args[0], "-") {
		sub = args[0]
		rest = args[1:]
	}

	switch sub {
	case "ls", "list":
		fs := flag.NewFlagSet("masters ls", flag.ContinueOnError)
		asJSON := fs.Bool("json", false, "output JSON")
		dataDir := fs.String("data-dir", protocol.DefaultDataDir(), "state directory")
		if err := fs.Parse(rest); err != nil {
			return err
		}
		masters, err := protocol.LoadAuthorizedMasters(*dataDir)
		if err != nil {
			return err
		}
		if *asJSON {
			enc := json.NewEncoder(os.Stdout)
			enc.SetIndent("", "  ")
			return enc.Encode(masters)
		}
		if len(masters) == 0 {
			fmt.Println("No authorized masters paired.")
			return nil
		}
		for _, m := range masters {
			ts := time.UnixMilli(m.PairedAtMs).Format(time.RFC3339)
			fmt.Printf("%s  %s  fp=%s  paired=%s\n", m.MasterID, m.MasterName, m.Fingerprint, ts)
		}
		return nil

	case "revoke":
		fs := flag.NewFlagSet("masters revoke", flag.ContinueOnError)
		revokeAll := fs.Bool("all", false, "revoke all authorized masters")
		asJSON := fs.Bool("json", false, "output JSON")
		dataDir := fs.String("data-dir", protocol.DefaultDataDir(), "state directory")
		if err := fs.Parse(rest); err != nil {
			return err
		}
		targetID := ""
		if !*revokeAll {
			if fs.NArg() < 1 {
				return fmt.Errorf("usage: prism-node masters revoke <master_id|--all>")
			}
			targetID = fs.Arg(0)
		}
		removed, err := protocol.RevokeMaster(*dataDir, targetID, *revokeAll)
		if err != nil {
			return err
		}
		if *asJSON {
			enc := json.NewEncoder(os.Stdout)
			return enc.Encode(map[string]any{"ok": true, "removed": removed})
		}
		fmt.Printf("Revoked %d master(s).\n", removed)
		return nil

	default:
		return fmt.Errorf("unknown masters action %q (expected ls or revoke)", sub)
	}
}

func cmdService(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("usage: prism-node service [install|uninstall|status]")
	}
	action := args[0]
	fs := flag.NewFlagSet("service "+action, flag.ContinueOnError)
	port := fs.Int("port", protocol.DefaultPort, "listen port")
	allowLAN := fs.Bool("allow-lan", false, "allow RFC1918 LAN clients")
	dataDir := fs.String("data-dir", protocol.DefaultDataDir(), "state directory")
	if err := fs.Parse(args[1:]); err != nil {
		return err
	}

	var msg string
	var err error
	switch action {
	case "install":
		msg, err = service.Install("", *dataDir, *port, *allowLAN)
	case "uninstall":
		msg, err = service.Uninstall()
	case "status":
		msg, err = service.Status()
	default:
		return fmt.Errorf("unknown service action %q (expected install|uninstall|status)", action)
	}
	if err != nil {
		return err
	}
	fmt.Println(msg)
	return nil
}
