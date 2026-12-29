// SPDX-License-Identifier: MIT
package protocol

import (
	"encoding/json"
	"net"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	// DiscoveryUDPPort is the shared UDP port for PrismNode LAN beacons and probes.
	DiscoveryUDPPort = 37226
	// BeaconType identifies a discovery beacon packet broadcast or replied by a node.
	BeaconType = "prism-node-beacon"
	// ProbeType identifies a discovery probe packet sent by PrismKit when scanning is enabled.
	ProbeType = "prism-node-probe"
)

// DiscoveryBeaconPacket is broadcast over LAN UDP and returned to unicast probes.
type DiscoveryBeaconPacket struct {
	Proto        int    `json:"proto"`
	Type         string `json:"type"`
	NodeID       string `json:"node_id"`
	NodeName     string `json:"node_name"`
	Platform     string `json:"platform"`
	Port         int    `json:"port"`
	Fingerprint  string `json:"fp"`
	TailscaleIP  string `json:"tailscale_ip,omitempty"`
	AllowLAN     bool   `json:"allow_lan"`
	PairingOpen  bool   `json:"pairing_open"`
	RoleMode     string `json:"role_mode,omitempty"`
	RelayEnabled bool   `json:"relay_enabled,omitempty"`
}

// DiscoveryProbePacket is sent by PrismKit master hubs while service discovery is ON.
type DiscoveryProbePacket struct {
	Proto int    `json:"proto"`
	Type  string `json:"type"`
}

// DiscoveryResponder listens on UDP for probes and periodically broadcasts beacons.
type DiscoveryResponder struct {
	mu            sync.Mutex
	conn          net.PacketConn
	provider      func() DiscoveryBeaconPacket
	udpPort       int
	bindInterface string
	running       bool
	stopCh        chan struct{}
	triggerCh     chan struct{}
	wg            sync.WaitGroup
}

// NewDiscoveryResponder creates a stopped responder.
func NewDiscoveryResponder() *DiscoveryResponder {
	return &DiscoveryResponder{}
}

// Start binds the UDP port on all interfaces and begins replying to probes and broadcasting beacons.
// Passing udpPort == 0 binds an ephemeral port (useful in tests).
func (d *DiscoveryResponder) Start(udpPort int, provider func() DiscoveryBeaconPacket) error {
	return d.StartOnInterface(udpPort, "", provider)
}

// StartOnInterface binds the UDP port on the specified interface (or 0.0.0.0 when
// bindInterface is empty) and scopes periodic broadcasts to that interface.
func (d *DiscoveryResponder) StartOnInterface(udpPort int, bindInterface string, provider func() DiscoveryBeaconPacket) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.running {
		d.provider = provider
		return nil
	}
	if udpPort < 0 {
		udpPort = DiscoveryUDPPort
	}
	bindInterface = strings.TrimSpace(bindInterface)
	listenAddr := net.JoinHostPort("0.0.0.0", strconv.Itoa(udpPort))
	if bindInterface != "" {
		ip, info, err := ResolveInterfaceIPv4(bindInterface)
		if err != nil {
			return err
		}
		if info.IsUserspace {
			return nil
		}
		listenAddr = net.JoinHostPort(ip, strconv.Itoa(udpPort))
	}
	conn, err := net.ListenPacket("udp4", listenAddr)
	if err != nil {
		return err
	}
	d.conn = conn
	d.provider = provider
	d.udpPort = udpPort
	d.bindInterface = bindInterface
	d.stopCh = make(chan struct{})
	d.triggerCh = make(chan struct{}, 1)
	d.running = true

	d.wg.Add(2)
	go d.readLoop(conn, d.stopCh)
	go d.broadcastLoop(conn, d.stopCh, d.triggerCh)
	return nil
}

// LocalAddr returns the bound UDP address, or nil if stopped.
func (d *DiscoveryResponder) LocalAddr() net.Addr {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.conn == nil {
		return nil
	}
	return d.conn.LocalAddr()
}

// TriggerBroadcast immediately sends a beacon frame (e.g. pairing opened or renamed).
func (d *DiscoveryResponder) TriggerBroadcast() {
	d.mu.Lock()
	ch := d.triggerCh
	running := d.running
	d.mu.Unlock()
	if !running || ch == nil {
		return
	}
	select {
	case ch <- struct{}{}:
	default:
	}
}

// Stop closes the UDP socket and waits for background goroutines to exit.
func (d *DiscoveryResponder) Stop() {
	d.mu.Lock()
	if !d.running {
		d.mu.Unlock()
		return
	}
	d.running = false
	close(d.stopCh)
	conn := d.conn
	d.conn = nil
	d.mu.Unlock()

	if conn != nil {
		_ = conn.Close()
	}
	d.wg.Wait()
}

func (d *DiscoveryResponder) currentPacket() ([]byte, bool) {
	d.mu.Lock()
	fn := d.provider
	d.mu.Unlock()
	if fn == nil {
		return nil, false
	}
	pkt := fn()
	pkt.Proto = ProtocolVersion
	pkt.Type = BeaconType
	if pkt.NodeID == "" || pkt.Port <= 0 {
		return nil, false
	}
	raw, err := json.Marshal(pkt)
	if err != nil {
		return nil, false
	}
	return raw, pkt.PairingOpen
}

func (d *DiscoveryResponder) readLoop(conn net.PacketConn, stopCh <-chan struct{}) {
	defer d.wg.Done()
	buf := make([]byte, 2048)
	for {
		n, addr, err := conn.ReadFrom(buf)
		if err != nil {
			select {
			case <-stopCh:
				return
			default:
				return
			}
		}
		if n <= 0 || n > 1024 {
			continue
		}
		var probe DiscoveryProbePacket
		if json.Unmarshal(buf[:n], &probe) != nil {
			continue
		}
		if probe.Type != ProbeType {
			continue
		}
		if raw, _ := d.currentPacket(); raw != nil {
			_, _ = conn.WriteTo(raw, addr)
		}
	}
}

func (d *DiscoveryResponder) broadcastLoop(conn net.PacketConn, stopCh <-chan struct{}, triggerCh <-chan struct{}) {
	defer d.wg.Done()
	d.mu.Lock()
	targetPort := d.udpPort
	bindInterface := d.bindInterface
	d.mu.Unlock()
	if targetPort <= 0 {
		// Ephemeral port mode (tests): skip LAN broadcasts, only respond to probes.
		<-stopCh
		return
	}

	send := func() bool {
		raw, pairingOpen := d.currentPacket()
		if raw == nil {
			return false
		}
		for _, target := range ipv4BroadcastTargetsFor(targetPort, bindInterface) {
			_, _ = conn.WriteTo(raw, target)
		}
		return pairingOpen
	}

	pairingOpen := send()
	for {
		interval := 15 * time.Second
		if pairingOpen {
			interval = 5 * time.Second
		}
		timer := time.NewTimer(interval)
		select {
		case <-stopCh:
			timer.Stop()
			return
		case <-triggerCh:
			timer.Stop()
			pairingOpen = send()
		case <-timer.C:
			pairingOpen = send()
		}
	}
}

type broadcastIface struct {
	Name       string
	IsUp       bool
	IsLoopback bool
	Nets       []*net.IPNet
}

func ipv4BroadcastTargets(port int) []*net.UDPAddr {
	return ipv4BroadcastTargetsFor(port, "")
}

func ipv4BroadcastTargetsFor(port int, bindInterface string) []*net.UDPAddr {
	ifaces, err := net.Interfaces()
	if err != nil {
		if strings.TrimSpace(bindInterface) == "" {
			return []*net.UDPAddr{{IP: net.IPv4bcast, Port: port}}
		}
		return nil
	}
	items := make([]broadcastIface, 0, len(ifaces))
	for _, iface := range ifaces {
		var nets []*net.IPNet
		if addrs, err := iface.Addrs(); err == nil {
			for _, a := range addrs {
				if ipNet, ok := a.(*net.IPNet); ok {
					nets = append(nets, ipNet)
				}
			}
		}
		items = append(items, broadcastIface{
			Name:       iface.Name,
			IsUp:       iface.Flags&net.FlagUp != 0,
			IsLoopback: iface.Flags&net.FlagLoopback != 0,
			Nets:       nets,
		})
	}
	return ipv4BroadcastTargetsFrom(port, items, bindInterface)
}

func ipv4BroadcastTargetsFrom(port int, ifaces []broadcastIface, bindInterface string) []*net.UDPAddr {
	bindInterface = strings.TrimSpace(bindInterface)
	seen := make(map[string]bool)
	var targets []*net.UDPAddr
	add := func(ip net.IP) {
		v4 := ip.To4()
		if v4 == nil {
			return
		}
		key := v4.String()
		if seen[key] {
			return
		}
		seen[key] = true
		targets = append(targets, &net.UDPAddr{IP: v4, Port: port})
	}

	addIfaceNets := func(bi broadcastIface, skipLinkLocal bool) {
		for _, ipNet := range bi.Nets {
			ip := ipNet.IP.To4()
			if ip == nil || len(ipNet.Mask) != 4 {
				continue
			}
			if skipLinkLocal && ip[0] == 169 && ip[1] == 254 {
				continue
			}
			bcast := net.IPv4(
				ip[0]|^ipNet.Mask[0],
				ip[1]|^ipNet.Mask[1],
				ip[2]|^ipNet.Mask[2],
				ip[3]|^ipNet.Mask[3],
			)
			if bcast.Equal(ip) {
				continue
			}
			add(bcast)
		}
	}

	if bindInterface != "" {
		var matched *broadcastIface
		for i := range ifaces {
			if ifaces[i].Name == bindInterface {
				matched = &ifaces[i]
				break
			}
		}
		if matched == nil {
			for i := range ifaces {
				if strings.EqualFold(ifaces[i].Name, bindInterface) {
					matched = &ifaces[i]
					break
				}
			}
		}
		if matched == nil || !matched.IsUp || matched.IsLoopback {
			return nil
		}
		addIfaceNets(*matched, true)
		return targets
	}

	for _, bi := range ifaces {
		if !bi.IsUp || bi.IsLoopback {
			continue
		}
		addIfaceNets(bi, false)
	}
	add(net.IPv4bcast)
	return targets
}
