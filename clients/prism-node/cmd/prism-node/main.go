// SPDX-License-Identifier: MIT
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"net"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/adapters"
	"github.com/lingcore/prismkit/clients/prism-node/internal/config"
	"github.com/lingcore/prismkit/clients/prism-node/internal/hub"
	"github.com/lingcore/prismkit/clients/prism-node/internal/instance"
	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
	"github.com/lingcore/prismkit/clients/prism-node/internal/service"
)

const version = "2.0.0"

func main() {
	if isSessionsBinaryName(os.Args[0]) {
		os.Exit(executeSessionsCLI(os.Args[1:], cliEnv{}, os.Stdout, os.Stderr))
	}
	if isMemoryBinaryName(os.Args[0]) {
		os.Exit(executeMemoryCLI(os.Args[1:], cliEnv{}, os.Stdout, os.Stderr))
	}
	if len(os.Args) < 2 {
		printUsage()
		os.Exit(1)
	}

	cmd := strings.ToLower(strings.TrimSpace(os.Args[1]))
	args := os.Args[2:]

	switch cmd {
	case "sessions":
		os.Exit(executeSessionsCLI(args, cliEnv{}, os.Stdout, os.Stderr))
	case "memory":
		os.Exit(executeMemoryCLI(args, cliEnv{}, os.Stdout, os.Stderr))
	case "status", "sync", "digest", "search", "outline", "excerpt", "handoff", "install-cli", "install-skill":
		os.Exit(executeSessionsCLI(append([]string{cmd}, args...), cliEnv{}, os.Stdout, os.Stderr))
	}

	var err error
	switch cmd {
	case "daemon", "serve":
		err = cmdDaemon(args, cmd == "serve")
	case "mode":
		err = cmdMode(args)
	case "nodes":
		err = cmdNodes(args)
	case "pair":
		err = cmdPair(args)
	case "scan":
		err = cmdScan(args)
	case "masters":
		err = cmdMasters(args)
	case "ifaces":
		err = cmdIfaces(args)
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
	fmt.Print(`prism-node - Unified PrismKit AI Sessions Hub & Node Engine (PrismSessionSync v1)

Usage:
  prism-node daemon        [--role node|master|multi_master] [--gateway-port 11436] [--port 37225] [--allow-lan] [--bind <iface>] [--data-dir <dir>] [--home-dir <dir>]
  prism-node serve         (alias of daemon; respects configured role_mode)
  prism-node sessions      <status|sync|digest|search|outline|excerpt|handoff|install-cli|install-skill> [args...]
  prism-node memory        <status|reindex|context|search|get|links|propose|inbox|lint|prepare-daily|prepare-weekly|verify-vault|diff|commit-daily|runs|install-cli|install-skill> [args...]
  prism-node status|sync|digest|search|outline|excerpt|handoff|install-cli|install-skill   (top-level aliases)
  prism-node mode          [node|master|multi_master] [--sync-mode incremental_mirror|live_query_only] [--relay true|false] [--json] [--data-dir <dir>]
  prism-node nodes         [ls|pair <uri-or-host> [--code 123456]|unpair <id>|enable <id>|disable <id>] [--json] [--data-dir <dir>]
  prism-node pair          [--port 37225] [--interface <name>] [--ttl 300] [--host <override-ip>] [--serve] [--data-dir <dir>]
  prism-node scan          [--tool <csv>] [--days <N>] [--json] [--home-dir <dir>]
  prism-node masters       [ls|revoke <master_id|--all>] [--json] [--data-dir <dir>]
  prism-node ifaces        [--json]
  prism-node service       [install|uninstall|status] [--port 37225] [--interface <name>] [--allow-lan] [--data-dir <dir>]
  prism-node version
`)
}

func cmdDaemon(args []string, legacyServe bool) error {
	name := "daemon"
	if legacyServe {
		name = "serve"
	}
	fs := flag.NewFlagSet(name, flag.ContinueOnError)
	roleFlag := fs.String("role", "", "role mode override: node | master | multi_master")
	gatewayPortFlag := fs.Int("gateway-port", 0, "loopback gateway port override (default 11436)")
	noGateway := fs.Bool("no-gateway", false, "disable loopback HTTP gateway even in master/multi_master mode")
	listen := fs.String("listen", "", "legacy listen address:port (extracts port/interface)")
	portFlag := fs.Int("port", 0, "worker listen port override (default 37225)")
	bindFlag := fs.String("bind", "", "network interface name to bind")
	ifaceFlag := fs.String("interface", "", "network interface name to bind (alias of --bind)")
	allowLAN := fs.Bool("allow-lan", false, "allow RFC1918 LAN clients in addition to Tailscale/loopback")
	dataDir := fs.String("data-dir", protocol.DefaultDataDir(), "state directory for config/keys/hub.sqlite")
	homeDir := fs.String("home-dir", "", "override home directory for session scanning")
	if err := fs.Parse(args); err != nil {
		return err
	}

	// Only one prism-node process (CLI daemon or desktop UI) may own a data directory.
	guard, err := instance.Acquire(*dataDir, instance.KindDaemon)
	if errors.Is(err, instance.ErrAlreadyRunning) {
		if info, rerr := instance.ReadInfo(*dataDir); rerr == nil && info.PID > 0 {
			return fmt.Errorf("prism-node is already running (pid %d, %s) for data dir %s", info.PID, info.Kind, *dataDir)
		}
		return fmt.Errorf("prism-node is already running for data dir %s", *dataDir)
	}
	if err != nil {
		return fmt.Errorf("acquire instance lock: %w", err)
	}
	defer guard.Release()

	// Track which flags were explicitly set so we only override persisted config when requested.
	setFlags := make(map[string]bool)
	fs.Visit(func(f *flag.Flag) { setFlags[f.Name] = true })

	h, err := hub.New(hub.Options{
		DataDir:      *dataDir,
		HomeDir:      *homeDir,
		LocalAppData: os.Getenv("LOCALAPPDATA"),
	})
	if err != nil {
		return err
	}
	defer h.Close()

	// Apply env overrides (used by macOS PrismKit thin shell) and CLI flag overrides.
	roleOverride := strings.TrimSpace(*roleFlag)
	if roleOverride == "" && !setFlags["role"] {
		roleOverride = strings.TrimSpace(os.Getenv("PRISMNODE_ROLE"))
	}
	gwPortOverride := *gatewayPortFlag
	if gwPortOverride <= 0 && !setFlags["gateway-port"] {
		if envP, err := strconv.Atoi(strings.TrimSpace(os.Getenv("PRISMNODE_GATEWAY_PORT"))); err == nil && envP > 0 {
			gwPortOverride = envP
		}
	}
	workerPortOverride := *portFlag
	if workerPortOverride <= 0 && !setFlags["port"] {
		if envP, err := strconv.Atoi(strings.TrimSpace(os.Getenv("PRISMNODE_WORKER_PORT"))); err == nil && envP > 0 {
			workerPortOverride = envP
		}
	}
	if strings.TrimSpace(*listen) != "" {
		if _, portStr, splitErr := net.SplitHostPort(strings.TrimSpace(*listen)); splitErr == nil {
			if p, pErr := strconv.Atoi(portStr); pErr == nil && p > 0 {
				workerPortOverride = p
			}
		}
	}

	bindIface := strings.TrimSpace(*bindFlag)
	if bindIface == "" {
		bindIface = strings.TrimSpace(*ifaceFlag)
	}

	needUpdate := roleOverride != "" || gwPortOverride > 0 || workerPortOverride > 0 ||
		setFlags["allow-lan"] || setFlags["bind"] || setFlags["interface"] || *noGateway
	if needUpdate {
		if err := h.UpdateConfig(func(c *config.NodeConfig) {
			if roleOverride != "" {
				c.RoleMode = config.NormalizeRoleMode(roleOverride)
			}
			if gwPortOverride > 0 {
				c.GatewayPort = gwPortOverride
			}
			if *noGateway {
				c.GatewayEnabled = false
			}
			if workerPortOverride > 0 {
				c.Port = workerPortOverride
			}
			if setFlags["allow-lan"] {
				c.AllowLAN = *allowLAN
			}
			if setFlags["bind"] || setFlags["interface"] {
				c.BindInterface = bindIface
			}
		}); err != nil {
			return err
		}
	}

	shutdownCh := make(chan struct{}, 1)
	triggerShutdown := func() {
		select {
		case shutdownCh <- struct{}{}:
		default:
		}
	}
	h.SetControlCallbacks(false, nil, triggerShutdown)

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	if err := h.Start(ctx); err != nil {
		return err
	}
	// Run an initial background local scan so index is warm right away.
	h.ScanAsync(false)

	st := h.StatusSnapshot()
	id := h.Identity()
	fmt.Printf("prism-node %s started (role=%s sync=%s node_id=%s node_name=%s)\n",
		version, st.RoleMode, st.SyncMode, id.NodeID, id.NodeName)
	if st.WorkerRunning {
		fmt.Printf("worker listening on %s:%d (allow_lan=%v relay=%v)\n",
			st.BoundIP, st.WorkerPort, h.Config().AllowLAN, st.RelayEnabled)
	}
	if st.GatewayRunning {
		fmt.Printf("gateway listening on 127.0.0.1:%d\n", st.GatewayPort)
	}
	if st.TailscaleIP != "" {
		fmt.Printf("tailscale_ip=%s\n", st.TailscaleIP)
	}

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	select {
	case <-sigCh:
	case <-shutdownCh:
	}

	stopCtx, stopCancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer stopCancel()
	return h.Stop(stopCtx)
}

func cmdMode(args []string) error {
	opts := parseFlexibleOptions(args)
	dataDir := strings.TrimSpace(opts.values["data-dir"])
	if dataDir == "" {
		dataDir = protocol.DefaultDataDir()
	}
	asJSON := opts.flags["json"]

	cfg, err := config.Load(dataDir)
	if err != nil {
		cfg = config.DefaultConfig()
	}
	changed := false
	if len(opts.positionals) > 0 {
		raw := strings.ToLower(strings.TrimSpace(opts.positionals[0]))
		switch raw {
		case config.RoleNode, config.RoleMaster, config.RoleMultiMaster:
			cfg.RoleMode = raw
			changed = true
		default:
			return fmt.Errorf("invalid role mode %q (expected node | master | multi_master)", raw)
		}
	}
	if sm := strings.TrimSpace(opts.values["sync-mode"]); sm != "" {
		low := strings.ToLower(sm)
		if low != config.SyncIncrementalMirror && low != config.SyncLiveQueryOnly {
			return fmt.Errorf("invalid sync mode %q (expected incremental_mirror | live_query_only)", sm)
		}
		cfg.SyncMode = low
		changed = true
	}
	if rel := strings.TrimSpace(opts.values["relay"]); rel != "" {
		switch strings.ToLower(rel) {
		case "true", "1", "yes", "on":
			cfg.RelayRemoteSessions = true
			changed = true
		case "false", "0", "no", "off":
			cfg.RelayRemoteSessions = false
			changed = true
		default:
			return fmt.Errorf("invalid --relay value %q (expected true|false)", rel)
		}
	}
	if changed {
		if err := config.Save(dataDir, cfg); err != nil {
			return err
		}
	}

	if asJSON {
		enc := json.NewEncoder(os.Stdout)
		enc.SetIndent("", "  ")
		return enc.Encode(map[string]any{
			"ok":                    true,
			"role_mode":             cfg.RoleMode,
			"sync_mode":             cfg.SyncMode,
			"relay_remote_sessions": cfg.RelayRemoteSessions,
			"relay_effective":       cfg.EffectiveRelayEnabled(),
			"gateway_enabled":       cfg.GatewayEnabled,
			"gateway_port":          cfg.GatewayPort,
			"worker_port":           cfg.Port,
		})
	}
	fmt.Printf("role_mode=%s sync_mode=%s relay=%v gateway_port=%d worker_port=%d\n",
		cfg.RoleMode, cfg.SyncMode, cfg.EffectiveRelayEnabled(), cfg.GatewayPort, cfg.Port)
	return nil
}

func cmdNodes(args []string) error {
	sub := "ls"
	rest := args
	if len(args) > 0 && !strings.HasPrefix(args[0], "-") {
		sub = strings.ToLower(strings.TrimSpace(args[0]))
		rest = args[1:]
	}
	opts := parseFlexibleOptions(rest)
	dataDir := strings.TrimSpace(opts.values["data-dir"])
	if dataDir == "" {
		dataDir = protocol.DefaultDataDir()
	}
	asJSON := opts.flags["json"]

	h, err := hub.New(hub.Options{
		DataDir:         dataDir,
		DisableUDP:      true,
		DisableAutoSync: true,
	})
	if err != nil {
		return err
	}
	defer h.Close()

	switch sub {
	case "ls", "list":
		nodes := h.PairedNodes()
		if asJSON {
			enc := json.NewEncoder(os.Stdout)
			enc.SetIndent("", "  ")
			return enc.Encode(nodes)
		}
		if len(nodes) == 0 {
			fmt.Println("No paired remote nodes.")
			return nil
		}
		for _, n := range nodes {
			state := "enabled"
			if !n.Enabled {
				state = "paused"
			}
			fmt.Printf("%s  %s (%s)  %s  role=%s relay=%v  %s  cached=%d\n",
				n.NodeID, n.NodeName, n.Platform, n.HostPort, n.RoleMode, n.RelayEnabled, state, n.CachedSessionCount)
		}
		return nil

	case "pair":
		if len(opts.positionals) < 1 {
			return fmt.Errorf("usage: prism-node nodes pair <uri-or-host:port> [--code 123456]")
		}
		paired, err := h.PairByURI(context.Background(), opts.positionals[0], opts.values["code"])
		if err != nil {
			return err
		}
		if h.Config().SyncMode == config.SyncIncrementalMirror {
			syncCtx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
			if _, serr := h.SyncNode(syncCtx, paired.NodeID); serr != nil {
				fmt.Fprintf(os.Stderr, "warning: initial sync failed: %v\n", serr)
			}
			cancel()
		}
		if asJSON {
			enc := json.NewEncoder(os.Stdout)
			enc.SetIndent("", "  ")
			return enc.Encode(map[string]any{"ok": true, "node": paired})
		}
		fmt.Printf("Paired node: %s (%s) at %s [role=%s relay=%v]\n",
			paired.NodeName, paired.NodeID, paired.HostPort, paired.RoleMode, paired.RelayEnabled)
		return nil

	case "unpair", "rm", "remove":
		if len(opts.positionals) < 1 {
			return fmt.Errorf("usage: prism-node nodes unpair <node_id>")
		}
		if err := h.UnpairNode(opts.positionals[0]); err != nil {
			return err
		}
		if asJSON {
			return json.NewEncoder(os.Stdout).Encode(map[string]any{"ok": true, "node_id": opts.positionals[0]})
		}
		fmt.Printf("Unpaired node %s.\n", opts.positionals[0])
		return nil

	case "enable", "disable":
		if len(opts.positionals) < 1 {
			return fmt.Errorf("usage: prism-node nodes %s <node_id>", sub)
		}
		enable := sub == "enable"
		if err := h.ToggleNodeEnabled(opts.positionals[0], enable); err != nil {
			return err
		}
		if asJSON {
			return json.NewEncoder(os.Stdout).Encode(map[string]any{"ok": true, "node_id": opts.positionals[0], "enabled": enable})
		}
		fmt.Printf("Node %s enabled=%v.\n", opts.positionals[0], enable)
		return nil

	default:
		return fmt.Errorf("unknown nodes action %q (expected ls|pair|unpair|enable|disable)", sub)
	}
}

func beaconTailscaleIP(bindIface, boundIP string, detect func() string) string {
	if strings.TrimSpace(bindIface) != "" {
		if protocol.IsTailscaleIPv4(boundIP) {
			return boundIP
		}
		return ""
	}
	if detect != nil {
		return detect()
	}
	return ""
}

func cmdPair(args []string) error {
	fs := flag.NewFlagSet("pair", flag.ContinueOnError)
	port := fs.Int("port", protocol.DefaultPort, "worker port")
	bindIface := fs.String("interface", "", "network interface name to bind and advertise")
	ttl := fs.Int("ttl", protocol.DefaultPairTTL, "pairing ticket TTL in seconds")
	hostOverride := fs.String("host", "", "override host/IP in pairing URI")
	serveNow := fs.Bool("serve", false, "also start serving immediately after generating ticket")
	allowLAN := fs.Bool("allow-lan", false, "allow RFC1918 LAN clients when --serve is set")
	dataDir := fs.String("data-dir", protocol.DefaultDataDir(), "state directory")
	homeDir := fs.String("home-dir", "", "override home directory when --serve is set")
	if err := fs.Parse(args); err != nil {
		return err
	}

	iface := strings.TrimSpace(*bindIface)
	boundIP := ""
	if iface != "" {
		ip, info, err := protocol.ResolveInterfaceIPv4(iface)
		if err != nil {
			return err
		}
		iface = info.Name
		boundIP = ip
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
		if boundIP != "" {
			host = boundIP
		} else if tsIP := protocol.DetectTailscaleIPv4(); tsIP != "" {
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
		daemonArgs := []string{"--port", strconv.Itoa(*port), "--data-dir", *dataDir}
		if iface != "" {
			daemonArgs = append(daemonArgs, "--interface", iface)
		}
		if *allowLAN {
			daemonArgs = append(daemonArgs, "--allow-lan")
		}
		if *homeDir != "" {
			daemonArgs = append(daemonArgs, "--home-dir", *homeDir)
		}
		return cmdDaemon(daemonArgs, true)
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

func cmdIfaces(args []string) error {
	fs := flag.NewFlagSet("ifaces", flag.ContinueOnError)
	asJSON := fs.Bool("json", false, "output JSON")
	if err := fs.Parse(args); err != nil {
		return err
	}
	ifaces := protocol.ListNetworkInterfaces()
	if *asJSON {
		enc := json.NewEncoder(os.Stdout)
		enc.SetIndent("", "  ")
		return enc.Encode(ifaces)
	}
	if len(ifaces) == 0 {
		fmt.Println("No non-loopback IPv4 network interfaces detected.")
		return nil
	}
	for _, info := range ifaces {
		state := "up"
		if !info.IsUp {
			state = "down"
		}
		if info.IsLinkLocal {
			state += ",link-local"
		}
		if info.IsUserspace {
			state += ",userspace"
		}
		fmt.Printf("%-24s %-15s %-9s %s\n", info.Name, info.IPv4, info.Kind, state)
	}
	return nil
}

func cmdService(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("usage: prism-node service [install|uninstall|status]")
	}
	action := args[0]
	fs := flag.NewFlagSet("service "+action, flag.ContinueOnError)
	port := fs.Int("port", protocol.DefaultPort, "listen port")
	bindIface := fs.String("interface", "", "network interface name to bind (for install)")
	allowLAN := fs.Bool("allow-lan", false, "allow RFC1918 LAN clients")
	dataDir := fs.String("data-dir", protocol.DefaultDataDir(), "state directory")
	if err := fs.Parse(args[1:]); err != nil {
		return err
	}

	var msg string
	var err error
	switch action {
	case "install":
		iface := strings.TrimSpace(*bindIface)
		svcArgs := []string{"daemon", "--port", strconv.Itoa(*port)}
		if iface != "" {
			svcArgs = append(svcArgs, "--interface", iface)
		}
		if *dataDir != "" {
			svcArgs = append(svcArgs, "--data-dir", *dataDir)
		}
		if *allowLAN {
			svcArgs = append(svcArgs, "--allow-lan")
		}
		msg, err = service.InstallWithArgs("", svcArgs)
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
