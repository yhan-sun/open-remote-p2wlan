// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package lan

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/pepedd864/open-remote/internal/appenv"
)

const (
	// scanInterval is the delay between two discovery rounds. A round probes
	// at most scanBatch candidates so a large virtual subnet is covered over
	// several rounds instead of every round.
	scanInterval = 45 * time.Second
	// scanDialTimeout bounds one candidate. Missing peers on a point-to-point
	// TUN never answer, so the normal 3s discovery timeout would stall the
	// sweep.
	scanDialTimeout = 600 * time.Millisecond
	scanConcurrency = 32
	scanBatch       = 512
	// scanStartPortion is the prefix of a wider virtual network that P2WLAN's
	// allocator fills first.
	scanStartPortion  = 512
	scanConfiguredCap = 65536
)

// defaultLANPort is the fixed LAN pairing listener port. P2WLAN has no mDNS,
// so both sides need a known port before discovery can work. Set
// OPENREMOTE_LAN_PORT to 0 to keep the old ephemeral-port behaviour.
const defaultLANPort = 52100

func configuredLANPort() (int, error) {
	raw := strings.TrimSpace(appenv.Get("LAN_PORT"))
	if raw == "" {
		return defaultLANPort, nil
	}
	port, err := strconv.Atoi(raw)
	if err != nil || port < 0 || port > 65535 {
		return 0, errInvalidPort
	}
	return port, nil
}

var errInvalidPort = invalidPortError{}

type invalidPortError struct{}

func (invalidPortError) Error() string {
	return "invalid OPENREMOTE_LAN_PORT: expected 0-65535 (0 keeps an ephemeral port)"
}

// configuredScanNets reads OPENREMOTE_LAN_SCAN. It returns (nil, false) for
// the default bounded sweep, (nets, false) for explicit CIDRs and (nil, true)
// when the sweep is disabled.
func configuredScanNets() ([]*net.IPNet, bool) {
	raw := strings.TrimSpace(appenv.Get("LAN_SCAN"))
	if raw == "" {
		return nil, false
	}
	if raw == "0" || strings.EqualFold(raw, "off") || strings.EqualFold(raw, "none") {
		return nil, true
	}
	var nets []*net.IPNet
	for _, entry := range strings.Split(raw, ",") {
		entry = strings.TrimSpace(entry)
		if entry == "" {
			continue
		}
		if nw := parseNetwork(entry); nw != nil && nw.IP.To4() != nil {
			nets = append(nets, nw)
		}
	}
	return nets, false
}

type scanRange struct {
	start uint32
	end   uint32
}

func scanHostRange(nw *net.IPNet) (scanRange, bool) {
	ip4 := nw.IP.To4()
	if ip4 == nil || len(nw.Mask) != net.IPv4len {
		return scanRange{}, false
	}
	ones, bits := nw.Mask.Size()
	if bits != 32 || ones < 8 || ones > 30 {
		return scanRange{}, false
	}
	base := binary.BigEndian.Uint32(ip4.Mask(nw.Mask))
	size := uint32(1) << (32 - ones)
	if size <= 2 {
		return scanRange{}, false
	}
	return scanRange{start: base + 1, end: base + size - 2}, true
}

// scanCandidates returns bounded peer candidates in trusted virtual links.
// Without OPENREMOTE_LAN_SCAN it covers the /24 of each local address plus
// the start of wider networks (P2WLAN allocates low addresses first).
func scanCandidates(links []linkInterface, trust trustedLink, configured []*net.IPNet) []net.IP {
	own := make(map[uint32]bool)
	for _, i := range links {
		for _, nw := range i.nets {
			if ip4 := nw.IP.To4(); ip4 != nil {
				own[binary.BigEndian.Uint32(ip4)] = true
			}
		}
	}
	var ranges []scanRange
	if len(configured) > 0 {
		remaining := scanConfiguredCap
		for _, nw := range configured {
			hosts, ok := scanHostRange(nw)
			if !ok {
				continue
			}
			count := uint64(hosts.end) - uint64(hosts.start) + 1
			if count > uint64(remaining) {
				if remaining == 0 {
					break
				}
				hosts.end = hosts.start + uint32(remaining-1)
				count = uint64(remaining)
			}
			ranges = append(ranges, hosts)
			remaining -= int(count)
			if remaining == 0 {
				break
			}
		}
	} else {
		for _, i := range links {
			if i.flags&(net.FlagUp|net.FlagPointToPoint) != net.FlagUp|net.FlagPointToPoint ||
				i.flags&net.FlagLoopback != 0 || !trust.matches(i) {
				continue
			}
			for _, nw := range i.nets {
				hosts, ok := scanHostRange(nw)
				if !ok {
					continue
				}
				count := uint64(hosts.end) - uint64(hosts.start) + 1
				if count > scanStartPortion {
					ranges = append(ranges, scanRange{start: hosts.start, end: hosts.start + scanStartPortion - 1})
				} else {
					ranges = append(ranges, hosts)
				}
				ip4 := nw.IP.To4()
				if ip4 == nil {
					continue
				}
				base := binary.BigEndian.Uint32(ip4) & 0xffffff00
				if base >= hosts.start && base+254 <= hosts.end {
					ranges = append(ranges, scanRange{start: base + 1, end: base + 254})
				}
			}
		}
	}
	seen := make(map[uint32]bool)
	var out []net.IP
	for _, r := range ranges {
		for a := r.start; ; a++ {
			if !own[a] && !seen[a] {
				seen[a] = true
				ip := make(net.IP, 4)
				binary.BigEndian.PutUint32(ip, a)
				out = append(out, ip)
			}
			if a == r.end {
				break
			}
		}
	}
	return out
}

// nextScanBatch advances the cursor over the candidate list.
func nextScanBatch(candidates []net.IP, cursor *int, limit int) []net.IP {
	if len(candidates) == 0 || limit <= 0 {
		return nil
	}
	if *cursor < 0 || *cursor >= len(candidates) {
		*cursor = 0
	}
	take := limit
	if take > len(candidates) {
		take = len(candidates)
	}
	out := make([]net.IP, 0, take)
	end := *cursor + take
	for index := *cursor; index < end; index++ {
		out = append(out, candidates[index%len(candidates)])
	}
	*cursor = end % len(candidates)
	return out
}

type p2wlanStatus struct {
	self  net.IP
	peers []net.IP
}

// fetchP2WLANStatus asks a local P2WLAN daemon for its own and online peer
// virtual IPs. It is best-effort: missing diagnostics permission, token or
// endpoint simply falls back to the bounded subnet sweep.
func fetchP2WLANStatus(ctx context.Context) (p2wlanStatus, bool) {
	endpoint := strings.TrimSpace(appenv.Get("P2WLAN_STATUS"))
	if endpoint == "" {
		endpoint = "http://127.0.0.1:39277/status"
	}
	u, err := url.Parse(endpoint)
	if err != nil || u.Scheme != "http" {
		return p2wlanStatus{}, false
	}
	host := u.Hostname()
	if host != "127.0.0.1" && host != "localhost" && host != "::1" {
		return p2wlanStatus{}, false
	}
	token := ""
	if path := strings.TrimSpace(appenv.Get("P2WLAN_TOKEN_FILE")); path != "" {
		token = readTrimmedFile(path)
	} else {
		for _, candidate := range p2wlanTokenFiles() {
			if token = readTrimmedFile(candidate); token != "" {
				break
			}
		}
	}
	if token == "" {
		return p2wlanStatus{}, false
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return p2wlanStatus{}, false
	}
	req.Header.Set("Authorization", "Bearer "+token)
	client := &http.Client{
		Timeout:   2 * time.Second,
		Transport: &http.Transport{Proxy: nil},
	}
	resp, err := client.Do(req)
	if err != nil {
		return p2wlanStatus{}, false
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return p2wlanStatus{}, false
	}
	var status struct {
		VirtualIP string `json:"virtual_ip"`
		Peers     []struct {
			VirtualIP string `json:"virtual_ip"`
			Online    bool   `json:"online"`
		} `json:"peers"`
	}
	if json.NewDecoder(io.LimitReader(resp.Body, 4<<20)).Decode(&status) != nil {
		return p2wlanStatus{}, false
	}
	out := p2wlanStatus{self: net.ParseIP(status.VirtualIP).To4()}
	seen := make(map[string]bool)
	for _, peer := range status.Peers {
		if !peer.Online {
			continue
		}
		ip := net.ParseIP(peer.VirtualIP).To4()
		if ip == nil || seen[ip.String()] {
			continue
		}
		seen[ip.String()] = true
		out.peers = append(out.peers, ip)
	}
	return out, true
}

// p2wlanStatusTargets returns the peer virtual IPs from P2WLAN.
func p2wlanStatusTargets(ctx context.Context) []net.IP {
	status, ok := fetchP2WLANStatus(ctx)
	if !ok {
		return nil
	}
	return status.peers
}

func readTrimmedFile(path string) string {
	data, err := os.ReadFile(path)
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(data))
}

func p2wlanTokenFiles() []string {
	var files []string
	if dir := strings.TrimSpace(os.Getenv("P2WLAN_STATE_DIR")); dir != "" {
		return []string{filepath.Join(dir, "p2wlan-daemon.diag-auth")}
	}
	files = append(files, p2wlanProcessTokenFiles()...)
	if state := strings.TrimSpace(os.Getenv("XDG_STATE_HOME")); state != "" {
		files = append(files, filepath.Join(state, "p2wlan", "p2wlan-daemon.diag-auth"))
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		files = append(files, filepath.Join(home, ".local", "state", "p2wlan", "p2wlan-daemon.diag-auth"))
	}
	if runtime.GOOS == "windows" {
		if programData := strings.TrimSpace(os.Getenv("ProgramData")); programData != "" {
			files = append(files, filepath.Join(programData, "p2wlan", "p2wlan-daemon.diag-auth"))
		}
	}
	return files
}

// p2wlanProcessTokenFiles finds instance state directories from running
// p2wlan-daemon processes. Desktop builds can place the per-process
// diagnostics token in a temporary instance directory.
func p2wlanProcessTokenFiles() []string {
	if runtime.GOOS == "windows" {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	out, err := exec.CommandContext(ctx, "ps", "-axo", "command=").Output()
	if err != nil {
		return nil
	}
	var files []string
	for _, line := range strings.Split(string(out), "\n") {
		if !strings.Contains(line, "p2wlan-daemon") || !strings.Contains(line, "--log-file") {
			continue
		}
		fields := strings.Fields(line)
		for i := 0; i+1 < len(fields); i++ {
			if fields[i] != "--log-file" {
				continue
			}
			dir := filepath.Dir(fields[i+1])
			candidate := filepath.Join(dir, "p2wlan-daemon.diag-auth")
			files = append(files, candidate)
		}
	}
	return files
}

func (n *node) scanVirtual(port int) {
	if port <= 0 {
		return
	}
	timer := time.NewTimer(time.Second)
	defer timer.Stop()
	cursor := 0
	for {
		select {
		case <-n.ctx.Done():
			return
		case <-timer.C:
		}
		n.scanRound(port, &cursor)
		timer.Reset(scanInterval)
	}
}

func (n *node) scanRound(port int, cursor *int) {
	configured, disabled := configuredScanNets()
	if disabled {
		return
	}
	links := systemLinks()
	trust := trustedLinks()
	candidates := scanCandidates(links, trust, configured)
	var targets []net.IP
	if status, ok := fetchP2WLANStatus(n.ctx); ok {
		n.learnP2WLANTrust(status)
		targets = append(targets, status.peers...)
	}
	targets = append(targets, nextScanBatch(candidates, cursor, scanBatch)...)
	if len(targets) == 0 {
		return
	}
	seen := make(map[string]bool, len(targets))
	sem := make(chan struct{}, scanConcurrency)
	var wg sync.WaitGroup
	for _, ip := range targets {
		key := ip.String()
		if seen[key] {
			continue
		}
		seen[key] = true
		select {
		case <-n.ctx.Done():
			wg.Wait()
			return
		case sem <- struct{}{}:
		}
		address := net.JoinHostPort(key, strconv.Itoa(port))
		wg.Add(1)
		go func() {
			defer wg.Done()
			defer func() { <-sem }()
			_ = n.discoverWithTimeout(command{Kind: "probe", Address: address}, scanDialTimeout)
		}()
	}
	wg.Wait()
}
