// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package lan

import (
	"context"
	"net"
	"net/netip"
	"strings"
	"sync"
	"time"

	"github.com/pepedd864/open-remote/internal/rtc"
	"golang.org/x/net/dns/dnsmessage"
	"golang.org/x/net/ipv4"
)

const serviceName = "_openremote._tcp.local."

// Windows DNS-SD may return only a hostname. Resolving it through the system
// resolver can produce a proxy address, even though Bonjour sent the correct
// address on the wire. Ask just for our service using a one-shot mDNS query.
// Keep native discovery for peers that send incomplete or split responses.
func (n *node) browseLocal(slots chan struct{}) {
	query := dnsmessage.Message{Questions: []dnsmessage.Question{{
		Name: dnsmessage.MustNewName(serviceName), Type: dnsmessage.TypePTR, Class: dnsmessage.ClassINET,
	}}}
	packet, err := query.Pack()
	if err != nil {
		return
	}
	ticker := time.NewTicker(10 * time.Second)
	defer ticker.Stop()
	for n.ctx.Err() == nil {
		ifaces, _ := rtc.SystemInterfaces()
		var wg sync.WaitGroup
		for _, nic := range ifaces {
			if nic.Flags&(net.FlagUp|net.FlagMulticast) != net.FlagUp|net.FlagMulticast ||
				nic.Flags&(net.FlagPointToPoint|net.FlagLoopback) != 0 {
				continue
			}
			addrs, _ := nic.Addrs()
			for _, addr := range addrs {
				subnet, ok := addr.(*net.IPNet)
				if !ok || subnet.IP.To4() == nil || !(subnet.IP.IsPrivate() || subnet.IP.IsLinkLocalUnicast()) {
					continue
				}
				iface := nic.Interface
				wg.Go(func() { n.browseInterface(iface, subnet, packet, slots) })
				break
			}
		}
		wg.Wait()
		select {
		case <-n.ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

func (n *node) browseInterface(nic net.Interface, subnet *net.IPNet, packet []byte, slots chan struct{}) {
	c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: subnet.IP})
	if err != nil {
		return
	}
	defer c.Close()
	stop := context.AfterFunc(n.ctx, func() { c.Close() })
	defer stop()
	sock := ipv4.NewPacketConn(c)
	if sock.SetMulticastInterface(&nic) != nil || sock.SetMulticastTTL(1) != nil {
		return
	}
	c.SetDeadline(time.Now().Add(1500 * time.Millisecond))
	if _, err := c.WriteToUDP(packet, &net.UDPAddr{IP: net.IPv4(224, 0, 0, 251), Port: 5353}); err != nil {
		return
	}
	var buf [4096]byte
	seen := make(map[netip.AddrPort]bool)
	for range 64 {
		size, src, err := c.ReadFromUDPAddrPort(buf[:])
		if err != nil {
			return
		}
		ip := src.Addr().Unmap()
		if src.Port() != 5353 || !ip.Is4() || !subnet.Contains(ip.AsSlice()) || subnet.IP.Equal(ip.AsSlice()) {
			continue
		}
		for _, target := range serviceEndpoints(buf[:size], ip) {
			if seen[target] || len(seen) >= 32 {
				continue
			}
			seen[target] = true
			select {
			case slots <- struct{}{}:
				go func() { defer func() { <-slots }(); _ = n.discover(command{Kind: "probe", Address: target.String()}) }()
			default:
				return
			}
		}
	}
}

// The PTR, SRV and A must correspond to each other and to the sender. An
// advertisement is only a discovery hint. It cannot redirect to a third host
// or confer trust, and the normal on-link and TLS checks still apply.
func serviceEndpoints(packet []byte, src netip.Addr) []netip.AddrPort {
	var msg dnsmessage.Message
	if len(packet) > 4096 || !src.Is4() || msg.Unpack(packet) != nil || !msg.Response || msg.Truncated || msg.RCode != dnsmessage.RCodeSuccess {
		return nil
	}
	instances, hosts := map[string]bool{}, map[string]bool{}
	records := append(msg.Answers, msg.Additionals...)
	for _, rr := range records {
		if rr.Header.TTL == 0 || rr.Header.Class&0x7fff != dnsmessage.ClassINET {
			continue
		}
		name := strings.ToLower(rr.Header.Name.String())
		switch r := rr.Body.(type) {
		case *dnsmessage.PTRResource:
			if name == serviceName {
				instances[strings.ToLower(r.PTR.String())] = true
			}
		case *dnsmessage.AResource:
			if src.As4() == r.A {
				hosts[name] = true
			}
		}
	}
	var targets []netip.AddrPort
	for _, rr := range records {
		srv, ok := rr.Body.(*dnsmessage.SRVResource)
		if !ok || rr.Header.TTL == 0 || rr.Header.Class&0x7fff != dnsmessage.ClassINET || srv.Port == 0 {
			continue
		}
		name := strings.ToLower(rr.Header.Name.String())
		if instances[name] && strings.HasSuffix(name, "."+serviceName) && hosts[strings.ToLower(srv.Target.String())] {
			targets = append(targets, netip.AddrPortFrom(src, srv.Port))
		}
	}
	return targets
}
