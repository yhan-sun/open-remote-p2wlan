// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package rtc

import (
	"encoding/json"
	"fmt"
	"net"
	"runtime"
	"strings"
	"sync"

	"github.com/pion/transport/v5"
	"github.com/pion/transport/v5/stdnet"
	"github.com/wlynxg/anet"
)

// PlatformInterface describes one network interface supplied by a native bridge
// (for example Android ConnectivityManager via JNI) when AF_NETLINK queries are
// blocked by OS security policy.
type PlatformInterface struct {
	Name         string   `json:"name"`
	Index        int      `json:"index"`
	MTU          int      `json:"mtu"`
	Flags        uint32   `json:"flags,omitempty"`
	Up           bool     `json:"up,omitempty"`
	Broadcast    bool     `json:"broadcast,omitempty"`
	Loopback     bool     `json:"loopback,omitempty"`
	PointToPoint bool     `json:"pointToPoint,omitempty"`
	Multicast    bool     `json:"multicast,omitempty"`
	HardwareAddr string   `json:"hardwareAddr,omitempty"`
	Addrs        []string `json:"addrs"`
}

var (
	platformNetMu         sync.RWMutex
	platformIfaceProvider func() ([]*transport.Interface, error)
	platformIfaceSnapshot []*transport.Interface

	// Overridable in unit tests to simulate restricted AF_NETLINK failures.
	anetInterfacesFunc                = anet.Interfaces
	anetInterfaceAddrsByInterfaceFunc = anet.InterfaceAddrsByInterface
)

// SetPlatformInterfaceProvider registers a dynamic native interface provider.
// Pass nil to clear the provider.
func SetPlatformInterfaceProvider(fn func() ([]*transport.Interface, error)) {
	platformNetMu.Lock()
	platformIfaceProvider = fn
	platformNetMu.Unlock()
}

// SetPlatformInterfaces stores a fallback interface snapshot. Pass nil to clear.
func SetPlatformInterfaces(ifaces []*transport.Interface) {
	var copied []*transport.Interface
	if len(ifaces) > 0 {
		copied = cloneTransportInterfaces(ifaces)
	}
	platformNetMu.Lock()
	platformIfaceSnapshot = copied
	platformNetMu.Unlock()
}

func hasPlatformInterfaceSource() bool {
	platformNetMu.RLock()
	ok := platformIfaceProvider != nil || len(platformIfaceSnapshot) > 0
	platformNetMu.RUnlock()
	return ok
}

func usePlatformNet() bool {
	return runtime.GOOS == "android" || hasPlatformInterfaceSource()
}

// ParsePlatformInterfaces decodes a JSON array of PlatformInterface entries into
// Pion transport interfaces carrying *net.IPNet host addresses.
func ParsePlatformInterfaces(data []byte) ([]*transport.Interface, error) {
	trimmed := strings.TrimSpace(string(data))
	if trimmed == "" || trimmed == "null" {
		return nil, nil
	}
	var entries []PlatformInterface
	if err := json.Unmarshal(data, &entries); err != nil {
		return nil, err
	}
	return BuildPlatformInterfaces(entries), nil
}

// BuildPlatformInterfaces converts structured platform interface descriptors
// into normalized Pion transport interfaces.
func BuildPlatformInterfaces(entries []PlatformInterface) []*transport.Interface {
	if len(entries) == 0 {
		return nil
	}
	usedIndices := make(map[int]struct{}, len(entries))
	for _, entry := range entries {
		if entry.Index > 0 {
			usedIndices[entry.Index] = struct{}{}
		}
	}
	nextSyntheticIndex := 1
	allocIndex := func() int {
		for {
			if _, taken := usedIndices[nextSyntheticIndex]; !taken {
				idx := nextSyntheticIndex
				usedIndices[idx] = struct{}{}
				nextSyntheticIndex++
				return idx
			}
			nextSyntheticIndex++
		}
	}

	out := make([]*transport.Interface, 0, len(entries))
	byName := make(map[string]*transport.Interface, len(entries))
	seenAddrs := make(map[string]map[string]struct{}, len(entries))

	for _, entry := range entries {
		name := strings.TrimSpace(entry.Name)
		if name == "" {
			continue
		}
		flags := net.Flags(entry.Flags)
		if entry.Up {
			flags |= net.FlagUp | net.FlagRunning
		}
		if entry.Broadcast {
			flags |= net.FlagBroadcast
		}
		if entry.Loopback {
			flags |= net.FlagLoopback
		}
		if entry.PointToPoint {
			flags |= net.FlagPointToPoint
		}
		if entry.Multicast {
			flags |= net.FlagMulticast
		}
		mtu := entry.MTU
		if mtu <= 0 {
			mtu = 1500
		}
		var hw net.HardwareAddr
		if mac := strings.TrimSpace(entry.HardwareAddr); mac != "" {
			if parsed, err := net.ParseMAC(mac); err == nil {
				hw = parsed
			}
		}

		ifc, exists := byName[name]
		if !exists {
			idx := entry.Index
			if idx <= 0 {
				idx = allocIndex()
			}
			ifc = transport.NewInterface(net.Interface{
				Index:        idx,
				MTU:          mtu,
				Name:         name,
				HardwareAddr: hw,
				Flags:        flags,
			})
			byName[name] = ifc
			seenAddrs[name] = make(map[string]struct{}, len(entry.Addrs))
			out = append(out, ifc)
		} else {
			ifc.Flags |= flags
			if entry.Index > 0 {
				ifc.Index = entry.Index
			}
			if entry.MTU > 0 {
				ifc.MTU = entry.MTU
			}
			if len(hw) > 0 && len(ifc.HardwareAddr) == 0 {
				ifc.HardwareAddr = hw
			}
		}

		dedup := seenAddrs[name]
		for _, raw := range entry.Addrs {
			ipNet := parsePlatformAddr(raw)
			if ipNet == nil {
				continue
			}
			key := ipNet.String()
			if _, ok := dedup[key]; ok {
				continue
			}
			dedup[key] = struct{}{}
			ifc.AddAddress(ipNet)
		}
	}
	return out
}

func parsePlatformAddr(raw string) *net.IPNet {
	s := strings.TrimSpace(raw)
	if s == "" {
		return nil
	}
	if slash := strings.IndexByte(s, '/'); slash >= 0 {
		host := s[:slash]
		prefix := s[slash:]
		if pct := strings.IndexByte(host, '%'); pct >= 0 {
			host = host[:pct]
		}
		ip, network, err := net.ParseCIDR(host + prefix)
		if err != nil || ip == nil || network == nil {
			return nil
		}
		// Keep the host IP rather than the masked network address.
		return &net.IPNet{IP: ip, Mask: network.Mask}
	}
	if pct := strings.IndexByte(s, '%'); pct >= 0 {
		s = s[:pct]
	}
	ip := net.ParseIP(s)
	if ip == nil {
		return nil
	}
	if v4 := ip.To4(); v4 != nil {
		return &net.IPNet{IP: v4, Mask: net.CIDRMask(32, 32)}
	}
	return &net.IPNet{IP: ip, Mask: net.CIDRMask(128, 128)}
}

func cloneTransportInterfaces(src []*transport.Interface) []*transport.Interface {
	if len(src) == 0 {
		return nil
	}
	out := make([]*transport.Interface, 0, len(src))
	for _, ifc := range src {
		if ifc == nil {
			continue
		}
		base := ifc.Interface
		if len(ifc.HardwareAddr) > 0 {
			base.HardwareAddr = append(net.HardwareAddr(nil), ifc.HardwareAddr...)
		}
		dup := transport.NewInterface(base)
		if addrs, err := ifc.Addrs(); err == nil {
			for _, addr := range addrs {
				switch a := addr.(type) {
				case *net.IPNet:
					ip := append(net.IP(nil), a.IP...)
					mask := append(net.IPMask(nil), a.Mask...)
					dup.AddAddress(&net.IPNet{IP: ip, Mask: mask})
				case *net.IPAddr:
					ip := append(net.IP(nil), a.IP...)
					dup.AddAddress(&net.IPAddr{IP: ip, Zone: a.Zone})
				default:
					dup.AddAddress(addr)
				}
			}
		}
		out = append(out, dup)
	}
	return out
}

func anetSystemInterfaces() ([]*transport.Interface, error) {
	oifs, err := anetInterfacesFunc()
	if err != nil {
		return nil, err
	}
	ifs := make([]*transport.Interface, 0, len(oifs))
	for i := range oifs {
		ifc := transport.NewInterface(oifs[i])
		addrs, err := anetInterfaceAddrsByInterfaceFunc(&oifs[i])
		if err != nil {
			return nil, err
		}
		for _, addr := range addrs {
			ifc.AddAddress(addr)
		}
		ifs = append(ifs, ifc)
	}
	return ifs, nil
}

// SystemInterfaces enumerates network interfaces using the registered native
// provider when available and non-empty, falling back to anet and then to any
// cached platform snapshot.
func SystemInterfaces() ([]*transport.Interface, error) {
	platformNetMu.RLock()
	provider := platformIfaceProvider
	platformNetMu.RUnlock()

	providerOK := false
	if provider != nil {
		ifaces, err := provider()
		if err == nil {
			providerOK = true
			if len(ifaces) > 0 {
				cached := cloneTransportInterfaces(ifaces)
				platformNetMu.Lock()
				platformIfaceSnapshot = cached
				platformNetMu.Unlock()
				return cloneTransportInterfaces(cached), nil
			}
		}
	}

	ifaces, err := anetSystemInterfaces()
	if err == nil {
		return ifaces, nil
	}

	platformNetMu.RLock()
	snapshot := platformIfaceSnapshot
	platformNetMu.RUnlock()
	if len(snapshot) > 0 {
		return cloneTransportInterfaces(snapshot), nil
	}
	if providerOK {
		return []*transport.Interface{}, nil
	}
	return nil, err
}

// SystemInterfaceAddrs returns all addresses across SystemInterfaces().
func SystemInterfaceAddrs() ([]net.Addr, error) {
	ifaces, err := SystemInterfaces()
	if err != nil {
		return nil, err
	}
	addrs := make([]net.Addr, 0, len(ifaces)*2)
	for _, ifc := range ifaces {
		list, err := ifc.Addrs()
		if err != nil {
			continue
		}
		addrs = append(addrs, list...)
	}
	return addrs, nil
}

// platformNet implements pion's transport.Net by embedding a zero-value
// *stdnet.Net for socket operations while serving interface enumeration through
// SystemInterfaces(). Its constructor never invokes AF_NETLINK.
type platformNet struct {
	*stdnet.Net
	mu         sync.RWMutex
	interfaces []*transport.Interface
	loaded     bool
}

var _ transport.Net = (*platformNet)(nil)

func newPlatformNet() *platformNet {
	n := &platformNet{Net: &stdnet.Net{}}
	if !usePlatformNet() {
		_ = n.UpdateInterfaces()
	}
	return n
}

func (n *platformNet) UpdateInterfaces() error {
	ifaces, err := SystemInterfaces()
	if err != nil {
		return err
	}
	n.mu.Lock()
	n.interfaces = ifaces
	n.loaded = true
	n.mu.Unlock()
	return nil
}

func (n *platformNet) Interfaces() ([]*transport.Interface, error) {
	if !usePlatformNet() {
		n.mu.RLock()
		loaded := n.loaded
		cached := n.interfaces
		n.mu.RUnlock()
		if loaded {
			return cached, nil
		}
	}
	ifaces, err := SystemInterfaces()
	if err != nil {
		return nil, err
	}
	n.mu.Lock()
	n.interfaces = ifaces
	n.loaded = true
	n.mu.Unlock()
	return ifaces, nil
}

func (n *platformNet) InterfaceByIndex(index int) (*transport.Interface, error) {
	ifaces, err := n.Interfaces()
	if err != nil {
		return nil, err
	}
	for _, ifc := range ifaces {
		if ifc.Index == index {
			return ifc, nil
		}
	}
	return nil, fmt.Errorf("%w: index=%d", transport.ErrInterfaceNotFound, index)
}

func (n *platformNet) InterfaceByName(name string) (*transport.Interface, error) {
	ifaces, err := n.Interfaces()
	if err != nil {
		return nil, err
	}
	for _, ifc := range ifaces {
		if ifc.Name == name {
			return ifc, nil
		}
	}
	return nil, fmt.Errorf("%w: %s", transport.ErrInterfaceNotFound, name)
}
