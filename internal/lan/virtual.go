// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package lan

import (
	"net"
	"strings"

	"github.com/pepedd864/open-remote/internal/appenv"
	"github.com/wlynxg/anet"
)

// p2wlanDefaultNetwork is P2WLAN's default overlay subnet. P2WLAN runs on a
// point-to-point TUN interface, which onLink excludes because a tunnel can
// reach arbitrary networks. macOS assigns utunN names to the kernel TUN, so
// the narrow default subnet is also used to recognise that link. A different
// P2WLAN subnet or interface name can be added with OPENREMOTE_LAN_TRUSTED.
const p2wlanDefaultNetwork = "10.20.0.0/16"

// trustedLink selects point-to-point interfaces that may be treated like a
// local LAN. Entries come from the built-in P2WLAN defaults and
// OPENREMOTE_LAN_TRUSTED (comma-separated interface name prefixes and CIDRs).
type trustedLink struct {
	names []string
	nets  []*net.IPNet
}

func parseNetwork(cidr string) *net.IPNet {
	_, nw, err := net.ParseCIDR(cidr)
	if err != nil {
		return nil
	}
	return nw
}

func trustedLinks() trustedLink {
	trust := trustedLink{
		names: []string{"p2wlan"},
		nets:  []*net.IPNet{},
	}
	if nw := parseNetwork(p2wlanDefaultNetwork); nw != nil {
		trust.nets = append(trust.nets, nw)
	}
	for _, entry := range strings.Split(appenv.Get("LAN_TRUSTED"), ",") {
		entry = strings.TrimSpace(entry)
		if entry == "" {
			continue
		}
		if strings.Contains(entry, "/") {
			if nw := parseNetwork(entry); nw != nil {
				trust.nets = append(trust.nets, nw)
			}
			continue
		}
		trust.names = append(trust.names, strings.ToLower(entry))
	}
	return trust
}

type linkInterface struct {
	name  string
	flags net.Flags
	nets  []*net.IPNet
}

func systemLinks() []linkInterface {
	ifaces, _ := anet.Interfaces()
	links := make([]linkInterface, 0, len(ifaces))
	for _, i := range ifaces {
		addrs, _ := anet.InterfaceAddrsByInterface(&i)
		link := linkInterface{name: i.Name, flags: i.Flags}
		for _, a := range addrs {
			if nw, ok := a.(*net.IPNet); ok {
				link.nets = append(link.nets, nw)
			}
		}
		links = append(links, link)
	}
	return links
}

// networkWithin reports whether every address in child belongs to parent.
func networkWithin(parent, child *net.IPNet) bool {
	p, pBits := parent.Mask.Size()
	c, cBits := child.Mask.Size()
	if pBits != cBits || pBits == 0 || p > c {
		return false
	}
	start := child.IP.Mask(child.Mask)
	return start != nil && parent.Contains(start)
}

func (t trustedLink) matches(i linkInterface) bool {
	name := strings.ToLower(i.name)
	for _, prefix := range t.names {
		if prefix != "" && strings.HasPrefix(name, prefix) {
			return true
		}
	}
	for _, trusted := range t.nets {
		for _, nw := range i.nets {
			if networkWithin(trusted, nw) {
				return true
			}
		}
	}
	return false
}

func (t trustedLink) contains(ip net.IP) bool {
	for _, nw := range t.nets {
		if nw.Contains(ip) {
			return true
		}
	}
	return false
}

func (i linkInterface) contains(ip net.IP) bool {
	for _, nw := range i.nets {
		if nw.Contains(ip) && !nw.IP.Equal(ip) {
			return true
		}
	}
	return false
}

func (i linkInterface) self(ip net.IP) bool {
	for _, nw := range i.nets {
		if nw.IP.Equal(ip) {
			return true
		}
	}
	return false
}

// linkAllowed decides whether ip is reachable on a directly attached LAN
// link. Point-to-point interfaces stay excluded unless selected as a trusted
// virtual LAN (P2WLAN). For a trusted tunnel the virtual subnet is
// authoritative, so a host-route (/32) TUN mask still reaches its peers.
func linkAllowed(ip net.IP, links []linkInterface, trust trustedLink) bool {
	if ip.To4() == nil || !(ip.IsPrivate() || ip.IsLinkLocalUnicast()) {
		return false
	}
	for _, i := range links {
		if i.flags&net.FlagUp == 0 || i.flags&net.FlagLoopback != 0 || i.self(ip) {
			continue
		}
		if i.flags&net.FlagPointToPoint != 0 {
			if !trust.matches(i) {
				continue
			}
			if trust.contains(ip) || i.contains(ip) {
				return true
			}
			continue
		}
		if i.contains(ip) {
			return true
		}
	}
	return false
}

func onLink(ip net.IP) bool {
	return linkAllowed(ip, systemLinks(), trustedLinks())
}

// linkAllowed applies the LAN link rule plus networks and peers learned from
// a local P2WLAN daemon. P2WLAN may use a custom subnet or a /32 TUN mask,
// so its live status is a better trust source than the built-in defaults.
func (n *node) linkAllowed(ip net.IP) bool {
	n.trustMu.Lock()
	extra := append([]*net.IPNet(nil), n.p2wlanNets...)
	trustedPeer := n.p2wlanPeers[ip.String()]
	n.trustMu.Unlock()
	if trustedPeer && ip.To4() != nil && (ip.IsPrivate() || ip.IsLinkLocalUnicast()) {
		return true
	}
	trust := trustedLinks()
	trust.nets = append(trust.nets, extra...)
	return linkAllowed(ip, systemLinks(), trust)
}

func (n *node) learnP2WLANTrust(status p2wlanStatus) {
	if status.self == nil {
		return
	}
	var nets []*net.IPNet
	for _, link := range systemLinks() {
		for _, nw := range link.nets {
			if !nw.IP.Equal(status.self) || nw.IP.To4() == nil || len(nw.Mask) != net.IPv4len {
				continue
			}
			ones, bits := nw.Mask.Size()
			if bits != 32 || ones < 8 {
				continue
			}
			nets = append(nets, &net.IPNet{IP: nw.IP.Mask(nw.Mask), Mask: nw.Mask})
		}
	}
	peers := make(map[string]bool, len(status.peers))
	for _, peer := range status.peers {
		if peer != nil {
			peers[peer.String()] = true
		}
	}
	n.trustMu.Lock()
	defer n.trustMu.Unlock()
	if len(nets) > 0 {
		n.p2wlanNets = nets
	}
	n.p2wlanPeers = peers
}
